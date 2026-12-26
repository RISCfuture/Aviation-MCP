import AircraftPerformance

/// A climb schedule by the name results give it.
struct NamedClimbSchedule: Sendable {
  let name: String
  let schedule: ClimbSchedule
}

extension NamedClimbSchedule {
  static let takeoff = Self(name: "takeoff", schedule: ClimbSchedule(phase: .takeoff))

  private static let enroute = "enroute"
  /// The axes that tell schedules apart, in the order a name spells them.
  private static let axes: [Axis] = [.climbSchedule, .climbTechnique, .airframeIce, .antiIce]
  /// What a name calls an ice setting, whose own values, such as `on`, say little alone.
  private static let iceNames: [Axis: String] = [.airframeIce: "ice", .antiIce: "anti_ice"]
  /// Published names that differ from the ones the rules here give.
  private static let publishedNames = ["enroute_obstacle_anti_ice": "enroute_obstacle_ice"]

  /// The climbs an aircraft has figures for: the takeoff climb, then each enroute climb schedule
  /// that agrees with the options chosen.
  ///
  /// The schedule flown when nothing is chosen is `enroute`. Another adds what it differs by, as in
  /// `enroute_obstacle` or `enroute_ice`.
  static func schedules(for aircraft: Aircraft, options: Choices) throws -> [Self] {
    let hasTakeoffClimb = !aircraft.identities.isDisjoint(
      with: [.takeoffClimbGradient, .takeoffClimbRate])
    return (hasTakeoffClimb ? [takeoff] : []) + (try enrouteSchedules(for: aircraft, options))
  }

  private static func enrouteSchedules(for aircraft: Aircraft, _ options: Choices) throws
    -> [Self]
  {
    guard !aircraft.identities.isDisjoint(with: [.climbClimbRate, .climbClimbGradient]) else {
      return []
    }
    let pinned = options.valuesByAxis.filter { axes.contains($0.key) }
    let others = Choices(options.valuesByAxis.filter { !axes.contains($0.key) })
    let schedules: [ClimbSchedule]
    do {
      schedules = try aircraft.climbSchedules(given: others)
    } catch let refusal {
      // The figures of the default schedule carry the question to the caller.
      guard case .choiceRequired = refusal.kind else { throw refusal }
      schedules = []
    }
    let named = schedules.map { Self(name: name(of: $0, among: schedules), schedule: $0) }
      .filter { named in
        pinned.allSatisfy { axis, values in
          named.schedule.choices.valuesByAxis[axis].map { $0 == values } ?? true
        }
      }
    return named.isEmpty ? [Self(name: enroute, schedule: ClimbSchedule())] : named
  }

  private static func name(of schedule: ClimbSchedule, among schedules: [ClimbSchedule]) -> String {
    let differences = axes.compactMap { axis -> String? in
      let baseline = schedules.first?.choices[axis]
      guard let value = schedule.choices[axis], value != baseline else { return nil }
      let spelled = value.rawValue.replacing("-", with: "_")
      guard let ice = iceNames[axis] else { return spelled }
      let others = Set(schedules.compactMap { $0.choices[axis] }).subtracting([baseline ?? value])
      return others.count > 1 ? "\(ice)_\(spelled)" : ice
    }
    let name = ([enroute] + differences).joined(separator: "_")
    return publishedNames[name] ?? name
  }
}
