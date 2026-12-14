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
  static let atmosphere: [String: Value] = [
    "airport": ToolSchemas.text(
      "Airport whose elevation and reported temperature, dewpoint and altimeter setting to use. "
        + "Supplied values replace reported ones."),
    "record_id": Common.recordID,
    "time": ToolSchemas.date("Instant whose reported or forecast weather to use; defaults to now."),
    "pressure_altitude_ft": ToolSchemas.number(
      -2_000...65_617, "Pressure altitude, feet, such as a flight level times 100. Without airport."
    ),
    "altitude_ft": ToolSchemas.number(
      -2_000...65_617,
      "Field elevation or indicated altitude, feet MSL, with an altimeter setting. Without "
        + "airport."),
    "altimeter_inhg": ToolSchemas.number(25...33, "Altimeter setting, inches of mercury."),
    "altimeter_hpa": ToolSchemas.number(850...1_100, "Altimeter setting (QNH), hectopascals."),
    "temperature_c": ToolSchemas.number(-90...60, "Outside air temperature, °C."),
    "dewpoint_c": ToolSchemas.number(-90...60, "Dewpoint, °C, to correct density for humidity."),
    "cas_kt": ToolSchemas.number(0...660, "Calibrated airspeed to convert, knots."),
    "tas_kt": ToolSchemas.number(0...1_200, "True airspeed to convert, knots."),
    "mach": ToolSchemas.number(0...0.99, "Mach number to convert.")
  ]
  static let coldTemperature: [String: Value] = [
    "airport": ToolSchemas.text(
      "Airport whose elevation and reported temperature to use, and whose procedure to correct."),
    "record_id": Common.recordID,
    "time": ToolSchemas.date(
      "Instant whose reported or forecast temperature to use; defaults to now."),
    "elevation_ft": ToolSchemas.number(
      -1_500...45_000, "Field elevation, feet MSL; replaces the airport's."),
    "temperature_c": ToolSchemas.number(
      -90...60, "Field temperature, °C; replaces the reported one."),
    "altitudes_ft": ToolSchemas.described(
      [
        "type": "array", "minItems": 1, "maxItems": 50,
        "items": ["type": "number", "minimum": -1_500, "maximum": 45_000]
      ], "Published altitudes to correct, feet MSL."),
    "procedure": ToolSchemas.text(
      "Procedure identifier at airport, as find_procedures gives it, such as R30-Y; every "
        + "altitude restriction in its legs is corrected."),
    "transition": ToolSchemas.text("Transition of procedure to include, such as OSI.")
  ]
  static let holdingEntry: [String: Value] = [
    "heading_to_fix_deg": ToolSchemas.number(0...360, "Magnetic heading flown to the holding fix."),
    "hold_fix": ToolSchemas.text("Fix or navaid identifier of a published hold, such as SAPID."),
    "record_id": Common.recordID,
    "inbound_course_deg": ToolSchemas.number(
      0...360, "Magnetic inbound course of a hold not published, such as one ATC assigns."),
    "turn_direction": ToolSchemas.described(
      ["type": "string", "enum": ["left", "right"]], "Turn direction of a hold not published."),
    "altitude_ft": ToolSchemas.number(
      -1_500...60_000, "Holding altitude, feet MSL, for the leg time and maximum speed."),
    "rules": ToolSchemas.described(
      ["type": "string", "enum": ["faa", "icao"], "default": "faa"],
      "Whose holding speeds and timing apply.")
  ]
}
