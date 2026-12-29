import AircraftPerformance
import Foundation
import MCP
import MeasurementKit

/// The `options` argument: an object of values by option name, as `aircraft_catalog` lists them.
enum OptionsArgument {
  /// The choices the argument makes.
  ///
  /// - Throws: ``ToolInputError`` for an option or value the aircraft's configuration doesn't have,
  ///   naming the ones it does.
  static func parse(_ arguments: ToolArguments, for aircraft: Aircraft) throws -> Choices {
    guard let given = arguments.values["options"] else { return [:] }
    guard let given = given.objectValue else {
      throw MCPError.invalidParams("options must be an object of values by option name")
    }
    let variations = aircraft.package.variations(in: aircraft.configuration)
    return Choices(
      Dictionary(
        uniqueKeysWithValues: try given.map { name, value in
          guard let variation = variations.first(where: { $0.axis.rawValue == name }) else {
            throw ToolInputError(
              reason: "\(name) is not an option of the \(aircraft.title); its options are "
                + "\(variations.map(\.axis.rawValue).sorted().joined(separator: ", ")).")
          }
          return (variation.axis, try chosen(value, on: variation))
        }))
  }

  private static func chosen(_ value: MCP.Value, on variation: VariationInfo) throws
    -> ChosenValues
  {
    let names = value.stringValue.map { [$0] } ?? value.arrayValue?.compactMap(\.stringValue) ?? []
    let known = variation.values.map(\.value.rawValue)
    guard !names.isEmpty, names.allSatisfy(known.contains),
      names.count == 1 || variation.allowsMultiple
    else {
      throw ToolInputError(
        reason: "options.\(variation.axis) must be "
          + (variation.allowsMultiple ? "one or more" : "one")
          + " of \(known.joined(separator: ", ")).")
    }
    return ChosenValues(Set(names.map(AxisValue.init(rawValue:))))
  }
}

/// The `additional_inputs` argument: numbers by input name, for what an aircraft's figures depend
/// on beyond the weight, runway and weather arguments, each in the unit `aircraft_catalog` states.
enum AdditionalInputs {
  /// Inputs the other arguments supply.
  static let suppliedElsewhere: Set<Variable> = [
    .weight, .altitude, .airportElevation, .temperature, .isaDeviation, .headwind, .tailwind,
    .crosswind, .windSpeed, .windDirection, .windAngle, .runwayHeading, .slope, .depth, .rwycc,
    .runwayLength, .headwindAtAltitude, .tailwindAtAltitude
  ]

  /// The inputs the argument gives.
  ///
  /// - Throws: ``ToolInputError`` for an input the phase's figures don't read, naming those they do.
  static func parse(
    _ arguments: ToolArguments, for aircraft: Aircraft, phase: Phase, choices: Choices
  ) throws -> Inputs {
    var inputs = Inputs()
    guard let given = arguments.values["additional_inputs"] else { return inputs }
    guard let given = given.objectValue else {
      throw MCPError.invalidParams("additional_inputs must be an object of numbers by input name")
    }
    let accepted = try accepted(by: aircraft, phase: phase, choices: choices)
    let names = accepted.map(\.variable.rawValue)
    let unread = given.keys.filter { !names.contains($0) }.sorted()
    guard unread.isEmpty else {
      throw ToolInputError(
        reason: "The \(aircraft.title) \(phase) figures do not read "
          + "\(unread.joined(separator: ", ")); the additional inputs they read are "
          + "\(names.isEmpty ? "none" : names.joined(separator: ", ")).")
    }
    for requirement in accepted {
      let name = requirement.variable.rawValue
      guard let value = given[name] else { continue }
      guard let number = value.number, number.isFinite else {
        throw MCPError.invalidParams("additional_inputs.\(name) must be a finite number")
      }
      if let dimension = aircraft.package.dimension(of: requirement.variable) {
        inputs.set(requirement.variable, Measurement(value: number, unit: dimension))
      } else {
        inputs.set(requirement.variable, number: number)
      }
    }
    return inputs
  }

  /// The inputs a phase's figures read that no other argument supplies.
  static func accepted(by aircraft: Aircraft, phase: Phase, choices: Choices = [:]) throws
    -> [InputRequirement]
  {
    try aircraft.requiredInputs(for: aircraft.principalIdentities(of: phase), choices: choices)
      .filter { !suppliedElsewhere.contains($0.variable) }
  }
}

/// What an aircraft's data covers, by the names results have always given it.
enum PerformanceCapability: String, CaseIterable, Sendable {
  case vref
  case contamination
  case iceProtection = "ice_protection"
  case goAroundClimbGradient = "go_around_climb_gradient"
  case balkedLandingClimb = "balked_landing_climb"
  case enrouteObstacleClimb = "enroute_obstacle_climb"
  case timeFuelDistanceToClimb = "time_fuel_distance_to_climb"
  case leanOfPeakClimb = "lean_of_peak_climb"
  case airConditionerCorrection = "air_conditioner_correction"
  case wetUnpavedCorrection = "wet_unpaved_correction"

  private static let phases: [Phase] = [.takeoff, .climb, .landing]

  /// The capabilities of an aircraft, sorted by name.
  static func capabilities(of aircraft: Aircraft) -> [Self] {
    let options = phases.flatMap { (try? aircraft.options(for: $0)) ?? [] }
    return allCases.filter { $0.applies(to: aircraft.identities, options) }
      .sorted { $0.rawValue < $1.rawValue }
  }

  private func applies(to identities: Set<Identity>, _ options: [AxisOptions]) -> Bool {
    /// Whether some phase has figures for a value of an axis other than its baseline.
    func varies(_ axes: Axis..., to value: AxisValue? = nil) -> Bool {
      options.contains { axis in
        axes.contains(axis.variation.axis)
          && axis.availableValues.contains { available in
            value.map { $0 == available } ?? (axis.variation.baseline != available)
          }
      }
    }
    return switch self {
    case .vref: identities.contains(.landingSpeedVref)
    case .contamination: varies(.runwayContamination)
    case .iceProtection: varies(.airframeIce, .antiIce)
    case .goAroundClimbGradient: identities.contains(Identity(.goAround, "climb-gradient-met"))
    case .balkedLandingClimb:
      !identities.isDisjoint(with: [.goAroundClimbGradient, .goAroundClimbRate])
    case .enrouteObstacleClimb: varies(.climbSchedule, to: "obstacle")
    case .timeFuelDistanceToClimb:
      !identities.isDisjoint(with: [.climbClimbTime, .climbClimbFuel, .climbClimbDistance])
    case .leanOfPeakClimb: varies(.climbTechnique, to: "lean-of-peak")
    case .airConditionerCorrection: varies(.airConditioner)
    case .wetUnpavedCorrection: varies(.runwaySurface, to: "wet-grass")
    }
  }
}
