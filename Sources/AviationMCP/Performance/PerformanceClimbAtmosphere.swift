import AircraftPerformance
import Foundation
import MCP
import MeasurementKit

/// The atmosphere a climb passes through: the forecast winds aloft where they are available, and
/// otherwise a calm column built on the surface temperature.
struct ClimbAtmosphere {
  private static let feetPerMeter = 3.280_84
  /// Where the standard atmosphere stops cooling, so that a column drawn between levels bends there.
  private static let tropopauseFt = 36_089.0

  /// The weather at one altitude.
  struct Level: Sendable {
    let altitudeFt: Double
    let temperatureC: Double
    var windDirectionDeg: Double?
    var windSpeedKt: Double?
  }

  /// The column's levels in ascending order.
  let levels: [Level]
  let column: Sourced<String>
  let altimeterInHg: Sourced<Double>?
  /// The surface temperature the column is built on, where it is not the forecast's own.
  let surfaceTemperatureC: Sourced<Double>?
  var warnings: [String] = []

  /// The highest altitude the column has weather for, or `nil` for a calm column, which has no top.
  var highestLevelFt: Double? { isCalm ? nil : levels.last?.altitudeFt }

  /// Whether the column carries no wind.
  var isCalm: Bool { column.value == "calm" }

  init(
    reported: ReportedWeather, overrides: WeatherOverrides, time: Date, fieldElevationFt: Double
  ) {
    func sourced(_ override: Double?, _ name: String) -> Sourced<Double>? {
      if let override { return Sourced(override, .override) }
      guard let field = reported.fields[name], let value = field.value.number else { return nil }
      return Sourced(value, field.origin, time: field.time)
    }
    let temperatureC = sourced(overrides.temperatureC, "temperature_c")
    altimeterInHg = sourced(overrides.altimeterInHg, "altimeter_inhg")
    if altimeterInHg == nil {
      warnings.append(
        "No altimeter setting is available; altitudes are taken as pressure altitudes.")
    }
    let forecast = (reported.fields["pressure_levels"]?.value.arrayValue ?? []).compactMap {
      Self.level($0)
    }.sorted { $0.altitudeFt < $1.altitudeFt }
    let levelsTime = reported.fields["pressure_levels"]?.time
    surfaceTemperatureC = temperatureC
    if let entered = overrides.temperatureC, !forecast.isEmpty {
      levels = Self.shifted(forecast, surfaceTemperatureC: entered, fieldFt: fieldElevationFt)
      column = Sourced(
        "forecast", .openMeteo, time: levelsTime,
        note: "forecast winds, with temperature_c's deviation from the standard atmosphere "
          + "held aloft")
    } else if !forecast.isEmpty {
      levels = Self.fromField(
        forecast, surfaceTemperatureC: temperatureC?.value, fieldFt: fieldElevationFt)
      column = Sourced("forecast", .openMeteo, time: levelsTime)
    } else {
      levels = Self.calm(surfaceTemperatureC: temperatureC?.value, fieldFt: fieldElevationFt)
      let note =
        temperatureC == nil
        ? "calm, standard atmosphere above the field"
        : "calm, with the surface temperature's deviation from the standard atmosphere held aloft"
      column = Sourced("calm", temperatureC?.origin ?? .isa, note: note)
      warnings.append("No winds-aloft forecast covers the climb; the column is \(note).")
    }
  }

  /// The weather from one altitude to another, both included.
  func climbLevels(fromFt bottom: Double, toFt top: Double) -> [ClimbLevel] {
    let between = levels.filter { $0.altitudeFt > bottom && $0.altitudeFt < top }
    return ([level(at: bottom)] + between + [level(at: top)]).map(climbLevel)
  }

  /// The inputs the column resolved, as results echo them.
  func inputs(time: Date) throws -> [String: MCP.Value] {
    var inputs: [String: MCP.Value] = [
      "time": .string(time.ISO8601Format()), "winds_aloft": try .encoded(column)
    ]
    inputs["temperature_c"] = try surfaceTemperatureC.map(MCP.Value.encoded)
    inputs["altimeter_inhg"] = try altimeterInHg.map(MCP.Value.encoded)
    return inputs
  }

