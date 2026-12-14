import Foundation
import MCP

/// The `get_daylight` tool: sunrise, sunset, twilight and regulatory night at an airport or
/// position, by local calendar day.
struct DaylightTool: Sendable {
  private static let metersPerFoot = 0.3048
  private static let datePattern = /(\d{4})-(\d{2})-(\d{2})/

  let store: AviationStore

  func call(_ arguments: ToolArguments) async throws -> ToolResult {
    var result = ToolResult(results: [])
    let (point, elevationFt) = try await place(arguments, into: &result)
    let zone =
      TimeZoneLookup.zone(at: point)
      ?? {
        result.warnings.append(
          "No civil time zone covers the position; times are given in its nautical time zone.")
        return TimeZoneLookup.nauticalZone(longitude: point.longitude)
      }()
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let heightAGL = try arguments.number("height_agl_ft", default: 0, range: 0...60_000) ?? 0
    let daylight = Daylight(
      at: point, groundElevationMeters: (elevationFt ?? 0) * Self.metersPerFoot,
      metersAboveGround: heightAGL * Self.metersPerFoot)
    let format = DaylightFormat(zone: zone)
    let days = try Self.localDays(
      starting: try arguments.string("date"), count: try Self.dayCount(arguments),
      calendar: calendar)
    result.results = try days.map { format.value(try daylight.day(from: $0.start, to: $0.end)) }
    return result
  }

  /// The position the arguments name, with the ground elevation when an airport publishes it.
  private func place(
    _ arguments: ToolArguments, into result: inout ToolResult
  ) async throws -> (GeoPoint, Double?) {
    if let identifier = try arguments.string("airport") {
      let airport = try await AirportReference.resolve(
        identifier, recordID: try arguments.string("record_id"), store: store)
      result.sources = airport.sources
      result.warnings = airport.warnings
      return (try airport.position(), airport.record["elevation_msl_ft"].flatMap(\.number))
    }
    guard let point = try arguments.coordinate() else {
      throw MCPError.invalidParams("Supply airport, or latitude and longitude.")
    }
    return (GeoPoint(latitude: point.latitude, longitude: point.longitude), nil)
  }

  /// `count` consecutive local days in `calendar`'s time zone, each from local midnight to the
  /// next, beginning on the calendar date `date` names, or today there.
  static func localDays(
    starting date: String?, count: Int, calendar: Calendar
  ) throws -> [DateInterval] {
    var start =
      try date.map { try firstDay($0, calendar: calendar) }
      ?? calendar.startOfDay(for: .now)
    return try (0..<count).map { _ in
      guard let end = calendar.date(byAdding: .day, value: 1, to: start) else {
        throw MCPError.invalidParams("date is outside the supported calendar range")
      }
      defer { start = end }
      return DateInterval(start: start, end: end)
    }
  }

  private static func firstDay(_ text: String, calendar: Calendar) throws -> Date {
    let components = try datePattern.wholeMatch(in: text).map {
      DateComponents(year: Int($0.1), month: Int($0.2), day: Int($0.3))
    }
    guard let components, let date = calendar.date(from: components),
      calendar.component(.month, from: date) == components.month,
      calendar.component(.day, from: date) == components.day
    else { throw MCPError.invalidParams("date must be a calendar date, such as 2026-12-13") }
    return date
  }

  private static func dayCount(_ arguments: ToolArguments) throws -> Int {
    let days = try arguments.number("days", default: 1, range: 1...7) ?? 1
    guard days.rounded() == days else { throw MCPError.invalidParams("days must be an integer") }
    return Int(days)
  }
}

/// Writes a ``DaylightDay`` as a tool result, each time in UTC and local time to the minute.
private struct DaylightFormat {
  let zone: TimeZone

  func value(_ day: DaylightDay) -> Value {
    var value: [String: Value] = [
      "date": .string(
        day.start.formatted(Date.ISO8601FormatStyle(timeZone: zone).year().month().day())),
      "time_zone": .string(zone.identifier),
      "sunrise": time(day.sun.morning), "sunset": time(day.sun.evening),
      "solar_noon": time(day.solarNoon),
      "regulatory_night": .object(
        Dictionary(uniqueKeysWithValues: day.nights.map { ($0.rawValue, night($1)) }))
    ]
    if day.sun.state != .crosses { value["sun"] = .string(day.sun.state.rawValue) }
    value["daylight_hours"] = day.daylightDuration.map { .double(($0 / 360).rounded() / 10) }
    for (twilight, crossings) in day.twilight {
      var period: [String: Value] = [
        "dawn": time(crossings.morning), "dusk": time(crossings.evening),
        "sun_altitude_deg": .double(twilight.altitudeDeg)
      ]
      if crossings.state != .crosses { period["state"] = .string(crossings.state.rawValue) }
      value["\(twilight.rawValue)_twilight"] = .object(period)
    }
    return .object(value)
  }

  private func night(_ window: NightWindow) -> Value {
    switch window {
    case .window(let begins, let ends):
      .object(["begins": time(begins), "ends": time(ends)])
    case .allDay: .object(["state": "all_day"])
    case .none: .object(["state": "none"])
    }
  }

  private func time(_ date: Date?) -> Value {
    guard let date else { return .null }
    let minute = Date(timeIntervalSince1970: (date.timeIntervalSince1970 / 60).rounded() * 60)
    return .object([
      "utc": .string(minute.formatted(.iso8601)),
      "local": .string(
        minute.formatted(Date.ISO8601FormatStyle(timeZoneSeparator: .colon, timeZone: zone)))
    ])
  }
}
