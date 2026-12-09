import Foundation
import MCP

struct ToolResult: Codable, Sendable {
  var results: [Value]
  var sources: [SourceStamp] = []
  var completeness = "complete"
  var warnings: [String] = []
  var nextCursor: String?
  var retrievedAt = Date.now.ISO8601Format()
  var rateLimits: Value?
  var liveSources: [LiveSourceStamp] = []
  var error: Value?
  /// Plain-language statements about the standing of the data, which a presenter may add.
  var notices: [String]?
  /// A compact text rendering that replaces the JSON text content when a presenter supplies one.
  var markdown: String?

  private enum CodingKeys: String, CodingKey {
    case results, sources, completeness, warnings, nextCursor, retrievedAt, rateLimits
    case liveSources, error, notices
  }

  func response() throws -> CallTool.Result {
    var bounded = self
    bounded.results = try results.map { try GeometryPayload.bounded($0.trimmingSinglePrecision) }
    if bounded.results.contains(where: { $0.objectValue?["geometry_omitted"] == true }) {
      bounded.completeness = "partial"
      bounded.warnings.append(
        "Geometry exceeds the 32768-byte per-record limit; some geometry fields were omitted.")
    }
    return CallTool.Result(
      content: try bounded.textContent(), structuredContent: try .encoded(bounded),
      isError: error != nil)
  }

  /// The result serialized as JSON text, preceded by a plain summary of any error, for clients
  /// that show the model only text content.
  private func textContent() throws -> [Tool.Content] {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .iso8601
    let json = try markdown ?? String(bytes: encoder.encode(self), encoding: .utf8)
    let summary = error.map(ToolErrorSummary.text)
    return [summary, json].compactMap { $0 }.map { .text(text: $0, annotations: nil, _meta: nil) }
  }
}

/// A one-line-per-cause description of a tool error: its code, message and any retry time.
enum ToolErrorSummary {
  static func text(_ error: Value) -> String {
    let fields = error.objectValue ?? [:]
    let code = fields["code"]?.stringValue ?? "error"
    let headline = "Error \(code): \(message(fields) ?? "The request could not be completed.")"
    let causes = (fields["providers"]?.arrayValue ?? []).compactMap(\.objectValue).map(cause)
    return ([headline + retry(fields)] + causes).joined(separator: "\n")
  }

  private static func message(_ fields: [String: Value]) -> String? {
    (fields["message"] ?? fields["reason"])?.stringValue
  }

  private static func cause(_ provider: [String: Value]) -> String {
    let name = provider["provider"]?.stringValue ?? "provider"
    return "\(name): \(message(provider) ?? "unavailable")" + retry(provider)
  }

  private static func retry(_ fields: [String: Value]) -> String {
    fields["retryAt"]?.stringValue.map { " Retry after \($0)." } ?? ""
  }
}

struct LiveSourceStamp: Codable, Sendable {
  let provider: String
  let retrievedAt: String
  var observationTime: String?
  var validFrom: String?
  var validUntil: String?
}

/// The source version a result was drawn from, with the standing that let it answer;
/// get_data_status reports the full provenance.
struct SourceStamp: Codable, Sendable {
  let source: String
  /// The independently published part of a partitioned source, such as an OpenAIP country.
  let dataset: String?
  let cycle: String
  let effectiveFrom: String
  let effectiveUntil: String?
  /// `official` for an aviation authority's data, `community` for a community project's.
  let authority: String
  /// `current`, `stale`, `expired` or `next`.
  let status: String
  /// When community data went stale, for a stale version.
  let staleSince: String?
  let license: String
  let attribution: String
  /// A short unique name a record can cite.
  var ref: String?
  /// The version's effective period relative to now.
  var timing: String?

  init(_ ranked: RankedVersion) {
    self.init(ranked.version, status: ranked.status)
  }

  init(_ version: SourceVersion, status: VersionStatus) {
    source = version.source.rawValue
    dataset = version.dataset.isEmpty ? nil : version.dataset
    cycle = version.cycle
    effectiveFrom = version.effectiveFrom.ISO8601Format()
    effectiveUntil = version.effectiveUntil?.ISO8601Format()
    authority = version.source.authority.rawValue
    self.status = status.rawValue
    staleSince = status == .stale ? version.staleSince?.ISO8601Format() : nil
    license = version.source.license
    attribution = version.source.attribution
  }
}

extension SourceSnapshot {
  /// The stamp of a version with its standing in this snapshot; a version the snapshot does not
  /// rank is upcoming.
  func stamp(_ version: SourceVersion) -> SourceStamp {
    let ranked = ranked[version.partition].flatMap { $0.version.id == version.id ? $0 : nil }
    return SourceStamp(version, status: ranked?.status ?? .next)
  }

  /// The ranked version with `id`, if the snapshot ranks it.
  func rankedVersion(_ id: UUID) -> RankedVersion? {
    ranked.values.first { $0.version.id == id }
  }

  /// A warning for each of `versions` that answers although it is expired or stale.
  func notices(for versions: [SourceVersion]) -> [String] {
    versions.compactMap { version in
      let name = [version.source.rawValue, version.dataset].filter { !$0.isEmpty }.joined(
        separator: " ")
      switch stamp(version).status {
      case VersionStatus.expired.rawValue:
        return "\(name) release \(version.cycle) expired"
          + (version.effectiveUntil.map { " at \($0.ISO8601Format())" } ?? "")
          + "; no current release is published, so it answers and may be out of date."
      case VersionStatus.stale.rawValue:
        return "\(name) release \(version.cycle) is community data that has not been refreshed "
          + "since \(version.staleSince?.ISO8601Format() ?? "its freshness interval ended")."
      default: return nil
      }
    }
  }
}

/// A source version's full provenance and validation detail.
struct SourceProvenance: Codable, Sendable {
  let source: String
  let cycle: String
  let effectiveFrom: String
  let effectiveUntil: String?
  let checksum: String
  let parserRevision: String
  let validation: [String: Value]?

  init(_ version: SourceVersion) {
    source = version.source.rawValue
    cycle = version.cycle
    effectiveFrom = version.effectiveFrom.ISO8601Format()
    effectiveUntil = version.effectiveUntil?.ISO8601Format()
    checksum = version.checksum
    parserRevision = version.parserRevision
    validation = version.validation
  }
}

extension Value {
  /// The value with every fractional double that is exactly a `Float` replaced by that
  /// `Float`'s shortest decimal, so single-precision source values read as published.
  var trimmingSinglePrecision: Self {
    switch self {
    case .double(let number): .double(Self.shortestSinglePrecision(number))
    case .array(let values): .array(values.map(\.trimmingSinglePrecision))
    case .object(let fields): .object(fields.mapValues(\.trimmingSinglePrecision))
    default: self
    }
  }

  private static func shortestSinglePrecision(_ number: Double) -> Double {
    guard number.isFinite, number != number.rounded(), let single = Float(exactly: number) else {
      return number
    }
    return Double(single.description) ?? number
  }
}
