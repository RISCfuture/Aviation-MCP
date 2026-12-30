public import Foundation
import MCP
import SQLKit

/// Compares a staged release with the published release of its source, to find data it lost.
///
/// A community release that lost data is withheld. An official release is published regardless,
/// because its current cycle is what pilots must use; what it lost is recorded in its validation,
/// so that answers and the ingestion alert report it.
struct ReleaseCompleteness {
  /// The validation key listing record families that failed to parse as a whole.
  static let failedFamiliesKey = "failed_record_families"
  /// The validation key holding what a published release lacks, by record kind.
  static let shortfallsKey = "shortfalls"
  /// The validation key holding how many records a published release should have had, by the record
  /// kinds it lacks. Later releases are compared with it, so a loss is reported until the records
  /// return or the lower count is reviewed.
  static let expectedCountsKey = "expected_counts"
  private static let recordCountsKey = "record_counts"
  private static let maximumCountDrop = 0.1

  let baselines: [SourcePartition: SourceVersion]
  let reviewed: Set<ReviewedCount>
  private let airspaceTypes: AirspaceTypeCounts

  /// - Parameter airspaceTypes: The airspace of the published versions, by type. Airspace of a
  ///   version it lacks is compared as a whole.
  init(
    snapshot: SourceSnapshot, airspaceTypes: AirspaceTypeCounts = [:],
    reviewed: Set<ReviewedCount> = ReviewedCount.approved
  ) {
    self.reviewed = reviewed
    self.airspaceTypes = airspaceTypes
    let partitions = Set(snapshot.ranked.keys).union(snapshot.next.keys)
    baselines = Dictionary(
      uniqueKeysWithValues: partitions.compactMap { partition in
        snapshot.baseline(for: partition).map { (partition, $0) }
      })
  }

  private static func isMissing(_ count: Int, expected: Int, minimum: Int) -> Bool {
    expected > 0 && count == 0
      || expected >= minimum && Double(count) < Double(expected) * (1 - maximumCountDrop)
  }

  private static func name(of version: SourceVersion) -> String {
    let source = [version.source.rawValue, version.dataset].filter { !$0.isEmpty }
    return "\(source.joined(separator: "/")) \(version.cycle)"
  }

  private static func failedFamilies(_ version: SourceVersion) -> [Shortfall] {
    (version.validation?[failedFamiliesKey]?.arrayValue ?? []).compactMap(\.stringValue).map {
      Shortfall(kind: $0, detail: "\(name(of: version)): the \($0) record family failed to parse.")
    }
  }

  /// Returns the release to publish, whose official versions record what they lack.
  ///
  /// - Throws: ``IncompleteReleaseError`` when a community version lost data, or when an official
  ///   version holds no records at all and so presents nothing of its cycle.
  func verified(_ staged: StagedImport) throws -> StagedImport {
    let records = Dictionary(grouping: staged.records, by: \.versionID)
    let counts = records.mapValues { Dictionary(grouping: $0, by: \.kind).mapValues(\.count) }
    let types = records.mapValues(AviationRecord.airspaceTypeCounts)
    let versions = try staged.versions.map { version in
      let shortfalls = shortfalls(
        of: version, counts: counts[version.id] ?? [:], airspaceTypes: types[version.id])
      guard version.source.authority == .official, records[version.id] != nil else {
        try Self.withhold(for: shortfalls)
        return version
      }
      return version.recording(shortfalls)
    }
    return StagedImport(versions: versions, records: staged.records)
  }

  /// Verifies community versions already inserted, whose validation holds their `record_counts`.
  func verify(inserted versions: [SourceVersion], airspaceTypes: AirspaceTypeCounts) throws {
    try Self.withhold(
      for: versions.flatMap { version in
        shortfalls(
          of: version,
          counts: version.counts(Self.recordCountsKey) ?? [:],
          airspaceTypes: airspaceTypes[version.id])
      })
  }

  private static func withhold(for shortfalls: [Shortfall]) throws {
    guard shortfalls.isEmpty else {
      throw IncompleteReleaseError(problems: shortfalls.map(\.detail))
    }
  }

