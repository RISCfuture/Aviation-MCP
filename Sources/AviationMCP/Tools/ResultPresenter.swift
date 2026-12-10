import Foundation
import MCP

/// The stamps of the versions a result drew on, in the order the result lists them.
struct ResultSources: Sendable {
  private(set) var stamps: [SourceStamp] = []
  private var positions: [UUID: Int] = [:]

  /// The position of a version's stamp, or nil for a version the result does not list.
  func position(of versionID: UUID) -> Int? { positions[versionID] }

  /// Lists `ranked` unless the result already lists it.
  mutating func include(_ ranked: RankedVersion) {
    guard positions[ranked.version.id] == nil else { return }
    positions[ranked.version.id] = stamps.count
    stamps.append(SourceStamp(ranked))
  }
}

/// Lists each source once under a short `ref`, marks records with the `ref` they came from, and
/// adds plain-language `notices` about data that is expired, stale, or community-maintained.
enum ResultPresenter {
  private static let source = "source"
  private static let fieldSources = "fieldSources"

  /// The record members the presenter adds, which every reshaping of a record keeps.
  static let provenanceFields = [source, fieldSources]

  /// The JSON Schema of a result's `sources` member.
  static let sourcesSchema: Value = .object([
    "type": "array", "items": .object(["type": "object", "required": ["ref"]]),
    "description": .string(
      "Source versions the results came from, each with a ref that records cite in `source` "
        + "and `fieldSources`, plus its authority and status.")
  ])

  /// The record of `entity`, marked with the refs of the sources it came from.
  static func present(_ entity: CompositeEntity, sources: ResultSources) -> Value {
    var record = entity.record
    record[source] = reference(entity.versionID, in: sources).map(Value.string)
    let fields = entity.fieldSources.compactMapValues { reference($0, in: sources) }
    if !fields.isEmpty { record[fieldSources] = .object(fields.mapValues(Value.string)) }
    return .object(record)
  }

  /// The finished result, whose sources carry refs and whose notices describe their standing.
  static func finish(_ result: ToolResult) -> ToolResult {
    var finished = result
    finished.sources = result.sources.map { $0.withRef() }
    let notices = finished.sources.compactMap(\.notice)
    finished.notices = notices.isEmpty ? nil : notices
    return finished
  }

  private static func reference(_ versionID: UUID, in sources: ResultSources) -> String? {
    sources.position(of: versionID).map { sources.stamps[$0].citation }
  }
}

extension SourceStamp {
  /// The stamp's name as a record cites it, such as `openaip:GB:2026-12-01`.
  var citation: String {
    ([source, dataset].compactMap { $0 } + [cycle]).joined(separator: ":")
  }

  fileprivate func withRef() -> SourceStamp {
    var stamp = self
    stamp.ref = citation
    return stamp
  }

  /// A sentence about the standing of the data, or nil for current official data.
  fileprivate var notice: String? {
    let name = ([source, dataset].compactMap { $0 } + [cycle]).joined(separator: " ")
    switch status {
    case "expired":
      return "\(name) is past its published effective period"
        + (effectiveUntil.map { " (ended \($0))" } ?? "")
        + " and is the best data available, so it may be out of date."
    case "stale":
      return "\(name) is community data that has not been refreshed since "
        + "\(staleSince ?? "its freshness interval ended"); it may be out of date."
    case "next": return "\(name) is not yet in effect."
    default:
      return authority == "community"
        ? "\(name) is community-maintained, not an official aviation authority publication." : nil
    }
  }
}
