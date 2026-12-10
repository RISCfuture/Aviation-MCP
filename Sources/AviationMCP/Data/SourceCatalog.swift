import Foundation
import MCP

enum SourceName: String, Codable, CaseIterable, Sendable {
  case nasr, cifp, dof, aircraft
  case ourairports, openaip
  case ukAIP = "uk_aip"
  case ukObstacles = "uk_obstacles"
  case ofm
}

/// Whether a source's publisher is an aviation authority or a community project.
enum SourceAuthority: String, Sendable {
  case official, community
}

/// The territory a source covers for a kind of record, and whether it lists every entity there.
struct SourceCoverage: Sendable {
  /// ISO territory codes, or nil for a source that covers the world.
  let countries: Set<String>?
  /// Whether a record the source lacks within its countries does not exist.
  let exhaustive: Bool
  /// The classes of airspace, as ``SourceName/airspaceClass`` names them, that the source lists in
  /// full within its countries even though it is not exhaustive for the whole kind.
  var exhaustiveClasses: Set<String> = []
}

extension SourceName {
  private static let day: TimeInterval = 86_400
  /// The airspace the FAA's controlled and special-use airspace records publish in full: class B,
  /// C and D surface areas and restricted, prohibited, warning and alert areas.
  private static let faaAirspaceClasses: Set<String> = [
    "class_b", "class_c", "class_d", "restricted", "prohibited", "warning", "alert"
  ]
  static let unitedStatesAndTerritories: Set<String> = ["US", "PR", "GU", "VI", "AS", "MP", "UM"]
  private static let unitedKingdomAndCrownDependencies: Set<String> = ["GB", "JE", "GG", "IM"]

  var authority: SourceAuthority {
    switch self {
    case .nasr, .cifp, .dof, .aircraft, .ukAIP, .ukObstacles: .official
    case .ourairports, .openaip, .ofm: .community
    }
  }

  /// How long after its effective date community data is still fresh, or nil for a source whose
  /// currency is its published cycle.
  var staleAfter: TimeInterval? {
    switch self {
    case .openaip: 7 * Self.day
    case .ourairports: 30 * Self.day
    default: nil
    }
  }

  /// Whether every version of the source carries a date after which it is superseded.
  var requiresExpiry: Bool {
    switch self {
    case .aircraft, .ourairports, .openaip: false
    default: true
    }
  }

  /// Whether the source is published in independent datasets, such as a country or region.
  var partitioned: Bool {
    switch self {
    case .openaip, .ofm: true
    default: false
    }
  }

  func coverage(kind: String) -> SourceCoverage {
    switch self {
    case .nasr:
      SourceCoverage(countries: Self.unitedStatesAndTerritories, exhaustive: kind == "airport")
    case .dof:
      SourceCoverage(countries: Self.unitedStatesAndTerritories, exhaustive: kind == "obstacle")
    case .cifp:
      SourceCoverage(
        countries: Self.unitedStatesAndTerritories, exhaustive: false,
        exhaustiveClasses: kind == "airspace" ? Self.faaAirspaceClasses : [])
    case .ukAIP:
      SourceCoverage(
        countries: kind == "obstacle" ? [] : Self.unitedKingdomAndCrownDependencies,
        exhaustive: false)
    case .ukObstacles:
      SourceCoverage(countries: kind == "obstacle" ? ["GB"] : [], exhaustive: false)
    case .aircraft, .ourairports, .openaip, .ofm: SourceCoverage(countries: nil, exhaustive: false)
    }
  }

  /// The order of a source within its tier for a kind; a lower value wins.
  func precedence(kind: String) -> Int {
    switch self {
    case .nasr, .cifp, .dof, .aircraft, .openaip: 0
    case .ukAIP, .ukObstacles, .ofm: 1
    case .ourairports: 2
    }
  }
}

/// A source and the dataset, such as an OpenAIP country, that is published independently of the
/// source's other datasets. An unpartitioned source has the empty dataset.
struct SourcePartition: Hashable, Sendable {
  let source: SourceName
  let dataset: String

  init(_ source: SourceName, dataset: String = "") {
    self.source = source
    self.dataset = dataset
  }
}

struct SourceVersion: Codable, Sendable {
  let id: UUID
  let source: SourceName
  /// The partition of the source the version holds, such as an OpenAIP country.
  var dataset: String = ""
  let cycle: String
  let effectiveFrom: Date
  let effectiveUntil: Date?
  let checksum: String
  let parserRevision: String
  var validated: Bool
  var importedAt: Date = .now
  var validation: [String: Value]?
  /// When a later check last confirmed this version to be the newest data of its partition.
  var checkedAt: Date?

  var partition: SourcePartition { SourcePartition(source, dataset: dataset) }
}

