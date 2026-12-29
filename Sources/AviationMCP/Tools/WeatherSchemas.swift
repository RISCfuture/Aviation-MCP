import MCP

enum WeatherSchemas {
  private static let optionalFields = WeatherQuery.optionalFields.joined(separator: " and ")

  static let query = Common.position.merging([
    "station": ToolSchemas.text(
      "Weather station as an ICAO identifier or FAA location identifier, such as KSFO or SFO. "
        + "Alternatively supply latitude and longitude; the nearest METAR/TAF station within "
        + "10 NM reports."),
    "time": ToolSchemas.date(
      "Time to report, ISO 8601 with a time zone, such as 2026-10-31T18:00:00Z. Defaults to now."),
    "sources": ToolSchemas.described(
      [
        "type": "array", "minItems": 1, "maxItems": 2,
        "items": .object(["type": "string", "enum": ["awc", "open_meteo"]])
      ],
      "Providers in priority order: awc (METAR and TAF) and open_meteo (modeled forecast). "
        + "Defaults to both."),
    "fields": ToolSchemas.described(
      [
        "type": "array", "minItems": 1,
        "items": .object([
          "type": "string", "enum": .array(WeatherQuery.supportedFields.map(Value.string))
        ])
      ], "Weather fields to return. Defaults to all but \(optionalFields), which must be named.")
  ]) { $1 }
  static let parsing: [String: Value] = [
    "type": ToolSchemas.choice(["metar", "taf", "winds_aloft"], "Report type."),
    "report": ToolSchemas.text("Raw report text."),
    "reference_date": ToolSchemas.date(
      "A time near the report's issue, ISO 8601 with a time zone, used to resolve its "
        + "day-of-month groups. Defaults to now.")
  ]
  static let hazards = Common.position.merging([
    "airport": ToolSchemas.text(
      "Airport to search around, as an FAA location identifier or ICAO code, such as LMO or "
        + "KLMO. Supply exactly one of airport, latitude and longitude, or route."),
    "route": ToolSchemas.positions(
      2...200,
      "Route as [longitude, latitude] pairs, such as resolve_route's path; searches within "
        + "radius_nm of its great-circle legs, which may total 10,000 nautical miles."),
    "radius_nm": ToolSchemas.described(
      [
        "type": "number", "minimum": 0, "maximum": .double(HazardQuery.maximumRadiusNM),
        "default": .double(HazardQuery.defaultRadiusNM)
      ],
      "Search radius in nautical miles around the position or route. Defaults to 25."),
    "time": ToolSchemas.date(
      "Time the advisories must cover and the PIREPs must precede, ISO 8601 with a time zone, "
        + "at most \(HazardQuery.archiveDays) days ago. Defaults to now."),
    "products": ToolSchemas.described(
      [
        "type": "array", "minItems": 1, "maxItems": 3,
        "items": .object([
          "type": "string", "enum": .array(HazardQuery.supportedProducts.map(Value.string))
        ])
      ], "Products to search: gairmet, sigmet and pirep. Defaults to all three."),
    "altitude_ft": ToolSchemas.number(
      -1500...60000,
      "MSL altitude to filter by: icing, turbulence and SIGMET areas must span it, and a PIREP "
        + "or an icing or turbulence layer it reports must lie within 3,000 ft of it. Other "
        + "G-AIRMETs are always listed."
    ),
    "pirep_hours": ToolSchemas.described(
      [
        "type": "integer", "minimum": 1, "maximum": .double(HazardQuery.maximumPIREPHours),
        "default": .double(HazardQuery.defaultPIREPHours)
      ], "Hours of PIREPs before the requested time, 1–12. Defaults to 3."),
    "pirep_limit": ToolSchemas.described(
      ["type": "integer", "minimum": 1, "maximum": 200, "default": 50],
      "Maximum PIREPs returned, nearest first, 1–200. Defaults to 50."),
    "include_geometry": Common.geometry
  ]) { $1 }
}
