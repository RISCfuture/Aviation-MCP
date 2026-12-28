import AircraftPerformance
import Foundation
import MCP
import MeasurementKit

extension PerformanceTools {
  /// Stands in for the weight that a search for the weight ignores.
  private static let unusedWeight = Measurement(value: 0, unit: UnitMass.pounds)

  /// The maximum takeoff weight, or the maximum temperature at a weight, for one runway end or
  /// every end of an airport.
  func takeoffLimits(_ arguments: ToolArguments, through interface: PerformanceInterface)
    async throws -> ToolResult
  {
    let target = try LimitTarget(arguments)
    let aircraft = try PerformanceAircraft(
      arguments, through: interface, in: catalog, requiringWeight: target == .temperature)
    let choices = try aircraft.takeoffChoices(arguments)
    let loadout = try aircraft.loadout(
      arguments, phase: .takeoff, weight: aircraft.weight ?? Self.unusedWeight, choices: choices)
    let obstacle = try arguments.obstacle()
    let contamination = try PerformanceContamination.parse(arguments)
    let minimumWeight = try arguments.number("minimum_weight_lb", range: aircraft.weightRangeLb)
      .map { Measurement(value: $0, unit: UnitMass.pounds) }
    let site = try await site(arguments)
    let (runways, omitted) = try Self.limitRunways(arguments, site: site, obstacle: obstacle)
    let weather = try await surfaceWeather(
      arguments, airport: site.airport, needsTemperature: target == .weight)
    var figures = FigureEncoder(model: aircraft.model)
    let ignored = target == .weight ? ["weight_lb"] : ["temperature_c", "minimum_weight_lb"]
    let warnings =
      omitted + runways.flatMap(\.warnings) + weather.resolved.warnings
      + ignored.filter { arguments.values[$0] != nil }.map {
        "\($0) is ignored when solving for \(target.rawValue)."
      }
    let search = TakeoffLimitSearch(
      target: target, aircraft: aircraft, choices: choices, minimumWeight: minimumWeight)
    let results = try runways.map { runway in
      let input = runway.input()
      let conditions = weather.resolved.conditions(runwayHeadingDeg: runway.headingTrueDeg.value)
      var request = RunwayRequest(conditions: conditions, loadout: loadout, runway: input)
      request.contamination = contamination
      request.obstacle = obstacle
      var value: [String: MCP.Value] = [
        "aircraft": aircraft.description().merging(
          aircraft.takeoffEcho(try? aircraft.aircraft.choices(for: .takeoff, given: choices))),
        "solve_for": .string(target.rawValue),
        "inputs": .object(
          try site.inputs(
            runway: runway, weather: weather.resolved,
            pressureAltitude: conditions.pressureAltitude(elevation: input.elevation),
            contamination: contamination)),
        "wind_components": PerformanceJSON.windComponents(input, conditions: conditions),
        "disclaimers": .array(aircraft.disclaimers.map(MCP.Value.string))
      ]
      value.merge(search.limit(request, figures: &figures)) { $1 }
      return MCP.Value.object(value)
    }
    return Self.result(
      results, site: site, weather: weather.reported, figures: figures, warnings: warnings)
  }

  /// The runway end the arguments name, or every end of the airport NASR describes well enough
  /// to calculate, with a warning naming each end left out.
  static func limitRunways(
    _ arguments: ToolArguments, site: PerformanceSite, obstacle: Obstacle?
  ) throws -> (runways: [ResolvedRunway], omitted: [String]) {
    guard let airport = site.airport, try arguments.string("runway") == nil else {
      return (
        [try site.runway(arguments, requiring: "available_takeoff_run_ft") { $0.takeoffRunFt }],
        []
      )
    }
    guard try !RunwayOverrides(arguments).describesOneEnd, obstacle == nil else {
      throw ToolInputError(
        reason: "Runway overrides and obstacles describe one runway end; name the runway.")
    }
    var omitted: [String] = []
    let runways = airport.endIdentifiers.compactMap { name -> ResolvedRunway? in
      guard
        let runway = try? ResolvedRunway.resolve(
          airport: airport, end: airport.end(name), overrides: .init()),
        runway.takeoffRunFt != nil
      else {
        omitted.append(
          "Runway \(name) is left out: NASR does not publish enough about it; name it and supply "
            + "the missing values.")
        return nil
      }
      return runway
    }
    guard !runways.isEmpty else {
      throw ToolInputError(
        reason: "NASR does not publish enough about any runway at \(airport.identifier); name "
          + "a runway and supply its values.")
    }
    return (runways, omitted)
  }
}

/// What a takeoff limit search solves for.
enum LimitTarget: String {
  case weight, temperature

  init(_ arguments: ToolArguments) throws {
    guard let target = Self(rawValue: try arguments.string("solve_for", required: true) ?? "")
    else { throw ToolInputError(reason: "solve_for must be weight or temperature.") }
    self = target
  }
}