/// How a version relates to the instant a snapshot is taken.
enum VersionStatus: String, Sendable {
  /// Effective and, for community data, fresh.
  case current
  /// Effective community data older than its source's freshness threshold.
  case stale
  /// Past its effective-until date.
  case expired
  /// Not yet effective.
  case next
}

/// A version together with the standing that decides which source answers a query.
struct RankedVersion: Sendable {
  private static let tierWidth = 10

  let version: SourceVersion
  let status: VersionStatus

  /// 0 for current official data, then fresh community, stale community, expired official and
  /// expired community data; upcoming data is not yet ranked and sorts last.
  var tier: Int {
    switch (status, version.source.authority) {
    case (.current, .official): 0
    case (.current, .community): 1
    case (.stale, _): 2
    case (.expired, .official): 3
    case (.expired, .community): 4
    case (.next, _): 5
    }
  }

  /// A lower rank wins over a higher one.
  func rank(kind: String) -> Int {
    tier * Self.tierWidth + version.source.precedence(kind: kind)
  }
}

/// A ranked version's rank for one kind of record.
struct KindRank: Sendable {
  let version: SourceVersion
  let kind: String
  let rank: Int
}

struct SourceSnapshot: Sendable {
  private static let awaitingReplacement =
    "The replacement release scheduled for that time has not been published yet; "
    + "it is published as soon as the FAA posts it and it passes validation."

  /// The best version of each partition: its current version, or else its latest expired one.
  var ranked: [SourcePartition: RankedVersion] = [:]
  var next: [SourcePartition: SourceVersion] = [:]

  /// The effective versions, one per source, as call sites that are not yet partition-aware read
  /// them.
  var versions: [SourceName: SourceVersion] {
    Dictionary(
      ranked.values.filter { $0.status != .expired }
        .sorted { $0.version.dataset < $1.version.dataset }.map { ($0.version.source, $0.version) }
    ) { first, _ in first }
  }

  /// Identifies the effective versions, so a cursor does not outlive a publication.
  var token: String {
    ranked.values.filter { $0.status != .expired }.map { $0.version.id.uuidString }.sorted()
      .joined(separator: ",")
  }

  /// The current version of a partition, or else its latest expired one.
  func best(_ source: SourceName, dataset: String = "") -> RankedVersion? {
    ranked[SourcePartition(source, dataset: dataset)]
  }

  /// Every ranked version with its rank for each of `kinds`, best first. A version holding no
  /// records of a kind contributes nothing to it.
  func ranking(kinds: [String]) -> [KindRank] {
    kinds.flatMap { kind in
      ranked.values.filter { $0.version.holdsRecords(of: kind) }.map {
        KindRank(version: $0.version, kind: kind, rank: $0.rank(kind: kind))
      }
    }.sorted {
      ($0.kind, $0.rank, $0.version.id.uuidString) < ($1.kind, $1.rank, $1.version.id.uuidString)
    }
  }

  /// Identifies the versions and ranks answering queries for `kinds`, so a cursor does not outlive
  /// a change to either.
  func token(for kinds: [String]) -> String {
    Normalization.checksum(
      Data(
        ranking(kinds: kinds).map { "\($0.version.id)|\($0.kind)|\($0.rank)" }.joined(
          separator: "\n"
        ).utf8))
  }

  /// The ranked partitions of `source`, best first.
  func partitions(of source: SourceName) -> [RankedVersion] {
    ranked.values.filter { $0.version.source == source }
      .sorted { ($0.tier, $0.version.dataset) < ($1.tier, $1.version.dataset) }
  }

  /// The status of the best partition of `source`, or `unavailable` when it has none.
  func status(of source: SourceName) -> String {
    partitions(of: source).first?.status.rawValue ?? "unavailable"
  }

  /// The status of the best version holding any of `kinds`, or nil when none holds them.
  func standing(of kinds: [String]) -> VersionStatus? {
    ranking(kinds: kinds).min { $0.rank < $1.rank }
      .flatMap { rankedVersion($0.version.id)?.status }
  }

  /// The snapshot restricted to the versions of `sources`.
  func limited(to sources: Set<SourceName>) -> Self {
    Self(
      ranked: ranked.filter { sources.contains($0.key.source) },
      next: next.filter { sources.contains($0.key.source) })
  }

  /// The best version of a source, current or else its latest expired one, or throws an error
  /// explaining its absence.
  func requireBest(_ source: SourceName) throws -> SourceVersion {
    guard let version = best(source)?.version else {
      throw StorageError.unavailable(source, reason: unavailability(of: source))
    }
    return version
  }

