import MCP

/// The parameters of the tools that compute from published data rather than search it.
enum UtilitySchemas {
  static let variation = Common.position.merging([
    "airport": ToolSchemas.text(
      "Airport by ICAO, FAA or IATA identifier, evaluated at its reference point."),
    "record_id": Common.recordID,
    "coordinates": ToolSchemas.positions(
      1...200, "Points to evaluate, as [longitude, latitude] pairs, such as route fixes."),
    "time": ToolSchemas.date("Instant to evaluate at; defaults to now."),
    "true_bearing_deg": ToolSchemas.number(0...360, "True bearing to convert to magnetic."),
    "magnetic_bearing_deg": ToolSchemas.number(0...360, "Magnetic bearing to convert to true.")
  ]) { $1 }
}
