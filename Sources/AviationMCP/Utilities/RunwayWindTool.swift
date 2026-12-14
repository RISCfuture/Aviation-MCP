import Foundation
import MCP

/// The `runway_wind` tool: headwind and crosswind on every runway end of an airport, from the
/// reported wind or one the caller supplies, best end first.
struct RunwayWindTool: Sendable {
  private static let windFields = ["wind_direction_true_deg", "wind_speed_kt", "wind_gust_kt"]

  let store: AviationStore
  let weather: WeatherService

  func call(_ arguments: ToolArguments) async throws -> ToolResult {
    let identifier = try arguments.string("airport", required: true) ?? ""
    let airport = try await AirportReference.resolve(
      identifier, recordID: try arguments.string("record_id"), store: store)
    let time = try arguments.instant("time", default: .now) ?? .now
    let variation = try MagneticVariation(at: try airport.position(), on: time)
    var result = ToolResult(results: [], sources: airport.sources, warnings: airport.warnings)
    let (wind, echo) = try await wind(arguments, at: airport, time: time, into: &result)
    let headings = try Self.headings(
      RunwayEndHeading.ends(of: airport.record, variation: variation),
      runway: try arguments.string("runway"), airport: airport)
    var value: [String: Value] = [
      "airport": .object(airport.summary),
      "wind": .object(echo.merging(Self.value(wind, variation: variation)) { $1 }),
      "runway_ends": .array(RunwayWindEnd.ranked(headings, wind: wind).map(Self.value))
    ]
    value["time"] = .string(time.ISO8601Format())
    if wind.fromTrueDeg == nil, wind.speedKt > 0 {
      result.warnings.append(
        "The wind has no prevailing direction, so its full speed is taken as a tailwind on "
          + "every runway end, the worst case.")
    }
    result.results = [.object(value)]
    return result
  }

  /// The supplied wind, or else the one reported for the airport at `time`, with how results
  /// echo it.
  private func wind(
    _ arguments: ToolArguments, at airport: AirportReference, time: Date,
    into result: inout ToolResult
  ) async throws -> (SurfaceWind, [String: Value]) {
    if let speed = try arguments.number("wind_speed_kt", range: 0...150) {
      let wind = SurfaceWind(
        fromTrueDeg: try Self.suppliedDirection(arguments, airport: airport, time: time),
        speedKt: speed, gustKt: try arguments.number("wind_gust_kt", range: 0...200))
      return (wind, ["source": "supplied"])
    }
    let point = try airport.position()
    let found = try await weather.weather(
      WeatherQuery(
        station: airport.identifier, latitude: point.latitude, longitude: point.longitude,
        instant: time, fields: Self.windFields, sources: nil))
    let reported = ReportedWeather(found)
    guard found.error == nil, let speed = reported.fields["wind_speed_kt"]?.value.number else {
      throw WeatherFailure(
        provider: "weather",
        reason: "No wind is reported or forecast for \(airport.identifier) at "
          + "\(time.ISO8601Format()). Supply wind_speed_kt and a wind direction instead.")
    }
    result.sources += reported.sources
    result.liveSources = reported.liveSources(for: Self.windFields)
    result.warnings += reported.warnings
    result.rateLimits = reported.rateLimits
    let wind = SurfaceWind(
      fromTrueDeg: reported.fields["wind_direction_true_deg"]?.value.number, speedKt: speed,
      gustKt: reported.fields["wind_gust_kt"]?.value.number)
    var echo: [String: Value] = [
      "source": .string(reported.fields["wind_speed_kt"]?.origin.rawValue ?? "reported")
    ]
    echo["reporting_station"] = reported.reportingStation
    return (wind, echo)
  }

  /// The supplied direction in degrees true, converting a magnetic one (as ATIS and tower give
  /// it) with the variation at the airport.
  private static func suppliedDirection(
    _ arguments: ToolArguments, airport: AirportReference, time: Date
  ) throws -> Double? {
    let trueDirection = try arguments.number("wind_direction_true_deg", range: 0...360)
    let magnetic = try arguments.number("wind_direction_magnetic_deg", range: 0...360)
    switch (trueDirection, magnetic) {
    case (let direction?, nil): return direction
    case (nil, let direction?):
      return try MagneticVariation(at: try airport.position(), on: time)
        .trueBearing(fromMagnetic: direction)
    case (nil, nil): return nil
    default:
      throw MCPError.invalidParams(
        "Supply wind_direction_true_deg or wind_direction_magnetic_deg, not both.")
    }
  }

  private static func headings(
    _ headings: [RunwayEndHeading], runway: String?, airport: AirportReference
  ) throws -> [RunwayEndHeading] {
    let selected = headings.filter { end in
      runway.map { RunwayName.matches(end.runway, requested: $0) } ?? true
    }
    guard !selected.isEmpty else {
      throw ToolInputError(
        reason: runway.map { "\(airport.identifier) has no runway end \($0)." }
          ?? "\(airport.identifier) publishes no runway with a heading or number.")
    }
    return selected
  }

  /// The wind as results echo it, from true and magnetic north.
  private static func value(_ wind: SurfaceWind, variation: MagneticVariation)
    -> [String: Value]
  {
    var value: [String: Value] = ["speed_kt": .double(rounded(wind.speedKt))]
    value["gust_kt"] = wind.gustKt.map { .double(rounded($0)) }
    if let from = wind.fromTrueDeg {
      value["from_true_deg"] = .double(rounded(from))
      value["from_magnetic_deg"] = .double(rounded(variation.magnetic(fromTrue: from)))
      value["variation_deg"] = .double(rounded(variation.declinationDeg))
    } else {
      value["variable"] = .bool(wind.speedKt > 0)
    }
    return value
  }

  private static func value(_ end: RunwayWindEnd) -> Value {
    var value: [String: Value] = [
      "runway": .string(end.heading.runway),
      "heading_true_deg": .double(rounded(end.heading.trueDeg)),
      "heading_magnetic_deg": .double(rounded(end.heading.magneticDeg)),
      "heading_basis": .string(end.heading.basis.rawValue),
      "tailwind": .bool(end.steady.headwindKt < -0.05)
    ]
    value.merge(components(end.steady, prefix: "")) { $1 }
    if let gust = end.gust { value.merge(components(gust, prefix: "gust_")) { $1 } }
    return .object(value)
  }

  /// Headwind (negative for a tailwind) and crosswind with the side it blows from.
  private static func components(_ wind: WindComponents, prefix: String) -> [String: Value] {
    var value: [String: Value] = [
      "\(prefix)headwind_kt": .double(rounded(wind.headwindKt)),
      "\(prefix)crosswind_kt": .double(rounded(abs(wind.crosswindKt)))
    ]
    if rounded(abs(wind.crosswindKt)) > 0 {
      value["\(prefix)crosswind_from"] = .string(wind.crosswindKt > 0 ? "right" : "left")
    }
    return value
  }

  private static func rounded(_ value: Double) -> Double { (value * 10).rounded() / 10 }
}