  private func shortfalls(
    of version: SourceVersion, counts: [String: Int], airspaceTypes: [String: Int]?
  ) -> [Shortfall] {
    Self.failedFamilies(version)
      + missingRecords(version, counts: counts, airspaceTypes: airspaceTypes ?? [:])
  }

  private func missingRecords(
    _ version: SourceVersion, counts: [String: Int], airspaceTypes: [String: Int]
  ) -> [Shortfall] {
    guard let baseline = baselines[version.partition],
      let published = baseline.counts(Self.recordCountsKey)
    else { return [] }
    let complete = published.merging(
      baseline.counts(Self.expectedCountsKey) ?? [:], uniquingKeysWith: max)
    let expected = RecordTally.tallies(
      of: version.source, counts: complete, airspaceTypes: self.airspaceTypes[baseline.id])
    let found = RecordTally.tallies(
      of: version.source, counts: counts,
      airspaceTypes: self.airspaceTypes[baseline.id] == nil ? nil : airspaceTypes)
    return expected.keys.sorted { $0.name < $1.name }.compactMap { tally in
      let count = found[tally] ?? 0
      guard let expected = expected[tally],
        Self.isMissing(count, expected: expected, minimum: tally.minimumComparableCount),
        !isReviewed(count, of: tally.name, in: version)
      else { return nil }
      let compared =
        published[tally.kind] == complete[tally.kind]
        ? "published release \(baseline.cycle)" : "the last complete release"
      return Shortfall(
        kind: tally.kind, expected: expected,
        detail: "\(Self.name(of: version)): \(count) \(tally.name) records, "
          + "compared with \(expected) in \(compared).")
    }
  }

  private func isReviewed(_ count: Int, of kind: String, in version: SourceVersion) -> Bool {
    reviewed.contains(
      ReviewedCount(version.partition, cycle: version.cycle, kind: kind, count: count))
  }
}

/// Data a release lacks, compared with the published release of its source.
struct Shortfall: Sendable {
  /// The kind of the missing records.
  let kind: String
  /// How many records of the kind there should be, when the loss is one of number.
  var expected: Int?
  let detail: String
}

/// A group of records whose number is compared between releases.
private struct RecordTally: Hashable {
  /// The fewest records of a group whose relative change means anything.
  private static let minimumRecords = 100
  /// A chart lists few controlled airspaces, and each of them matters.
  private static let minimumControlledAirspaces = 10

  let kind: String
  let name: String
  let minimumComparableCount: Int

  private init(kind: String, name: String? = nil, minimum: Int = Self.minimumRecords) {
    self.kind = kind
    self.name = name ?? kind
    minimumComparableCount = minimum
  }

  /// The records of each kind. When the types of a community source's airspace are known, its
  /// controlled airspace is also counted by itself, and temporarily reserved airspace, which
  /// publishers add and remove freely, is not counted.
  static func tallies(
    of source: SourceName, counts: [String: Int], airspaceTypes: [String: Int]?
  ) -> [Self: Int] {
    var tallies = Dictionary(uniqueKeysWithValues: counts.map { (Self(kind: $0), $1) })
    let airspace = Self(kind: CompositeQuery.airspaceKind)
    guard source.authority == .community, let airspaceTypes, let total = tallies[airspace],
      let vocabulary = AirspaceVocabulary(source)?.kinds
    else { return tallies }
    let count = { (matches: (AirspaceKind) -> Bool) in
      airspaceTypes.filter { type, _ in vocabulary[type].map(matches) == true }.values.reduce(0, +)
    }
    tallies[airspace] = total - count(\.isTemporarilyReserved)
    let controlled = Self(
      kind: airspace.kind, name: "controlled airspace", minimum: Self.minimumControlledAirspaces)
    tallies[controlled] = count { $0.family == .controlled }
    return tallies
  }
}

/// How many airspace records of each type each version holds.
typealias AirspaceTypeCounts = [UUID: [String: Int]]

