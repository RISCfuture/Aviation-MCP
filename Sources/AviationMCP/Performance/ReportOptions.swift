import AircraftPerformance

/// The options that something in a phase's report depends on.
struct ReportOptions: Sendable {
  /// Those of the phase's principal figures, whose values say whether these have data.
  let principal: [AxisOptions]
  /// Those that change only something else in the report, such as a speed, a limit weight or the
  /// climb after a balked landing.
  let secondary: [AxisOptions]

  /// The axes of all of them.
  var axes: Set<Axis> { Set((principal + secondary).map(\.variation.axis)) }

  init(for phase: Phase, of aircraft: Aircraft, given choices: Choices = [:]) throws {
    let principal = try aircraft.options(for: phase, given: choices)
    self.principal = principal
    let shown = try aircraft.options(
      for: Self.identities(shownFor: phase, of: aircraft), given: choices)
    let limiting =
      phase == .climb ? try Self.takeoffWeightOptions(of: aircraft, given: choices) : []
    secondary = (shown + limiting).reduce(into: []) { secondary, option in
      let known = principal + secondary
      if !known.contains(where: { $0.variation.axis == option.variation.axis }) {
        secondary.append(option)
      }
    }
  }

  /// The takeoff options that decide the maximum takeoff weight, which a climb's weight is held to.
  private static func takeoffWeightOptions(of aircraft: Aircraft, given choices: Choices) throws
    -> [AxisOptions]
  {
    let limits = aircraft.limitations.all.filter { limit in
      limit.bound == .variable(.weight) && limit.identities.contains { $0.phase == .takeoff }
    }
    let axes = Set(limits.flatMap(\.conditions.valuesByAxis.keys))
    return try aircraft.options(for: .takeoff, given: choices)
      .filter { axes.contains($0.variation.axis) }
  }

  /// Everything the phase's tool may show a figure of.
  private static func identities(shownFor phase: Phase, of aircraft: Aircraft) -> Set<Identity> {
    let calculator = PerformanceCalculator(aircraft: aircraft)
    return switch phase {
    case .takeoff: calculator.takeoffIdentities
    case .landing: calculator.landingIdentities
    case .climb:
      calculator.climbProfileIdentities(of: .climb)
        .union(calculator.climbProfileIdentities(of: .takeoff))
        .union(calculator.timeFuelDistanceIdentities)
    default: aircraft.principalIdentities(of: phase)
    }
  }
}
