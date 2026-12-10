import Foundation
import MCP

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

  func withTiming(now: Date = .now) -> SourceStamp {
    var stamp = self
    stamp.timing = timingDescription(now: now)
    return stamp
  }

  private func timingDescription(now: Date) -> String {
    let relative = { (text: String) in Date(iso8601: text).map { Self.wholeDays(from: now, to: $0) }
    }
    var parts = [relative(effectiveFrom).map { "effective \($0)" }]
    parts.append(effectiveUntil.flatMap(relative).map { "lapses \($0)" })
    return parts.compactMap { $0 }.joined(separator: "; ")
  }

  /// A phrase such as "3 days ago" or "in 1 day", which avoids `RelativeDateTimeFormatter`, absent
  /// from Foundation on Linux.
  private static func wholeDays(from now: Date, to date: Date) -> String {
    let days = Int((date.timeIntervalSince(now) / secondsPerDay).rounded())
    let count = abs(days)
    let unit = count == 1 ? "day" : "days"
    switch days {
    case 0: return "today"
    case ..<0: return "\(count) \(unit) ago"
    default: return "in \(count) \(unit)"
    }
  }

  private static let secondsPerDay: TimeInterval = 86_400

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

extension Date {
  fileprivate init?(iso8601 text: String) {
    guard let date = try? Date(text, strategy: .iso8601) else { return nil }
    self = date
  }
}

/// Marks every record with an inline `provenance` object that carries its source's whole stamp
/// and the stamps of the sources its merged fields came from, and leaves `sources` empty.
struct InlineProvenancePresenter: ResultPresenter {
  private static let provenance = "provenance"

  let name = "inline"
  var provenanceFields: [String] { [Self.provenance] }

  var sourcesSchema: Value {
    .object([
      "type": "array", "items": .object(["type": "object"]),
      "description": "Empty when every record carries its own provenance."
    ])
  }

  func finish(_ result: ToolResult) -> ToolResult {
    let inline = result.results.allSatisfy { $0.objectValue?[Self.provenance] != nil }
    guard inline, !result.results.isEmpty else { return result }
    var finished = result
    finished.sources = []
    return finished
  }

  func present(_ entity: CompositeEntity, sources: ResultSources) -> Value {
    var record = entity.record
    var provenance: [String: Value] = [:]
    if let stamp = stamp(of: entity.versionID, in: sources) { provenance = stamp }
    let fields = entity.fieldSources.compactMapValues { stamp(of: $0, in: sources) }
    if !fields.isEmpty { provenance["fields"] = .object(fields.mapValues(Value.object)) }
    record[Self.provenance] = .object(provenance)
    return .object(record)
  }

  private func stamp(of versionID: UUID, in sources: ResultSources) -> [String: Value]? {
    sources.position(of: versionID).flatMap {
      try? Value.encoded(sources.stamps[$0]).objectValue
    }
  }
}

/// Lists each source once under a short `ref`, marks records with the `ref` they came from, and
/// adds plain-language `notices` about data that is expired, stale, or community-maintained. With
/// `relativeAges`, each source also says how long ago it took effect and when it lapses.
struct KeyedSourcesPresenter: ResultPresenter {
  fileprivate static let source = "source"
  fileprivate static let fieldSources = "fieldSources"

  var name = "keyed"
  var relativeAges = false
  var provenanceFields: [String] { [Self.source, Self.fieldSources] }

  var sourcesSchema: Value {
    .object([
      "type": "array", "items": .object(["type": "object", "required": ["ref"]]),
      "description": .string(
        "Source versions the results came from, each with a ref that records cite in `source` "
          + "and `fieldSources`, plus its authority and status.")
    ])
  }

  func finish(_ result: ToolResult) -> ToolResult {
    var finished = result
    finished.sources = result.sources.map {
      relativeAges ? $0.withRef().withTiming() : $0.withRef()
    }
    let notices = finished.sources.compactMap(\.notice)
    finished.notices = notices.isEmpty ? nil : notices
    return finished
  }

  func present(_ entity: CompositeEntity, sources: ResultSources) -> Value {
    var record = entity.record
    record[Self.source] = reference(entity.versionID, in: sources).map(Value.string)
    let fields = entity.fieldSources.compactMapValues { reference($0, in: sources) }
    if !fields.isEmpty { record[Self.fieldSources] = .object(fields.mapValues(Value.string)) }
    return .object(record)
  }

  private func reference(_ versionID: UUID, in sources: ResultSources) -> String? {
    sources.position(of: versionID).map { sources.stamps[$0].citation }
  }
}

/// The keyed presentation, with the text content rendered as compact markdown instead of JSON.
struct KeyedMarkdownPresenter: ResultPresenter {
  private static let keyed = KeyedSourcesPresenter()

  var name: String { "keyed-markdown" }
  var sourcesSchema: Value { Self.keyed.sourcesSchema }
  var provenanceFields: [String] { Self.keyed.provenanceFields }

  func present(_ entity: CompositeEntity, sources: ResultSources) -> Value {
    Self.keyed.present(entity, sources: sources)
  }

  func finish(_ result: ToolResult) -> ToolResult {
    var finished = Self.keyed.finish(result)
    finished.markdown = Self.render(finished)
    return finished
  }

  private static func render(_ result: ToolResult) -> String {
    var lines = ["Completeness: \(result.completeness)"]
    if let error = result.error { lines.append("Error: \(ToolErrorSummary.text(error))") }
    lines += section("Notices", result.notices ?? []) + section("Warnings", result.warnings)
    lines += section("Sources", result.sources.map(describe))
    lines += section("Results (\(result.results.count))", result.results.map(describe))
    if let cursor = result.nextCursor { lines.append("Next cursor: \(cursor)") }
    return lines.joined(separator: "\n")
  }

  private static func section(_ title: String, _ items: [String]) -> [String] {
    items.isEmpty ? [] : ["", "\(title):"] + items.map { "- \($0)" }
  }

  private static func describe(_ stamp: SourceStamp) -> String {
    let period = [stamp.effectiveFrom, stamp.effectiveUntil].compactMap { $0 }.joined(
      separator: " to ")
    return "[\(stamp.ref ?? stamp.citation)] \(stamp.authority) \(stamp.status), \(period)"
  }

  private static func describe(_ record: Value) -> String {
    guard let fields = record.objectValue else { return json(record) }
    return fields.sorted { $0.key < $1.key }.map { "\($0.key): \(render($0.value))" }
      .joined(separator: "; ")
  }

  private static func render(_ value: Value) -> String {
    value.stringValue ?? json(value)
  }

  private static func json(_ value: Value) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return (try? encoder.encode(value)).flatMap { String(bytes: $0, encoding: .utf8) } ?? ""
  }
}