extension AviationStore {
  /// The check that releases of `versions`' partitions must pass, with the airspace of the
  /// community releases they replace.
  func completeness(replacing versions: [SourceVersion]) async throws -> ReleaseCompleteness {
    let snapshot = try await snapshot()
    let baselines = versions.filter { $0.source.authority == .community }
      .compactMap { snapshot.baseline(for: $0.partition)?.id }
    return ReleaseCompleteness(
      snapshot: snapshot, airspaceTypes: try await airspaceTypeCounts(of: baselines))
  }

  private func airspaceTypeCounts(of versionIDs: [UUID]) async throws -> AirspaceTypeCounts {
    try await withSnapshot { sql, _ in try await Self.airspaceTypeCounts(of: versionIDs, on: sql) }
  }

  /// The airspace of each type that the versions hold.
  static func airspaceTypeCounts(
    of versionIDs: [UUID], on sql: any SQLDatabase
  ) async throws -> AirspaceTypeCounts {
    struct Row: Decodable {
      let version: UUID
      let type: String
      let total: Int
    }
    let rows = try await sql.raw(
      """
      SELECT version_id AS version, COALESCE(data->>'airspace_type', '') AS type, count(*) AS total
      FROM aviation_records
      WHERE version_id = ANY(\(bind: versionIDs)) AND kind = \(bind: CompositeQuery.airspaceKind)
      GROUP BY 1, 2
      """
    ).all(decoding: Row.self)
    return rows.reduce(into: [:]) { $0[$1.version, default: [:]][$1.type] = $1.total }
  }
}

extension AviationRecord {
  fileprivate static func airspaceTypeCounts(_ records: [Self]) -> [String: Int] {
    records.filter { $0.kind == CompositeQuery.airspaceKind }.reduce(into: [:]) {
      $0[$1.data["airspace_type"]?.stringValue ?? "", default: 0] += 1
    }
  }
}

extension SourceVersion {
  /// What the published version lacks of each record kind, compared with the release before it.
  var shortfalls: [String: [String]] {
    (validation?[ReleaseCompleteness.shortfallsKey]?.objectValue ?? [:])
      .mapValues { ($0.arrayValue ?? []).compactMap(\.stringValue) }
  }

  /// The number of records of each kind that the validation holds under `key`.
  fileprivate func counts(_ key: String) -> [String: Int]? {
    validation?[key]?.objectValue?.compactMapValues(\.intValue)
  }

  fileprivate func recording(_ shortfalls: [Shortfall]) -> Self {
    guard !shortfalls.isEmpty else { return self }
    var version = self
    version.validation = (validation ?? [:]).merging(
      [
        ReleaseCompleteness.shortfallsKey: .object(
          Dictionary(grouping: shortfalls, by: \.kind)
            .mapValues { .array($0.map { .string($0.detail) }) }),
        ReleaseCompleteness.expectedCountsKey: .object(
          Dictionary(
            shortfalls.compactMap { shortfall in
              shortfall.expected.map { (shortfall.kind, .int($0)) }
            }, uniquingKeysWith: { first, _ in first }))
      ], uniquingKeysWith: { _, new in new })
    return version
  }
}

extension SourceSnapshot {
  /// A warning for each current release known to lack records of `kinds`.
  func shortfalls(of kinds: [String]) -> [String] {
    ranked.values.map(\.version).flatMap { version in
      kinds.flatMap { version.shortfalls[$0] ?? [] }
    }.sorted().map { "Records may be missing, which does not mean they do not exist. \($0)" }
  }
}

/// A staged release that is withheld from publication because it is incomplete.
public struct IncompleteReleaseError: LocalizedError {
  /// The process exit status that reports a withheld release to the ingestion workflow.
  public static let exitStatus: Int32 = 3

  /// Each way in which the staged release is incomplete.
  public let problems: [String]

  public var errorDescription: String? { "Release withheld from publication." }

  public var failureReason: String? {
    "The release is incomplete, so the published data is unchanged: "
      + problems.joined(separator: " ")
  }
}