/// A takeoff limit search, run for one runway end at a time.
struct TakeoffLimitSearch {
  let target: LimitTarget
  let aircraft: PerformanceAircraft
  let choices: Choices
  /// The lightest weight a weight search considers, or `nil` for the lightest the manual's takeoff
  /// tables cover.
  let minimumWeight: Measurement<UnitMass>?

  /// The limit for one runway end and the constraint that sets it.
  func limit(_ request: RunwayRequest, figures: inout FigureEncoder) -> [String: MCP.Value] {
    switch target {
    case .weight: maximumWeight(request, figures: &figures)
    case .temperature: maximumTemperature(request, figures: &figures)
    }
  }

  private func maximumWeight(_ request: RunwayRequest, figures: inout FigureEncoder)
    -> [String: MCP.Value]
  {
    let search = aircraft.calculator.maxTakeoffWeight(request, minimumWeight: minimumWeight)
    if search.limit == nil, search.questions.isEmpty {
      let floor = search.range.map {
        Measurement(value: $0.lowerBound, unit: search.unit).converted(to: .pounds).value
      }
      figures.warn(
        "Runway \(request.runway.name): no takeoff weight"
          + (floor.map { " from \(Int($0.rounded())) lb up" } ?? "")
          + " satisfies the constraints.")
    }
    return Self.fields(
      search, key: "max_takeoff_weight_lb", runway: request.runway, in: .pounds, figures: &figures)
  }

  private func maximumTemperature(_ request: RunwayRequest, figures: inout FigureEncoder)
    -> [String: MCP.Value]
  {
    if let maximum = aircraft.limitations.maxTakeoffWeight(choices: choices),
      request.loadout.weight > maximum
    {
      figures.warn(
        "Runway \(request.runway.name): weight_lb exceeds the structural maximum takeoff weight.")
      return [
        "max_temperature_c": .null,
        "binding_constraint": .string(BindingConstraint.structuralLimit.rawValue),
        "binding_constraint_description": .string(
          BindingConstraint.structuralLimit.explanation),
        "relies_on_offscale_data": false
      ]
    }
    let search = aircraft.calculator.maxTakeoffTemperature(request)
    if search.limit == nil, search.questions.isEmpty {
      figures.warn(
        "Runway \(request.runway.name): no temperature the manual covers permits a takeoff at "
          + "weight_lb.")
    }
    return Self.fields(
      search, key: "max_temperature_c", runway: request.runway, in: .celsius, figures: &figures)
  }

  private static func fields<UnitType: Dimension & Sendable>(
    _ search: LimitSearchResult<UnitType>, key: String, runway: RunwayInput, in unit: UnitType,
    figures: inout FigureEncoder
  ) -> [String: MCP.Value] {
    if search.reliesOnOffscaleData { figures.noteOffscale("Runway \(runway.name) \(key)") }
    figures.ask(search.questions)
    if search.isNonMonotonic {
      figures.warn(
        "Runway \(runway.name): some values below \(key) don't satisfy the constraints; check the "
          + "one you plan to use with takeoff_performance.")
    }
    var fields: [String: MCP.Value] = [
      key: search.limit.map { .double(FigureEncoder.Rounding.down($0.converted(to: unit).value)) }
        ?? .null,
      "binding_constraint": (search.bindingConstraint?.rawValue).map(MCP.Value.string) ?? .null,
      "relies_on_offscale_data": .bool(search.reliesOnOffscaleData),
      "is_non_monotonic": .bool(search.isNonMonotonic),
      "notes": PerformanceJSON.notes(search.notes)
    ]
    fields["data_statuses"] = PerformanceJSON.statuses(search.statuses)
    fields["binding_constraint_description"] = (search.bindingConstraint?.explanation).map(
      MCP.Value.string)
    fields["binding_limit"] = search.limitName.map(MCP.Value.string)
    fields["questions"] = PerformanceJSON.questions(search.questions)
    return fields
  }
}

extension BindingConstraint {
  /// What the constraint means, as results explain it.
  fileprivate var explanation: String {
    switch self {
    case .fieldLength: "A takeoff length exceeds what the runway declares available."
    case .AFMData: "The manual gives no figure beyond this point."
    case .obstacleClearance:
      "The takeoff climb gradient falls short of what the obstacle requires."
    case .goAroundClimbGradient: "The aircraft cannot meet the manual's go-around climb gradient."
    case .structuralLimit: "The structural maximum takeoff weight."
    case .temperatureLimit: "The manual's operating temperature limit."
    case .windLimit: "The wind exceeds the manual's limit."
    case .elevationLimit: "The airport elevation lies outside the range the manual approves."
    case .accelerateStop: "The accelerate-stop distance exceeds what the runway declares available."
    case .climbLimitWeight: "The manual's climb-limited weight."
    case .brakeEnergyLimitWeight: "The manual's brake-energy-limited weight."
    case .operatingLimit: "An operating limit of the manual."
    }
  }
}
