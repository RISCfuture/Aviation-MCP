public import Foundation
import MCP

/// Refuses to publish a release that lost data a published release of the same source contains.
struct ReleaseCompleteness {
  /// The validation key listing record families that failed to parse as a whole.
  static let failedFamiliesKey = "failed_record_families"
  private static let maximumCountDrop = 0.1
  private static let minimumComparableCount = 100

  let baselines: [SourcePartition: SourceVersion]
  let reviewed: Set<ReviewedCount>

  init(snapshot: SourceSnapshot, reviewed: Set<ReviewedCount> = ReviewedCount.approved) {
    self.reviewed = reviewed
    let partitions = Set(snapshot.ranked.keys).union(snapshot.next.keys)
    baselines = Dictionary(
      uniqueKeysWithValues: partitions.compactMap { partition in
        snapshot.baseline(for: partition).map { (partition, $0) }
      })
  }

  func verify(_ staged: StagedImport) throws {
    let counts = Dictionary(grouping: staged.records, by: \.versionID).mapValues { records in
      Dictionary(grouping: records, by: \.kind).mapValues(\.count)
    }
    try verify(staged.versions, counts: counts)
  }

  /// Verifies versions already inserted, whose validation holds their `record_counts`.
  func verify(inserted versions: [SourceVersion]) throws {
    try verify(
      versions,
      counts: Dictionary(
        uniqueKeysWithValues: versions.map { version in
          (
            version.id,
            (version.validation?["record_counts"]?.objectValue ?? [:]).compactMapValues(\.intValue)
          )
        }))
  }

  private func verify(_ versions: [SourceVersion], counts: [UUID: [String: Int]]) throws {
    let problems = versions.flatMap { version in
      Self.failedFamilies(version) + missingRecords(version, counts: counts[version.id] ?? [:])
    }
    guard problems.isEmpty else { throw IncompleteReleaseError(problems: problems) }
  }

  private static func failedFamilies(_ version: SourceVersion) -> [String] {
    (version.validation?[failedFamiliesKey]?.arrayValue ?? []).compactMap(\.stringValue).map {
      "\(name(of: version)): the \($0) record family failed to parse."
    }
  }

  private func missingRecords(_ version: SourceVersion, counts: [String: Int]) -> [String] {
    guard let baseline = baselines[version.partition],
      let published = baseline.validation?["record_counts"]?.objectValue
    else { return [] }
    return published.keys.sorted().compactMap { kind in
      let count = counts[kind] ?? 0
      guard let expected = published[kind]?.intValue, Self.isMissing(count, expected: expected),
        !isReviewed(count, of: kind, in: version)
      else { return nil }
      return "\(Self.name(of: version)): \(count) \(kind) records, "
        + "compared with \(expected) in published release \(baseline.cycle)."
    }
  }

  private func isReviewed(_ count: Int, of kind: String, in version: SourceVersion) -> Bool {
    reviewed.contains(
      ReviewedCount(version.partition, cycle: version.cycle, kind: kind, count: count))
  }

  private static func name(of version: SourceVersion) -> String {
    let source = [version.source.rawValue, version.dataset].filter { !$0.isEmpty }
    return "\(source.joined(separator: "/")) \(version.cycle)"
  }

  private static func isMissing(_ count: Int, expected: Int) -> Bool {
    expected > 0 && count == 0
      || expected >= minimumComparableCount
        && Double(count) < Double(expected) * (1 - maximumCountDrop)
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
