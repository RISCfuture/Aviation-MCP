import Foundation
import MCP

/// The `atmosphere` tool: pressure and density altitude, the deviation from standard and the
/// speed of sound at an airport's reported conditions or supplied ones, with an airspeed given
/// as calibrated, true or Mach converted to the others.
struct AtmosphereTool: Sendable {
  private static let surfaceFields = ["temperature_c", "dewpoint_c", "altimeter_inhg"]

  let store: AviationStore
  let weather: WeatherService

  func call(_ arguments: ToolArguments) async throws -> ToolResult {
    var result = ToolResult(results: [])
    let air = try await conditions(arguments, into: &result)
    var value = air.value
    if let speeds = try Self.airspeeds(arguments, in: air) { value["airspeeds"] = .object(speeds) }
    result.results = [.object(value)]
    return result
  }

  /// Weather values the caller supplies.
  private struct Supplied {
    let temperatureC: Double?
    let dewpointC: Double?
    let altimeterHPa: Double?
  }

  /// The supplied conditions, or the airport's reported ones with any supplied value in place
  /// of the report's.
  private func conditions(
    _ arguments: ToolArguments, into result: inout ToolResult
  ) async throws -> AirConditions {
    let supplied = Supplied(
      temperatureC: try arguments.number("temperature_c", range: -90...60),
      dewpointC: try arguments.number("dewpoint_c", range: -90...60),
      altimeterHPa: try Self.altimeterHPa(arguments))
    guard let identifier = try arguments.string("airport") else {
      return try AirConditions(
        temperatureC: supplied.temperatureC, dewpointC: supplied.dewpointC,
        level: try Self.level(arguments, altimeterHPa: supplied.altimeterHPa), sources: [:])
    }
    if arguments.values["altitude_ft"] != nil || arguments.values["pressure_altitude_ft"] != nil {
      throw MCPError.invalidParams(
        "airport gives surface conditions at its elevation; omit altitude_ft and "
          + "pressure_altitude_ft, or omit airport.")
    }
    let airport = try await AirportReference.resolve(
      identifier, recordID: try arguments.string("record_id"), store: store)
    result.sources = airport.sources
    result.warnings = airport.warnings
    var reported = ReportedWeather()
    if supplied.temperatureC == nil || supplied.altimeterHPa == nil {
      reported = try await AirportWeather(weather: weather).report(
        Self.surfaceFields, at: airport,
        time: try arguments.instant("time", default: .now) ?? .now,
        substitutes: "temperature_c and altimeter_inhg", into: &result)
    }
    return try Self.surface(at: airport, supplied: supplied, reported: reported)
  }

  /// The surface conditions at `airport`, each supplied value in place of the reported one.
  private static func surface(
    at airport: AirportReference, supplied: Supplied, reported: ReportedWeather
  ) throws -> AirConditions {
    guard let elevation = airport.record["elevation_msl_ft"].flatMap(\.number) else {
      throw ToolInputError(
        reason: "\(airport.identifier) publishes no elevation; supply altitude_ft instead.")
    }
    func value(_ supplied: Double?, _ field: String) -> (Double?, String?) {
      if let supplied { return (supplied, "supplied") }
      let reported = reported.fields[field]
      return (reported?.value.number, reported?.origin.rawValue)
    }
    let (temperatureC, temperatureSource) = value(supplied.temperatureC, "temperature_c")
    let (dewpointC, dewpointSource) = value(supplied.dewpointC, "dewpoint_c")
    let (altimeterInHg, altimeterSource) = value(
      supplied.altimeterHPa.map { $0 / StandardAtmosphere.hectopascalsPerInHg }, "altimeter_inhg")
    guard let altimeterInHg else {
      throw WeatherFailure(
        provider: "weather",
        reason: "No altimeter setting is reported for \(airport.identifier); supply "
          + "altimeter_inhg or altimeter_hpa.")
    }
    var conditions = try AirConditions(
      temperatureC: temperatureC, dewpointC: dewpointC,
      level: .field(
        elevationFt: elevation,
        altimeterHPa: altimeterInHg * StandardAtmosphere.hectopascalsPerInHg),
      sources: [
        "temperature": temperatureSource, "dewpoint": dewpointSource,
        "altimeter": altimeterSource
      ].compactMapValues(\.self))
    conditions.airport = airport.summary
    return conditions
  }

  private static func altimeterHPa(_ arguments: ToolArguments) throws -> Double? {
    let inches = try arguments.number("altimeter_inhg", range: 25...33)
    let hectopascals = try arguments.number("altimeter_hpa", range: 850...1_100)
    if inches != nil, hectopascals != nil {
      throw MCPError.invalidParams("Supply altimeter_inhg or altimeter_hpa, not both.")
    }
    return hectopascals ?? inches.map { $0 * StandardAtmosphere.hectopascalsPerInHg }
  }

  private static func level(_ arguments: ToolArguments, altimeterHPa: Double?) throws
    -> AirConditions.Level
  {
    let ceilingFt = StandardAtmosphere.ceilingMeters / StandardAtmosphere.metersPerFoot
    if let pressureAltitude = try arguments.number(
      "pressure_altitude_ft", range: -2_000...ceilingFt)
    {
      return .pressureAltitude(feet: pressureAltitude)
    }
    guard let altitude = try arguments.number("altitude_ft", range: -2_000...ceilingFt),
      let altimeterHPa
    else {
      throw MCPError.invalidParams(
        "Supply airport, pressure_altitude_ft, or altitude_ft with altimeter_inhg or "
          + "altimeter_hpa.")
    }
    return .field(elevationFt: altitude, altimeterHPa: altimeterHPa)
  }

