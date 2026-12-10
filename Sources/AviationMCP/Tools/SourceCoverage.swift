import Foundation
import MCP
import SwiftAIXM

extension SourceVersion {
  /// Warnings for parse errors that may have dropped records of the requested kinds, when the
  /// version's territory overlaps `countries`, the countries the query concerns, or when they
  /// are unknown (nil), or when it holds a record of the kind inside the query's geometry
  /// (`located`).
  ///
  /// Field-level errors leave their record in place and mark it with `source_warnings`, so
  /// they don't affect results that don't include that record. Errors for other kinds don't
  /// affect these results at all. Errors without a kind, and those beyond the stored samples,
  /// can't be attributed to a kind, so they count against every requested kind.
  func omissionWarnings(
    for kinds: [String], countries: Set<String>? = nil,
    located: Set<String> = []
  ) -> [String] {
    guard parseErrorCount > 0 else { return [] }
    let relevant = kinds.filter { located.contains($0) || covers(kind: $0, countries: countries) }
    guard !relevant.isEmpty else { return [] }
    let omissions = parseErrorSamples.filter { $0["field"] == nil }
    let attributed = relevant.compactMap { kind -> String? in
      let count = omissions.count { $0["kind"]?.stringValue == kind }
      guard count > 0 else { return nil }
      return "\(source.rawValue) cycle \(cycle): \(count) \(kind) source record(s) could not be "
        + "parsed and may be missing from these results; get_data_status lists the parse errors."
    }
    return attributed + unattributedWarnings(omissions: omissions)
  }

  private func unattributedWarnings(omissions: [[String: Value]]) -> [String] {
    let beyondSamples = parseErrorCount - parseErrorSamples.count
    let count = omissions.count { $0["kind"] == nil } + max(beyondSamples, 0)
    guard count > 0 else { return [] }
    return [
      "\(count) records of \(source.rawValue) cycle \(cycle) could not be read and may be missing."
    ]
  }

  private func covers(kind: String, countries: Set<String>?) -> Bool {
    guard let countries, let territory = territory(kind: kind) else { return true }
    return !territory.isDisjoint(with: Self.nationally(countries))
  }

  /// `countries` with the United States and each of its territories replaced by `US`, so that a
  /// dataset published for the United States matches a territory's records and the reverse.
  private static func nationally(_ countries: Set<String>) -> Set<String> {
    Set(countries.map { SourceName.unitedStatesAndTerritories.contains($0) ? "US" : $0 })
  }

  /// The countries the version's data lies in for a kind, or nil when it is not limited to any.
  private func territory(kind: String) -> Set<String>? {
    guard source.partitioned else {
      return source.coverage(kind: kind).countries.map(Self.nationally)
    }
    if source == .openaip { return Self.nationally([dataset]) }
    return AIXMSource(source, dataset: dataset).map {
      Self.nationally(Set($0.countries.map(\.identifier)))
    }
  }

  private var parseErrorSamples: [[String: Value]] {
    validation?["parse_errors"]?.objectValue?["samples"]?.arrayValue?.compactMap(\.objectValue)
      ?? []
  }
}
