import Foundation
import MCP

/// How a result shows which sources each record came from.
protocol ResultPresenter: Sendable {
  /// The name `RESULT_PRESENTER` selects the presenter by.
  var name: String { get }
  /// The JSON Schema of a result's `sources` member.
  var sourcesSchema: Value { get }
  /// The record members the presenter adds, which every reshaping of a record keeps.
  var provenanceFields: [String] { get }

  /// The record of `entity`, marked with its provenance among `sources`.
  func present(_ entity: CompositeEntity, sources: ResultSources) -> Value
  /// The finished result, after the presenter reshapes its envelope (sources, notices, text).
  func finish(_ result: ToolResult) -> ToolResult
}

extension ResultPresenter {
  func finish(_ result: ToolResult) -> ToolResult { result }
}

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

/// The presenters `RESULT_PRESENTER` chooses between.
enum ResultPresenters {
  static let standard: any ResultPresenter = IndexedSourcesPresenter(
    name: "indexed", relativeAges: false)
  private static let all: [any ResultPresenter] = [
    standard, IndexedSourcesPresenter(name: "indexed-age", relativeAges: true),
    InlineProvenancePresenter(), KeyedSourcesPresenter(),
    KeyedSourcesPresenter(name: "keyed-age", relativeAges: true), KeyedMarkdownPresenter()
  ]

  /// The presenter named `name`, or nil when none is.
  static func named(_ name: String) -> (any ResultPresenter)? {
    all.first { $0.name == name }
  }
}

/// Lists each source version once in `sources` and marks every record with the position of the
/// version it came from, plus the positions of the versions its merged fields came from.
struct IndexedSourcesPresenter: ResultPresenter {
  private static let sourceIndex = "source_index"
  private static let fieldSourceIndexes = "field_source_indexes"

  private static let stampSchema: Value = .object([
    "type": "object",
    "required": [
      "source", "cycle", "effectiveFrom", "authority", "status", "license", "attribution"
    ],
    "properties": .object([
      "source": .object(["type": "string"]),
      "dataset": .object([
        "type": "string", "description": "The country or region of a partitioned source."
      ]),
      "cycle": .object(["type": "string"]),
      "effectiveFrom": .object(["type": "string", "format": "date-time"]),
      "effectiveUntil": .object(["type": "string", "format": "date-time"]),
      "authority": .object(["type": "string", "enum": ["official", "community"]]),
      "status": .object([
        "type": "string", "enum": ["current", "stale", "expired", "next"],
        "description": .string(
          "stale: community data older than its source's refresh interval; expired: past its "
            + "published effective period, served only because nothing better covers the record.")
      ]),
      "staleSince": .object(["type": "string", "format": "date-time"]),
      "timing": .object([
        "type": "string", "description": "How long ago the version took effect, and when it lapses."
      ]),
      "license": .object(["type": "string"]),
      "attribution": .object(["type": "string"])
    ])
  ])

  let name: String
  let relativeAges: Bool

  var sourcesSchema: Value {
    .object([
      "type": "array", "items": Self.stampSchema,
      "description": .string(
        "Source versions the results came from; each record's source_index, and the values of "
          + "its field_source_indexes, are positions in this list.")
    ])
  }

  var provenanceFields: [String] { [Self.sourceIndex, Self.fieldSourceIndexes] }

  func finish(_ result: ToolResult) -> ToolResult {
    guard relativeAges else { return result }
    var aged = result
    aged.sources = result.sources.map { $0.withTiming() }
    return aged
  }

  func present(_ entity: CompositeEntity, sources: ResultSources) -> Value {
    var record = entity.record
    record[Self.sourceIndex] = sources.position(of: entity.versionID).map(Value.int)
    let fields = entity.fieldSources.compactMapValues { sources.position(of: $0).map(Value.int) }
    if !fields.isEmpty { record[Self.fieldSourceIndexes] = .object(fields) }
    return .object(record)
  }
}
