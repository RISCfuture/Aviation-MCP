import MCP

/// The one airport an `airport` argument names, from the best-ranked source that publishes it,
/// for tools that need only where it is and what it publishes about itself.
struct AirportReference: Sendable {
  let record: [String: Value]
  let sources: [SourceStamp]
  let warnings: [String]

  /// Looks up the airport `identifier` names in every ranked airport source, narrowed to one
  /// record when `recordID` is given.
  ///
  /// - Throws: ``ToolInputError`` when no airport or several airports match, naming the
  ///   candidates so the caller can choose one by record id.
  static func resolve(
    _ identifier: String, recordID: String? = nil, store: AviationStore
  ) async throws -> Self {
    var query: [String: Value] = ["identifier": .string(identifier), "limit": 10]
    query["record_id"] = recordID.map(Value.string)
    let found = try await PeriodicQueries(store: store).search(
      kinds: ["airport"], sources: [], arguments: ToolArguments(query))
    let records = found.results.compactMap(\.objectValue)
    guard let record = records.first else {
      throw ToolInputError(reason: "No airport \(identifier) is in the published data.")
    }
    guard records.count == 1 else {
      throw ToolInputError(
        reason: "\(identifier) matches several airports: "
          + records.compactMap { $0["id"]?.stringValue }.joined(separator: ", ")
          + ". Call again with one of these ids as record_id.")
    }
    return Self(record: record, sources: found.sources, warnings: found.warnings)
  }

  /// The airport reference point.
  ///
  /// - Throws: ``ToolInputError`` when the record publishes no position.
  func position() throws -> GeoPoint {
    guard let point = record["geometry"].flatMap(GeoPoint.init(geoJSON:)) else {
      throw ToolInputError(reason: "\(identifier) publishes no position; supply coordinates.")
    }
    return point
  }

  var identifier: String { record["identifier"]?.stringValue ?? "" }

  /// The magnetic variation the airport's source publishes, east positive.
  var publishedVariationDeg: Double? {
    (record["magnetic_variation_deg"] ?? record["magnetic_declination_deg"]).flatMap(\.number)
  }

  /// The airport as results echo it.
  var summary: [String: Value] {
    ["id": record["id"], "identifier": record["identifier"], "name": record["name"]]
      .compactMapValues(\.self)
  }
}
