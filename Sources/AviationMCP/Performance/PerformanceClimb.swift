import AircraftPerformance
import Foundation
import MCP
import MeasurementKit

extension PerformanceTools {
  /// Climb gradient and rate by altitude for every climb schedule, from the field to a top
  /// altitude, in the forecast winds aloft.
  func climbProfile(_ arguments: ToolArguments, through interface: PerformanceInterface)
    async throws -> ToolResult
  {
    let aircraft = try PerformanceAircraft(arguments, through: interface, in: catalog)
    let weight = try aircraft.weight(
      within: aircraft.limitations.maxTakeoffWeight(choices: aircraft.options),
      operation: "takeoff")
    let loadout = try aircraft.loadout(
      arguments, phase: .climb, weight: weight, choices: aircraft.options)
    let topFt = try aircraft.climbTopFt(arguments)
    let course = try arguments.number("course_true_deg", range: 0...360)
    let site = try await site(arguments)
    var fieldWarnings: [String] = []
    let field = try Self.fieldElevation(arguments, site: site, warnings: &fieldWarnings)
    guard topFt > field.value else {
      throw ToolInputError(reason: "top_altitude_ft must be above the field elevation.")
    }
    let overrides = try WeatherOverrides(arguments)
    let time = try arguments.instant("time", default: .now) ?? .now
    let reported = try await report(
      Self.climbWeatherFields(overrides), at: time, airport: site.airport, required: false)
    let atmosphere = ClimbAtmosphere(
      reported: reported, overrides: overrides, time: time, fieldElevationFt: field.value)
    let levels = atmosphere.climbLevels(fromFt: field.value, toFt: topFt)
    let named = try NamedClimbSchedule.schedules(
      for: aircraft.aircraft, options: aircraft.options)
    let profile = aircraft.calculator.climbProfile(
      ClimbRequest(loadout: loadout, schedules: named.map(\.schedule), levels: levels))
    let climb = ClimbReport(
      profile: profile, schedules: named, fieldFt: field.value, topFt: topFt, courseDeg: course,
      windsApplied: !atmosphere.isCalm,
      terrainStart: try Self.terrainStart(arguments, site: site, field: field))
    var figures = FigureEncoder(model: aircraft.model)
    var inputs = try Self.climbInputs(
      arguments, atmosphere: atmosphere, time: time, field: field, site: site)
    inputs["top_altitude_ft"] = .double(topFt)
    let totals = try Self.timeFuelDistance(
      aircraft, loadout: loadout, from: levels[0], to: levels[levels.count - 1],
      figures: &figures)
    let value = Self.climbOutput(
      climb, totals: totals, inputs: inputs, aircraft: aircraft, figures: &figures)
    Self.warnAboveKnownAtmosphere(topFt, atmosphere: atmosphere, figures: &figures)
    return Self.result(
      [.object(value)], site: site, weather: reported, figures: figures,
      warnings: fieldWarnings + atmosphere.warnings)
  }

  /// The climb's levels, schedules and totals with the notes and questions that go with them.
  private static func climbOutput(
    _ climb: ClimbReport, totals: [String: MCP.Value], inputs: [String: MCP.Value],
    aircraft: PerformanceAircraft, figures: inout FigureEncoder
  ) -> [String: MCP.Value] {
    let schedules = climb.schedules(figures: &figures)
    figures.ask(climb.profile.questions)
    var value: [String: MCP.Value] = [
      "aircraft": aircraft.description(includingSafetyFactor: false),
      "inputs": .object(inputs), "levels": .array(climb.levels()),
      "schedules": .object(schedules),
      "disclaimers": .array(aircraft.disclaimers.map(MCP.Value.string))
    ]
    value.merge(totals) { $1 }
    value.merge(
      reportFields(
        aircraft, notes: climb.profile.notes, questions: climb.profile.questions,
        unavailable: climb.missingClimbs
          + (totals.isEmpty ? ["time_fuel_distance_to_climb"] : []))
    ) { $1 }
    value["query_terrain"] = climb.terrainComparison(schedules)
    return value
  }

  private static func warnAboveKnownAtmosphere(
    _ topFt: Double, atmosphere: ClimbAtmosphere, figures: inout FigureEncoder
  ) {
    guard let highestFt = atmosphere.highestLevelFt, topFt > highestFt else { return }
    figures.warn(
      "The atmosphere above \(Int(highestFt)) ft is unknown; figures above it hold the conditions "
        + "there.")
  }

  /// Every input of a climb echoed with its origin.
  private static func climbInputs(
    _ arguments: ToolArguments, atmosphere: ClimbAtmosphere, time: Date, field: Sourced<Double>,
    site: PerformanceSite
  ) throws -> [String: MCP.Value] {
    var inputs = try atmosphere.inputs(time: time)
    inputs["field_elevation_ft"] = try .encoded(field)
    inputs["airport"] = site.airport?.description
    inputs["runway"] = try arguments.string("runway").map(MCP.Value.string)
    inputs["course_true_deg"] = try arguments.number("course_true_deg", range: 0...360).map(
      MCP.Value.double)
    return inputs
  }

  /// The weather fields a climb reads that the caller did not override.
  private static func climbWeatherFields(_ overrides: WeatherOverrides) -> [String] {
    ["pressure_levels"] + (overrides.temperatureC == nil ? ["temperature_c"] : [])
      + (overrides.altimeterInHg == nil ? ["altimeter_inhg"] : [])
  }

  private static func fieldElevation(
    _ arguments: ToolArguments, site: PerformanceSite, warnings: inout [String]
  ) throws -> Sourced<Double> {
    if let value = try arguments.number("elevation_ft", range: -1_500...15_000) {
      return Sourced(value, .override)
    }
    guard let airport = site.airport else {
      throw ToolInputError(reason: "The field elevation is unknown; supply elevation_ft.")
    }
    if let runway = try arguments.string("runway") {
      if let threshold = try airport.end(runway).number("threshold_elevation_msl_ft") {
        return Sourced(threshold, .nasr)
      }
      warnings.append(
        "NASR publishes no threshold elevation for this runway end; the airport elevation is used.")
    }
    guard let elevation = airport.elevationFt else {
      throw ToolInputError(
        reason: "NASR publishes no elevation for the airport; supply elevation_ft.")
    }
    return Sourced(elevation, .nasr, note: "airport elevation")
  }

  /// Where the departure corridor starts for `query_terrain`: the departure end of a named
  /// runway, which is the lower of its two threshold elevations, or the field elevation when no
  /// runway or an elevation override stands in for it.
  ///
  /// - Returns: `nil` when a named runway's departure-end elevation is unknown.
  private static func terrainStart(
    _ arguments: ToolArguments, site: PerformanceSite, field: Sourced<Double>
  ) throws -> ClimbReport.TerrainStart? {
    guard field.origin != .override, let airport = site.airport,
      let runway = try arguments.string("runway")
    else { return .init(altitudeFt: field.value, point: "field_elevation") }
    let end = try airport.end(runway)
    guard let threshold = end.number("threshold_elevation_msl_ft"),
      let far = end.opposite?["threshold_elevation_msl_ft"].flatMap(\.number)
    else { return nil }
    return .init(altitudeFt: min(threshold, far), point: "departure_end")
  }
}