  /// The supplied airspeed converted to calibrated, equivalent and true airspeed and Mach.
  private static func airspeeds(_ arguments: ToolArguments, in air: AirConditions) throws
    -> [String: Value]?
  {
    let given = [
      ("cas_kt", try arguments.number("cas_kt", range: 0...660)),
      ("tas_kt", try arguments.number("tas_kt", range: 0...1_200)),
      ("mach", try arguments.number("mach", range: 0...0.99))
    ].compactMap { name, value in value.map { (name, $0) } }
    guard let (name, speed) = given.first else { return nil }
    guard given.count == 1 else {
      throw MCPError.invalidParams("Supply one of cas_kt, tas_kt and mach.")
    }
    let sound = StandardAtmosphere.speedOfSoundKt(temperatureK: air.temperatureK)
    let mach =
      switch name {
      case "cas_kt": StandardAtmosphere.mach(calibratedKt: speed, pressureHPa: air.pressureHPa)
      case "tas_kt": speed / sound
      default: speed
      }
    guard mach < 1 else {
      throw ToolInputError(reason: "The airspeed is supersonic here; only subsonic speeds convert.")
    }
    let trueSpeed = mach * sound
    return [
      "cas_kt": .double(
        rounded(StandardAtmosphere.calibratedKt(mach: mach, pressureHPa: air.pressureHPa))),
      "eas_kt": .double(
        rounded(trueSpeed * (air.density / StandardAtmosphere.seaLevelDensity).squareRoot())),
      "tas_kt": .double(rounded(trueSpeed)),
      "mach": .double((mach * 1_000).rounded() / 1_000)
    ]
  }
}

/// The state of the air at one level, from a temperature and either a pressure altitude or an
/// altitude with its altimeter setting.
struct AirConditions: Sendable {
  enum Level: Sendable {
    case pressureAltitude(feet: Double)
    case field(elevationFt: Double, altimeterHPa: Double)
  }

  let temperatureK: Double
  let dewpointC: Double?
  let pressureHPa: Double
  let pressureAltitudeFt: Double
  let elevationFt: Double?
  var airport: [String: Value]?
  /// Where each weather value came from, for conditions read at an airport.
  let sources: [String: String]

  /// - Throws: ``ToolInputError`` when the temperature is unknown.
  init(temperatureC: Double?, dewpointC: Double?, level: Level, sources: [String: String])
    throws
  {
    guard let temperatureC else {
      throw ToolInputError(reason: "Supply temperature_c, the outside air temperature.")
    }
    temperatureK = temperatureC + StandardAtmosphere.kelvinOffset
    self.dewpointC = dewpointC.map { min($0, temperatureC) }
    self.sources = sources
    switch level {
    case .pressureAltitude(let feet):
      pressureAltitudeFt = feet
      pressureHPa = StandardAtmosphere.pressureHPa(
        atMeters: feet * StandardAtmosphere.metersPerFoot)
      elevationFt = nil
    case .field(let elevation, let altimeter):
      pressureHPa = StandardAtmosphere.stationPressureHPa(
        altimeterHPa: altimeter, elevationMeters: elevation * StandardAtmosphere.metersPerFoot)
      pressureAltitudeFt =
        StandardAtmosphere.altitudeMeters(atPressureHPa: pressureHPa)
        / StandardAtmosphere.metersPerFoot
      elevationFt = elevation
    }
  }

  /// The density of the air, lightened by water vapor when the dewpoint is known.
  var density: Double {
    StandardAtmosphere.density(
      pressureHPa: pressureHPa, temperatureK: temperatureK, dewpointC: dewpointC)
  }

  /// The conditions as results give them.
  var value: [String: Value] {
    let standard = StandardAtmosphere.temperatureK(
      atMeters: pressureAltitudeFt * StandardAtmosphere.metersPerFoot)
    let dryDensity = StandardAtmosphere.density(
      pressureHPa: pressureHPa, temperatureK: temperatureK, dewpointC: nil)
    var value: [String: Value] = [
      "pressure_altitude_ft": .double(pressureAltitudeFt.rounded()),
      "density_altitude_ft": .double(Self.densityAltitudeFt(density).rounded()),
      "temperature_c": .double(rounded(temperatureK - StandardAtmosphere.kelvinOffset)),
      "isa_temperature_c": .double(rounded(standard - StandardAtmosphere.kelvinOffset)),
      "isa_deviation_c": .double(rounded(temperatureK - standard)),
      "pressure_hpa": .double(rounded(pressureHPa)),
      "density_kg_m3": .double((density * 10_000).rounded() / 10_000),
      "density_ratio": .double(
        (density / StandardAtmosphere.seaLevelDensity * 10_000).rounded()
          / 10_000),
      "speed_of_sound_kt": .double(
        rounded(StandardAtmosphere.speedOfSoundKt(temperatureK: temperatureK)))
    ]
    if let dewpointC {
      value["dewpoint_c"] = .double(rounded(dewpointC))
      value["dry_density_altitude_ft"] = .double(Self.densityAltitudeFt(dryDensity).rounded())
    }
    value["elevation_ft"] = elevationFt.map(Value.double)
    value["airport"] = airport.map(Value.object)
    if !sources.isEmpty { value["sources"] = .object(sources.mapValues(Value.string)) }
    return value
  }

  private static func densityAltitudeFt(_ density: Double) -> Double {
    StandardAtmosphere.altitudeMeters(atDensity: density) / StandardAtmosphere.metersPerFoot
  }
}

private func rounded(_ value: Double) -> Double { (value * 10).rounded() / 10 }
