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
  static let daylight = Common.position.merging([
    "airport": ToolSchemas.text(
      "Airport by ICAO, FAA or IATA identifier, evaluated at its reference point and elevation."),
    "record_id": Common.recordID,
    "date": ToolSchemas.described(
      ["type": "string", "format": "date"],
      "First local calendar day, such as 2026-12-13; defaults to today at the place."),
    "days": ToolSchemas.described(
      ["type": "integer", "minimum": 1, "maximum": 7, "default": 1],
      "Consecutive local days to give, 1–7. Defaults to 1."),
    "height_agl_ft": ToolSchemas.number(
      0...60_000,
      "Observer height above the ground, for sunrise and sunset seen from aloft; twilight and "
        + "the regulatory periods are unaffected. Defaults to 0.")
  ]) { $1 }
  static let runwayWind: [String: Value] = [
    "airport": ToolSchemas.text("Airport by ICAO, FAA or IATA identifier."),
    "record_id": Common.recordID,
    "runway": ToolSchemas.text("One runway end, such as 28R; defaults to every end."),
    "time": ToolSchemas.date(
      "Instant whose reported or forecast wind to use; defaults to now. Ignored with a "
        + "supplied wind."),
    "wind_speed_kt": ToolSchemas.number(
      0...150, "Supplied steady wind speed, knots, in place of the reported wind; 0 for calm."),
    "wind_direction_true_deg": ToolSchemas.number(
      0...360, "Supplied wind direction, from, degrees true (as METARs and TAFs give it)."),
    "wind_direction_magnetic_deg": ToolSchemas.number(
      0...360, "Supplied wind direction, from, degrees magnetic (as ATIS and towers give it)."),
    "wind_gust_kt": ToolSchemas.number(0...200, "Supplied gust speed, knots.")
  ]
}