  /// The weather at an altitude, between the levels that bracket it, or the nearest level's beyond
  /// them.
  private func level(at altitudeFt: Double) -> Level {
    guard let above = levels.first(where: { $0.altitudeFt >= altitudeFt }),
      let below = levels.last(where: { $0.altitudeFt <= altitudeFt })
    else {
      let nearest = altitudeFt < levels[0].altitudeFt ? levels[0] : levels[levels.count - 1]
      return Level(
        altitudeFt: altitudeFt, temperatureC: nearest.temperatureC,
        windDirectionDeg: nearest.windDirectionDeg, windSpeedKt: nearest.windSpeedKt)
    }
    let span = above.altitudeFt - below.altitudeFt
    let fraction = span > 0 ? (altitudeFt - below.altitudeFt) / span : 0
    func between(_ low: Double, _ high: Double) -> Double { low + (high - low) * fraction }
    var level = Level(
      altitudeFt: altitudeFt, temperatureC: between(below.temperatureC, above.temperatureC))
    if let low = below.windDirectionDeg, let high = above.windDirectionDeg {
      let turn = (high - low).remainder(dividingBy: 360)
      level.windDirectionDeg = (low + turn * fraction + 360).truncatingRemainder(dividingBy: 360)
    }
    if let low = below.windSpeedKt, let high = above.windSpeedKt {
      level.windSpeedKt = between(low, high)
    }
    return level
  }

  private func climbLevel(_ level: Level) -> ClimbLevel {
    ClimbLevel(
      altitude: Measurement(value: level.altitudeFt, unit: .feet),
      conditions: Conditions(
        windDirection: level.windDirectionDeg.map { Measurement(value: $0, unit: .degrees) },
        windSpeed: level.windSpeedKt.map { Measurement(value: $0, unit: .knots) },
        temperature: Measurement(value: level.temperatureC, unit: .celsius),
        seaLevelPressure: altimeterInHg.map {
          Measurement(value: $0.value, unit: .inchesOfMercury)
        }))
  }

  /// A calm column that holds the surface temperature's deviation from the standard atmosphere, or
  /// the standard atmosphere itself.
  private static func calm(surfaceTemperatureC: Double?, fieldFt: Double) -> [Level] {
    let deviation = surfaceTemperatureC.map { $0 - isaTemperature(altitudeFt: fieldFt) } ?? 0
    return [fieldFt, tropopauseFt, PerformanceAircraft.topAltitudeRangeFt.upperBound].map {
      Level(
        altitudeFt: $0, temperatureC: isaTemperature(altitudeFt: $0) + deviation, windSpeedKt: 0)
    }
  }

  /// The forecast levels with their temperatures replaced by the standard atmosphere shifted to
  /// the surface temperature, beginning at the field.
  private static func shifted(
    _ forecast: [Level], surfaceTemperatureC: Double, fieldFt: Double
  ) -> [Level] {
    let deviation = surfaceTemperatureC - isaTemperature(altitudeFt: fieldFt)
    let levels = forecast.map {
      Level(
        altitudeFt: $0.altitudeFt,
        temperatureC: isaTemperature(altitudeFt: $0.altitudeFt) + deviation,
        windDirectionDeg: $0.windDirectionDeg, windSpeedKt: $0.windSpeedKt)
    }
    return fromField(levels, surfaceTemperatureC: surfaceTemperatureC, fieldFt: fieldFt)
  }

  /// The levels with one at the field beneath them, where the lowest is above it: the field
  /// level carries the surface temperature, or the lowest level's deviation from the standard
  /// atmosphere when none is known, and the lowest level's wind.
  private static func fromField(
    _ levels: [Level], surfaceTemperatureC: Double?, fieldFt: Double
  ) -> [Level] {
    guard let lowest = levels.first, lowest.altitudeFt > fieldFt else { return levels }
    let deviation = lowest.temperatureC - isaTemperature(altitudeFt: lowest.altitudeFt)
    let field = Level(
      altitudeFt: fieldFt,
      temperatureC: surfaceTemperatureC ?? isaTemperature(altitudeFt: fieldFt) + deviation,
      windDirectionDeg: lowest.windDirectionDeg, windSpeedKt: lowest.windSpeedKt)
    return [field] + levels
  }

  private static func level(_ level: MCP.Value) -> Level? {
    guard let fields = level.objectValue, let height = fields["geopotential_height_m"]?.number,
      let temperature = fields["temperature_c"]?.number,
      let direction = fields["wind_direction_true_deg"]?.number,
      let speed = fields["wind_speed_kt"]?.number
    else { return nil }
    return Level(
      altitudeFt: height * feetPerMeter, temperatureC: temperature, windDirectionDeg: direction,
      windSpeedKt: speed)
  }
}
