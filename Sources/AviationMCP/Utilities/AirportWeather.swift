import Foundation

/// The weather reported or forecast at an airport, for the tools that compute from it.
struct AirportWeather: Sendable {
  let weather: WeatherService

  /// The airport's `fields` at `time`, adding their sources and warnings to `result`.
  ///
  /// - Parameter substitutes: The arguments that would let the caller proceed without a report,
  ///   named when none is available.
  /// - Throws: ``WeatherFailure`` when no report or forecast covers the airport at `time`.
  func report(
    _ fields: [String], at airport: AirportReference, time: Date, substitutes: String,
    into result: inout ToolResult
  ) async throws -> ReportedWeather {
    let point = try airport.position()
    let found = try await weather.weather(
      WeatherQuery(
        station: airport.identifier, latitude: point.latitude, longitude: point.longitude,
        instant: time, fields: fields, sources: nil
      ).fieldsOnly())
    let reported = ReportedWeather(found)
    guard found.error == nil, !reported.fields.isEmpty else {
      throw WeatherFailure(
        provider: "weather",
        reason: "No report or forecast covers \(airport.identifier) at "
          + "\(time.ISO8601Format()). Supply \(substitutes) instead.")
    }
    result.sources += reported.sources
    result.liveSources += reported.liveSources(for: fields)
    result.warnings += reported.warnings
    result.rateLimits = reported.rateLimits
    return reported
  }
}
