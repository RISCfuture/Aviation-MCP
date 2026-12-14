import Foundation
import MCP

/// The `cold_temperature_correction` tool: corrects published altitudes, or every altitude
/// restriction of a procedure, for a field colder than standard.
struct ColdTemperatureTool: Sendable {
  /// The altitude-restriction fields that hold an altitude to fly, as `get_procedure` gives them.
  private static let restrictionFields = [
    "altitude", "lower", "upper", "glide_slope_altitude", "glide_slope_intercept_altitude",
    "vertical_path_altitude"
  ]
  private static let altitudeRange = -1_500.0...45_000

  let store: AviationStore
  let weather: WeatherService

  func call(_ arguments: ToolArguments) async throws -> ToolResult {
    var result = ToolResult(results: [])
    let altitudes = try Self.altitudes(arguments)
    let procedureID = try arguments.string("procedure")
    guard (altitudes == nil) != (procedureID == nil) else {
      throw MCPError.invalidParams("Supply altitudes_ft or procedure, not both.")
    }
    var airport: AirportReference?
    if let identifier = try arguments.string("airport") {
      airport = try await AirportReference.resolve(
        identifier, recordID: try arguments.string("record_id"), store: store)
    }
    let (field, partial) = try await self.field(arguments, airport: airport, into: &result)
    var value = partial
    if let altitudes {
      value["altitudes"] = .array(altitudes.map { .object(Self.corrected($0, at: field)) })
    } else if let procedureID {
      guard let airport else {
        throw MCPError.invalidParams("procedure needs airport, the airport it serves.")
      }
      value["procedure"] = .object(
        try await procedure(
          procedureID, transition: try arguments.string("transition"), at: airport,
          field: field, into: &result))
    }
    result.warnings += Self.warnings(field)
    result.results = [.object(value)]
    return result
  }

  /// The field's elevation and temperature, from the airport and its report or as supplied.
  private func field(
    _ arguments: ToolArguments, airport: AirportReference?, into result: inout ToolResult
  ) async throws -> (ColdTemperature, [String: Value]) {
    let suppliedTemperature = try arguments.number("temperature_c", range: -90...60)
    let suppliedElevation = try arguments.number("elevation_ft", range: Self.altitudeRange)
    guard let airport else {
      guard let suppliedElevation, let suppliedTemperature else {
        throw MCPError.invalidParams("Supply airport, or elevation_ft and temperature_c.")
      }
      let field = ColdTemperature(elevationFt: suppliedElevation, temperatureC: suppliedTemperature)
      return (field, Self.describe(field, temperatureSource: "supplied"))
    }
    result.sources += airport.sources
    result.warnings += airport.warnings
    guard let elevation = suppliedElevation ?? airport.record["elevation_msl_ft"]?.number else {
      throw ToolInputError(
        reason: "\(airport.identifier) publishes no elevation; supply elevation_ft.")
    }
    var temperature = suppliedTemperature
    var source = "supplied"
    if temperature == nil {
      let reported = try await AirportWeather(weather: weather).report(
        ["temperature_c"], at: airport,
        time: try arguments.instant("time", default: .now) ?? .now,
        substitutes: "temperature_c", into: &result)
      temperature = reported.fields["temperature_c"]?.value.number
      source = reported.fields["temperature_c"]?.origin.rawValue ?? "reported"
    }
    guard let temperature else {
      throw WeatherFailure(
        provider: "weather",
        reason: "No temperature is reported for \(airport.identifier); supply temperature_c.")
    }
    let field = ColdTemperature(elevationFt: elevation, temperatureC: temperature)
    var value = Self.describe(field, temperatureSource: source)
    value["airport"] = .object(airport.summary)
    return (field, value)
  }

  private static func describe(_ field: ColdTemperature, temperatureSource: String)
    -> [String: Value]
  {
    [
      "elevation_ft": .double(field.elevationFt.rounded()),
      "temperature_c": .double(field.temperatureC),
      "temperature_source": .string(temperatureSource),
      "isa_deviation_c": .double((field.isaDeviationC * 10).rounded() / 10)
    ]
  }

