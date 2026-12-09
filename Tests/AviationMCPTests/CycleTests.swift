import Foundation
import MCP
import Testing

@testable import AviationMCP

@Suite
struct `Effective source cycles` {
  private let boundary = Date(timeIntervalSince1970: 2_000_000_000)

  @Test
  func `changes NASR and CIFP together at the effective boundary`() throws {
    let versions = [
      version(.nasr, "old", -100, 0), version(.cifp, "old", -100, 0),
      version(.nasr, "next", 0, 100), version(.cifp, "next", 0, 100),
      version(.dof, "independent", -50, 50)
    ]
    let before = SourceCatalog(versions: versions).snapshot(at: boundary.addingTimeInterval(-1))
    let after = SourceCatalog(versions: versions).snapshot(at: boundary)
    #expect(before.best(.nasr)?.version.cycle == "old")
    #expect(before.best(.cifp)?.version.cycle == "old")
    #expect(after.best(.nasr)?.version.cycle == "next")
    #expect(after.best(.cifp)?.version.cycle == "next")
    #expect(before.best(.dof)?.version.id == after.best(.dof)?.version.id)
    #expect(before.token != after.token)
  }

  @Test
  func `serves NASR without CIFP and explains why CIFP is unavailable`() throws {
    let versions = [
      version(.nasr, "old", -100, 0), version(.cifp, "old", -100, 0),
      version(.nasr, "next", 0, 100), version(.dof, "current", -50, 50)
    ]
    let snapshot = SourceCatalog(versions: versions).snapshot(at: boundary)
    #expect(snapshot.best(.nasr)?.version.cycle == "next")
    #expect(snapshot.best(.cifp)?.status == .expired)
    #expect(snapshot.versions[.cifp] == nil)
    #expect(snapshot.best(.dof)?.version.cycle == "current")
    #expect(snapshot.unavailability(of: .nasr) == nil)
    let reason = try #require(snapshot.unavailability(of: .cifp))
    #expect(reason.contains("release old expired at \(boundary.ISO8601Format())"))
    #expect(reason.contains("has not been published yet"))
    #expect(try snapshot.requireBest(.cifp).cycle == "old")
    #expect(throws: StorageError.self) { try snapshot.requireBest(.aircraft) }
  }

