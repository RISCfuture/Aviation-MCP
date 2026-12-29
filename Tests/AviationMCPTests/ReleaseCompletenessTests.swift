import Foundation
import MCP
import Testing

@testable import AviationMCP

struct `Release completeness` {
  @Test
  func `withholds releases that lose record families or published records`() throws {
    var published = SourceVersion(
      id: UUID(), source: .nasr, cycle: "2026-10-29", effectiveFrom: .now, effectiveUntil: nil,
      checksum: "fixture", parserRevision: "fixture", validated: true)
    published.validation = ["record_counts": ["airport": 1000, "fix": 500, "fss": 10]]
    let gate = ReleaseCompleteness(
      snapshot: SourceSnapshot(
        ranked: [.init(.nasr): RankedVersion(version: published, status: .current)]))
    let staged = { (counts: [String: Int], families: [String]) in
      var version = published
      version.validation = [
        ReleaseCompleteness.failedFamiliesKey: .array(families.map(Value.string))
      ]
      let records = counts.flatMap { kind, count in
        (0..<count).map {
          AviationRecord(
            versionID: version.id, kind: kind, id: "\($0)", identifier: "\($0)", name: kind)
        }
      }
      return StagedImport(versions: [version], records: records)
    }
    try gate.verify(staged(["airport": 950, "fix": 500, "fss": 5], []))
    for incomplete in [
      staged(["airport": 1000, "fix": 400, "fss": 10], []),
      staged(["airport": 1000, "fix": 500], []),
      staged(["airport": 1000, "fix": 500, "fss": 10], ["fix"])
    ] {
      #expect(throws: IncompleteReleaseError.self) { try gate.verify(incomplete) }
    }
  }

  @Test
  func `publishes a smaller release only at the counts a review approved`() throws {
    let release = { (cycle: String, counts: [String: Value], failedFamilies: [Value]) in
      var version = SourceVersion(
        id: UUID(), source: .ofm, dataset: "lbsr", cycle: cycle, effectiveFrom: .now,
        effectiveUntil: nil, checksum: "fixture", parserRevision: "fixture", validated: true)
      version.validation = [
        "record_counts": .object(counts),
        ReleaseCompleteness.failedFamiliesKey: .array(failedFamilies)
      ]
      return version
    }
    let published = release("2612", ["airspace": 250, "navaid": 200], [])
    let gate = ReleaseCompleteness(
      snapshot: SourceSnapshot(
        ranked: [published.partition: RankedVersion(version: published, status: .current)]),
      reviewed: [ReviewedCount(published.partition, cycle: "2613", kind: "airspace", count: 216)])
    try gate.verify(inserted: [release("2613", ["airspace": 216, "navaid": 200], [])])
    let withheld = #expect(throws: IncompleteReleaseError.self) {
      try gate.verify(inserted: [release("2613", ["airspace": 215, "navaid": 200], [])])
    }
    #expect(
      withheld?.problems == [
        "ofm/lbsr 2613: 215 airspace records, compared with 250 in published release 2612."
      ])
    for unreviewed in [
      release("2701", ["airspace": 216, "navaid": 200], []),
      release("2613", ["airspace": 216, "navaid": 100], []),
      release("2613", ["airspace": 216, "navaid": 200], ["airspace"])
    ] {
      #expect(throws: IncompleteReleaseError.self) { try gate.verify(inserted: [unreviewed]) }
    }
  }
}