  /// Explains why a source has no effective version and when one is expected.
  func unavailability(of source: SourceName) -> String? {
    let partition = SourcePartition(source)
    guard versions[source] == nil else { return nil }
    let expired = best(source).flatMap { ranked in
      ranked.version.effectiveUntil.map {
        "\(source.rawValue) release \(ranked.version.cycle) expired at \($0.ISO8601Format())."
      }
    }
    let expected =
      next[partition].map {
        "Release \($0.cycle) becomes effective at \($0.effectiveFrom.ISO8601Format())."
      } ?? expired.map { _ in Self.awaitingReplacement }
    let explanation = [expired, expected].compactMap(\.self)
    return explanation.isEmpty ? nil : explanation.joined(separator: " ")
  }

  /// The newest published version of a partition, against which a replacement is compared.
  func baseline(for partition: SourcePartition) -> SourceVersion? {
    next[partition] ?? ranked[partition]?.version
  }

  /// The versions a repeated release is compared with: effective and upcoming ones.
  var published: [SourceVersion] {
    ranked.values.filter { $0.status != .expired }.map(\.version) + Array(next.values)
  }
}

struct SourceCatalog: Sendable {
  let versions: [SourceVersion]

  /// Validated versions, keeping only the latest import of each partition cycle.
  private var imports: [SourceVersion] {
    Dictionary(grouping: versions.filter(\.validated)) {
      "\($0.source.rawValue)/\($0.dataset)/\($0.cycle)"
    }
    .values.compactMap { $0.max { $0.importedAt < $1.importedAt } }
  }

  func snapshot(at instant: Date) -> SourceSnapshot {
    let retained = retained(at: instant)
    var ranked = Dictionary(
      uniqueKeysWithValues: retained.compactMap { version -> (SourcePartition, RankedVersion)? in
        let status = status(of: version, at: instant)
        return status == .next
          ? nil : (version.partition, RankedVersion(version: version, status: status))
      })
    if let nasr = ranked[SourcePartition(.nasr)], let cifp = ranked[SourcePartition(.cifp)],
      nasr.status != .expired, cifp.status != .expired, nasr.version.cycle != cifp.version.cycle
    {
      ranked[SourcePartition(.cifp)] = nil
    }
    return SourceSnapshot(
      ranked: ranked,
      next: Dictionary(
        uniqueKeysWithValues: retained.filter { $0.effectiveFrom > instant }.map {
          ($0.partition, $0)
        }
      ))
  }

  /// The current and nearest next version of each partition, plus its most recently expired
  /// version while it has no current one, which keeps its records so that it can answer in place of
  /// the current data it lacks.
  func retained(at instant: Date) -> [SourceVersion] {
    let imports = imports
    return Set(imports.map(\.partition)).flatMap { partition in
      let candidates = imports.filter { $0.partition == partition }
      let current = candidates.filter { $0.isEffective(at: instant) }.max(by: olderFirst)
      let next = candidates.filter { $0.effectiveFrom > instant }.min(by: earlierFirst)
      let lapsed =
        current == nil
        ? candidates.filter { $0.isExpired(at: instant) }.max {
          ($0.effectiveUntil ?? .distantPast) < ($1.effectiveUntil ?? .distantPast)
        } : nil
      return [current, next, lapsed].compactMap(\.self)
    }
  }

  private func status(of version: SourceVersion, at instant: Date) -> VersionStatus {
    if version.isExpired(at: instant) { return .expired }
    if version.effectiveFrom > instant { return .next }
    return version.isStale(at: instant) ? .stale : .current
  }
}

extension SourceVersion {
  func isEffective(at instant: Date) -> Bool {
    validated && effectiveFrom <= instant && effectiveUntil.map { instant < $0 } != false
  }

  func isExpired(at instant: Date) -> Bool {
    effectiveUntil.map { $0 <= instant } == true
  }

  /// Whether the version stored at least one record of `kind`.
  func holdsRecords(of kind: String) -> Bool {
    (validation?["record_counts"]?.objectValue?[kind]?.intValue ?? 0) > 0
  }

  /// When community data goes stale unless it is published again or confirmed unchanged first,
  /// or nil for a source whose currency is its published cycle.
  var staleSince: Date? {
    source.staleAfter.map { max(effectiveFrom, checkedAt ?? effectiveFrom).addingTimeInterval($0) }
  }

  /// Whether community data has gone longer than its source's freshness threshold without being
  /// published or confirmed unchanged.
  func isStale(at instant: Date) -> Bool {
    staleSince.map { $0 <= instant } == true
  }
}

private func newestFirst(_ left: SourceVersion, _ right: SourceVersion) -> Bool {
  left.effectiveFrom == right.effectiveFrom
    ? left.importedAt > right.importedAt : left.effectiveFrom > right.effectiveFrom
}

private func olderFirst(_ left: SourceVersion, _ right: SourceVersion) -> Bool {
  newestFirst(right, left)
}

private func earlierFirst(_ left: SourceVersion, _ right: SourceVersion) -> Bool {
  left.effectiveFrom == right.effectiveFrom
    ? left.importedAt > right.importedAt : left.effectiveFrom < right.effectiveFrom
}