  private static func altitudes(_ arguments: ToolArguments) throws -> [Double]? {
    guard let values = arguments.values["altitudes_ft"] else { return nil }
    guard let list = values.arrayValue, (1...50).contains(list.count) else {
      throw MCPError.invalidParams("altitudes_ft must be a list of 1 to 50 altitudes in feet MSL.")
    }
    return try list.map { value in
      guard let altitude = value.number, altitudeRange.contains(altitude) else {
        throw MCPError.invalidParams("Each altitude in altitudes_ft must be feet MSL.")
      }
      return altitude
    }
  }

  /// `altitude` with its correction, and rounded up to the next 100 ft as the AIM allows.
  private static func corrected(_ altitude: Double, at field: ColdTemperature) -> [String: Value] {
    let correction = field.correctionFt(altitudeFt: altitude).rounded(.up)
    return [
      "altitude_ft": .double(altitude),
      "height_above_field_ft": .double((altitude - field.elevationFt).rounded()),
      "correction_ft": .double(correction),
      "corrected_ft": .double(altitude + correction),
      "corrected_rounded_up_ft": .double(((altitude + correction) / 100).rounded(.up) * 100)
    ]
  }

  /// The procedure's legs that restrict altitude, each restriction corrected.
  private func procedure(
    _ identifier: String, transition: String?, at airport: AirportReference,
    field: ColdTemperature, into result: inout ToolResult
  ) async throws -> [String: Value] {
    let found = try await PeriodicQueries(store: store).search(
      kinds: ToolDefinition.getProcedure.kinds, sources: [],
      arguments: ToolArguments([
        "identifier": .string(identifier), "airport": .string(airport.identifier)
      ]))
    let expanded = try ProcedureExpansion.apply(found, transition: transition)
    guard expanded.results.count == 1, let procedure = expanded.results.first?.objectValue else {
      throw ToolInputError(
        reason: expanded.results.isEmpty
          ? "No procedure \(identifier) is published at \(airport.identifier); "
            + "find_procedures lists them."
          : "\(identifier) at \(airport.identifier) matches several procedures; name one "
            + "transition.")
    }
    result.sources += expanded.sources
    result.warnings += expanded.warnings
    let legs = (procedure["legs"]?.arrayValue ?? []).compactMap { Self.leg($0, at: field) }
      .reduce(into: [Value]()) { legs, leg in
        if !Self.repeats(leg, legs.last) { legs.append(leg) }
      }
    var value: [String: Value] = ["legs": .array(legs)]
    for key in ["id", "identifier", "procedure_type", "selected_transition"] {
      value[key] = procedure[key]
    }
    value["available_transitions"] = procedure["available_transitions"]
    return value
  }

  private static func leg(_ value: Value, at field: ColdTemperature) -> Value? {
    guard let leg = value.objectValue,
      let constraint = leg["altitude_constraint"]?.objectValue
    else { return nil }
    let altitudes: [Value] = restrictionFields.compactMap { name in
      guard let altitude = constraint[name]?.objectValue,
        altitude["unit"]?.stringValue == "ft", altitude["datum"]?.stringValue == "MSL",
        let feet = altitude["value"]?.number
      else { return nil }
      return .object(corrected(feet, at: field).merging(["restriction": .string(name)]) { $1 })
    }
    guard !altitudes.isEmpty else { return nil }
    return .object([
      "sequence": leg["sequence"] ?? .null, "fix": leg["fix"] ?? .null,
      "restriction": constraint["description"] ?? .null, "altitudes": .array(altitudes)
    ])
  }

  /// Whether `leg` restates `previous`, as where a transition ends at the fix the common route
  /// begins at.
  private static func repeats(_ leg: Value, _ previous: Value?) -> Bool {
    let key = { (leg: Value?) in
      [leg?.objectValue?["fix"], leg?.objectValue?["restriction"]]
    }
    return key(leg) == key(previous)
  }

  private static func warnings(_ field: ColdTemperature) -> [String] {
    guard field.isaDeviationC < 0 else {
      return ["The field is at or above standard temperature, so no correction applies."]
    }
    return [
      "In the U.S., corrections are required only at Cold Temperature Airports at or below "
        + "their published temperature, on the segments the FAA list names; this does not "
        + "check that list.",
      "Tell ATC of any corrected altitude flown in controlled airspace. An altitude ATC assigns "
        + "is not corrected on your own: if it is not safe, ask ATC for a higher one."
    ]
  }
}