  @Test
  func `keeps a published aircraft snapshot without inventing expiration`() {
    let old = version(.aircraft, "release-1", -100, nil)
    let next = version(.aircraft, "release-2", 50, nil)
    let catalog = SourceCatalog(versions: [old, next])
    #expect(catalog.snapshot(at: boundary).best(.aircraft)?.version.id == old.id)
    #expect(
      catalog.snapshot(at: boundary.addingTimeInterval(50)).best(.aircraft)?.version.id == next.id
    )
    #expect(
      catalog.snapshot(at: boundary.addingTimeInterval(1_000)).best(.aircraft)?.version.id
        == next.id
    )
  }

  @Test
  func `excludes failed imports and retains only current and nearest next versions`() {
    let current = version(.dof, "current", -10, 10)
    let next = version(.dof, "next", 10, 20)
    var corrected = version(.dof, "current", -10, 10)
    corrected.importedAt = current.importedAt.addingTimeInterval(1)
    let later = version(.dof, "later", 20, 30)
    let expired = version(.dof, "expired", -20, -10)
    var failed = version(.dof, "failed", -1, 10)
    failed.validated = false
    var restamped = version(.dof, "next", 11, 20)
    restamped.importedAt = next.importedAt.addingTimeInterval(1)
    let catalog = SourceCatalog(versions: [
      expired, current, failed, next, later, corrected, restamped
    ])
    #expect(catalog.snapshot(at: boundary).best(.dof)?.version.id == corrected.id)
    #expect(Set(catalog.retained(at: boundary).map(\.id)) == Set([corrected.id, restamped.id]))
    #expect(catalog.retained(at: boundary.addingTimeInterval(40)).map(\.id) == [later.id])
  }

  @Test
  func `ranks current official data ahead of community data and expired data behind both`() {
    let day = 86_400.0
    let versions = [
      version(.nasr, "current", -100, 100, kinds: ["airport", "fix"]),
      version(.ukAIP, "expired", -200, -100, kinds: ["airport"]),
      version(.ofm, "expired", -200, -100, kinds: ["airport"]),
      version(.ourairports, "stale", -40 * day, nil, kinds: ["airport"]),
      version(.openaip, "fresh", -day, nil, kinds: ["airport"]),
      version(.openaip, "stale", -8 * day, nil, dataset: "CH", kinds: ["airport"])
    ]
    let snapshot = SourceCatalog(versions: versions).snapshot(at: boundary)
    let statuses = Dictionary(
      uniqueKeysWithValues: snapshot.ranked.map {
        ($0.key.source.rawValue + $0.key.dataset, $0.value.status)
      })
    #expect(
      statuses == [
        "nasr": .current, "uk_aip": .expired, "ofm": .expired, "ourairports": .stale,
        "openaip": .current, "openaipCH": .stale
      ])
    let order = snapshot.ranking(kinds: ["airport"]).map { $0.version.source }
    #expect(order == [.nasr, .openaip, .openaip, .ourairports, .ukAIP, .ofm])
    #expect(snapshot.token(for: ["airport"]) != snapshot.token(for: ["fix"]))
    #expect(snapshot.ranking(kinds: ["fix"]).map { $0.version.source } == [.nasr])
  }

  @Test
  func `keeps a kind's token through publications that hold none of it`() {
    let nasr = version(.nasr, "current", -100, 100, kinds: ["airport", "fix"])
    let before = SourceCatalog(versions: [nasr]).snapshot(at: boundary)
    let openAIP = version(.openaip, "ch", -10, nil, dataset: "CH", kinds: ["airport"])
    let after = SourceCatalog(versions: [nasr, openAIP]).snapshot(at: boundary)
    #expect(before.token(for: ["fix"]) == after.token(for: ["fix"]))
    #expect(before.token(for: ["airport"]) != after.token(for: ["airport"]))
  }

  @Test
  func `counts staleness from the latest check`() {
    let day = 86_400.0
    var openAIP = version(.openaip, "ch", -2 * day, nil, dataset: "CH", kinds: ["airport"])
    let later = boundary.addingTimeInterval(7 * day)
    #expect(
      SourceCatalog(versions: [openAIP]).snapshot(at: later).best(.openaip, dataset: "CH")?.status
        == .stale)
    openAIP.checkedAt = boundary.addingTimeInterval(5 * day)
    #expect(
      SourceCatalog(versions: [openAIP]).snapshot(at: later).best(.openaip, dataset: "CH")?.status
        == .current)
  }

  @Test
  func `keeps the datasets of a partitioned source apart`() {
    let swiss = version(.openaip, "ch-1", -10, nil, dataset: "CH")
    let german = version(.openaip, "de-1", -10, nil, dataset: "DE")
    let newerSwiss = version(.openaip, "ch-2", -5, nil, dataset: "CH")
    let snapshot = SourceCatalog(versions: [swiss, german, newerSwiss]).snapshot(at: boundary)
    #expect(snapshot.best(.openaip, dataset: "CH")?.version.id == newerSwiss.id)
    #expect(snapshot.best(.openaip, dataset: "DE")?.version.id == german.id)
    #expect(snapshot.best(.openaip) == nil)
  }

  private func version(
    _ source: SourceName, _ cycle: String, _ start: Double, _ end: Double?, dataset: String = "",
    kinds: [String] = []
  ) -> SourceVersion {
    SourceVersion(
      id: UUID(),
      source: source,
      dataset: dataset,
      cycle: cycle,
      effectiveFrom: boundary.addingTimeInterval(start),
      effectiveUntil: end.map { boundary.addingTimeInterval($0) },
      checksum: "fixture",
      parserRevision: "fixture",
      validated: true,
      validation: [
        "record_counts": .object(Dictionary(uniqueKeysWithValues: kinds.map { ($0, .int(1)) }))
      ]
    )
  }
}
