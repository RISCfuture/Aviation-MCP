import AircraftPerformance
import Foundation
import MCP
import MeasurementKit

/// A climb profile read out between the field and the top altitude.
struct ClimbReport {
  private static let levelStepFt = 1_000.0
  private static let samplingStepFt = 100.0
  private static let gradientUnit = UnitSlope.feetPerNauticalMile.symbol

  /// Where `query_terrain` should start the climb.
  struct TerrainStart {
    let altitudeFt: Double
    /// `departure_end` or `field_elevation`.
    let point: String
  }

  let profile: ClimbProfile
  /// The climbs the aircraft has figures for.
  let schedules: [NamedClimbSchedule]
  let fieldFt: Double
  let topFt: Double
  let courseDeg: Double?
  /// Whether the profile's column carries wind, so that ground gradients differ from still-air
  /// ones.
  let windsApplied: Bool
  let terrainStart: TerrainStart?

  init(
    profile: ClimbProfile, schedules: [NamedClimbSchedule], fieldFt: Double, topFt: Double,
    courseDeg: Double?, windsApplied: Bool = true, terrainStart: TerrainStart? = nil
  ) {
    self.profile = profile
    self.schedules = schedules
    self.fieldFt = fieldFt
    self.topFt = topFt
    self.courseDeg = courseDeg
    self.windsApplied = windsApplied
    self.terrainStart = terrainStart
  }

  /// The climbs a profile can have that the aircraft has no figures for.
  var missingClimbs: [String] {
    let phases = Set(schedules.map(\.schedule.phase))
    return (phases.contains(.takeoff) ? [] : ["schedules.takeoff"])
      + (phases.contains(.climb) ? [] : ["schedules.enroute"])
  }

  /// The field, each whole thousand feet above it, and the top.
  var levelAltitudes: [Double] {
    let first = ((fieldFt / Self.levelStepFt).rounded(.down) + 1) * Self.levelStepFt
    return [fieldFt] + Array(stride(from: first, to: topFt, by: Self.levelStepFt)) + [topFt]
  }

  /// The gradient over the ground along a course, from the still-air gradient and the wind.
  ///
  /// - Returns: The ground gradient, or `nil` where the wind leaves no groundspeed along the
  ///   course.
  static func groundGradient(
    air: Double, trueAirspeedKt: Double, windFromDeg: Double, windSpeedKt: Double,
    courseDeg: Double
  ) -> Double? {
    let angle = (windFromDeg - courseDeg) * .pi / 180
    let headwind = windSpeedKt * cos(angle)
    let crosswind = windSpeedKt * sin(angle)
    guard trueAirspeedKt > abs(crosswind) else { return nil }
    let groundSpeed =
      (trueAirspeedKt * trueAirspeedKt - crosswind * crosswind).squareRoot()
      - headwind
    guard groundSpeed > 0 else { return nil }
    return air * trueAirspeedKt / groundSpeed
  }

  /// Conditions and every schedule's figures at each level.
  func levels() -> [MCP.Value] {
    levelAltitudes.map { altitude in
      let point = feet(altitude)
      var level: [String: MCP.Value] = ["altitude_ft": .double(altitude.rounded())]
      level["outside_air_temperature_c"] = profileLevel(at: altitude)?.conditions.temperature.map {
        .double(($0.converted(to: .celsius).value * 10).rounded() / 10)
      }
      level["wind_direction_true_deg"] = profile.windDirection(at: point).map {
        .double($0.converted(to: .degrees).value.rounded())
      }
      level["wind_speed_kt"] = profile.windSpeed(at: point).map {
        .double($0.converted(to: .knots).value.rounded())
      }
      level["schedules"] = .object(
        Dictionary(
          uniqueKeysWithValues: schedules.map { ($0.name, figures(at: altitude, $0.schedule)) }))
      return .object(level)
    }
  }

  /// Each schedule's options, its minimum gradient and rate over the climb, the distance to the top
  /// and any bands the manual data does not cover.
  func schedules(figures: inout FigureEncoder) -> [String: MCP.Value] {
    var schedules: [String: MCP.Value] = [:]
    for named in self.schedules {
      let schedule = named.schedule
      var summary = minimums(of: named, figures: &figures)
      summary["options"] = .object(
        schedule.choices.valuesByAxis.reduce(into: [:]) { options, choice in
          options[choice.key.rawValue] = (choice.value.only?.rawValue).map(MCP.Value.string)
        })
      summary["bands_without_gradient"] = .array(
        profile.bandsWithoutGradient(
          from: feet(fieldFt), to: feet(topFt), schedule: schedule
        ).map {
          .object([
            "from_ft": .double($0.lowerBound.converted(to: .feet).value),
            "to_ft": .double($0.upperBound.converted(to: .feet).value)
          ])
        })
      summary["still_air_distance_nm"] = profile.distance(
        from: feet(fieldFt), to: feet(topFt), schedule: schedule
      ).map { Self.tenths($0.converted(to: .nauticalMiles).value) }
      if courseDeg != nil {
        summary["ground_distance_nm"] = groundDistance(schedule).map(Self.tenths)
      }
      schedules[named.name] = .object(summary)
    }
    return schedules
  }

  /// The lowest gradient, rate and, along a course, gradient over the ground of a schedule.
  ///
  /// Only the first that is missing adds a warning: what refuses one refuses the others.
  private func minimums(of named: NamedClimbSchedule, figures: inout FigureEncoder)
    -> [String: MCP.Value]
  {
    let schedule = named.schedule
    let gradient = minimum { self.gradient(at: $0, schedule) }
    let refusal = gradientRefusal(schedule)
    var fields = [
      "minimum_gradient_ft_per_nm": figures.encode(
        gradient, "\(named.name) minimum_gradient_ft_per_nm", unit: Self.gradientUnit,
        because: refusal, rounding: .down)
    ]
    let rate = minimumRate(schedule)
    fields["minimum_rate_ft_per_min"] = rate.map {
      figures.encode(
        $0.value.map { rate, uncertainty in
          (
            rate.converted(to: .feetPerMinute).value,
            uncertainty?.converted(to: .feetPerMinute).value
          )
        }, "\(named.name) minimum_rate_ft_per_min", unit: UnitSpeed.feetPerMinute.symbol,
        because: $0.refusal ?? "The manual gives no rate of climb here.",
        rounding: .down, warns: gradient.nominal != nil && $0.figure != nil)
    }
    if courseDeg != nil {
      fields["minimum_ground_gradient_ft_per_nm"] = figures.encode(
        minimum { groundGradient(at: $0, schedule) },
        "\(named.name) minimum_ground_gradient_ft_per_nm", unit: Self.gradientUnit,
        because: refusal ?? speedRefusal(schedule)
          ?? "The wind leaves no groundspeed along the course.",
        rounding: .down, warns: gradient.nominal != nil)
    }
    return fields
  }

  /// The takeoff climb's minimum gradient, rounded down, ready for `query_terrain`; for an
  /// aircraft without takeoff climb figures, its enroute climb's.
  ///
  /// The gradient is over the ground only when a course is given and the column carries wind;
  /// a regression figure comes with its uncertainty. Nothing is returned where the corridor's
  /// starting point is unknown.
  func terrainComparison(_ schedules: [String: MCP.Value]) -> MCP.Value? {
    let overGround = courseDeg != nil && windsApplied
    let key = overGround ? "minimum_ground_gradient_ft_per_nm" : "minimum_gradient_ft_per_nm"
    guard let terrainStart, let departure = self.schedules.first?.name,
      let gradient = schedules[departure]?.objectValue?[key]?.objectValue,
      let value = gradient["value"]?.number
    else { return nil }
    var fields: [String: MCP.Value] = [
      "schedule": .string(departure), "basis": .string(overGround ? "ground" : "still_air"),
      "starting_point": .string(terrainStart.point),
      "starting_altitude_ft": .double(terrainStart.altitudeFt.rounded()),
      "gradient_ft_per_nm": .double(value)
    ]
    fields["gradient_uncertainty_ft_per_nm"] = gradient["uncertainty"]
    return .object(fields)
  }

  private func figures(at altitude: Double, _ schedule: ClimbSchedule) -> MCP.Value {
    let point = feet(altitude)
    let data = profileLevel(at: altitude)?.climbData(for: schedule)
    var fields: [String: MCP.Value] = [
      "gradient_ft_per_nm": .object(
        FigureEncoder.json(gradient(at: altitude, schedule)) { .double($0.rounded()) })
    ]
    fields["true_airspeed_kt"] = profile.trueAirspeed(at: point, schedule: schedule).nominal.map {
      .double($0.converted(to: .knots).value.rounded())
    }
    fields["rate_ft_per_min"] = data?.rate.value.nominal.map {
      .double($0.converted(to: .feetPerMinute).value.rounded())
    }
    fields["climb_speed_kt"] = data?.speed.value.nominal.map {
      .double($0.converted(to: .knots).value.rounded())
    }
    fields["read_from"] = data?.rate.figure.flatMap { figure in
      figure.value.map { _ in figure.reader == .equation ? "equation" : "table" }
    }
    if courseDeg != nil {
      fields["ground_gradient_ft_per_nm"] = .object(
        FigureEncoder.json(groundGradient(at: altitude, schedule)) { .double($0.rounded()) })
    }
    return .object(fields)
  }

  /// The profile's level at an altitude it was asked for.
  private func profileLevel(at altitude: Double) -> ClimbProfile.Level? {
    profile.levels.min {
      abs($0.altitude.converted(to: .feet).value - altitude)
        < abs($1.altitude.converted(to: .feet).value - altitude)
    }
  }

  /// Why the lowest level without a gradient has none.
  private func gradientRefusal(_ schedule: ClimbSchedule) -> String? {
    profile.levels.lazy.compactMap { $0.climbData(for: schedule)?.gradient }
      .first { $0.value.nominal == nil }
      .flatMap { $0.question?.message ?? $0.figures.lazy.compactMap(\.refusal?.message).first }
  }

  /// Why the lowest level without a climb speed has none.
  private func speedRefusal(_ schedule: ClimbSchedule) -> String? {
    profile.levels.lazy.compactMap { $0.climbData(for: schedule)?.speed }
      .first { $0.value.nominal == nil }
      .flatMap(\.refusal)
  }

  /// The lowest rate of climb of the profile's levels, or the first refusal met on the way up.
  private func minimumRate(_ schedule: ClimbSchedule) -> ReportFigure<UnitSpeed>? {
    let rates = profile.levels.compactMap { $0.climbData(for: schedule)?.rate }
    return rates.first { $0.value.nominal == nil }
      ?? rates.min { rate, other in
        rate.value.nominal.flatMap { rate in other.value.nominal.map { rate < $0 } } ?? false
      }
  }

  /// The still-air gradient at an altitude, in feet per nautical mile.
  private func gradient(at altitude: Double, _ schedule: ClimbSchedule)
    -> AircraftPerformance.Value<Double>
  {
    profile.gradient(at: feet(altitude), schedule: schedule).map { gradient, uncertainty in
      (
        gradient.converted(to: .feetPerNauticalMile).value,
        uncertainty?.converted(to: .feetPerNauticalMile).value
      )
    }
  }

  private func groundGradient(at altitude: Double, _ schedule: ClimbSchedule)
    -> AircraftPerformance.Value<Double>
  {
    let air = gradient(at: altitude, schedule)
    guard let courseDeg, air.nominal != nil else { return air }
    let point = feet(altitude)
    guard let speed = profile.trueAirspeed(at: point, schedule: schedule).nominal,
      let factor = Self.groundGradient(
        air: 1, trueAirspeedKt: speed.converted(to: .knots).value,
        windFromDeg: profile.windDirection(at: point)?.converted(to: .degrees).value ?? 0,
        windSpeedKt: profile.windSpeed(at: point)?.converted(to: .knots).value ?? 0,
        courseDeg: courseDeg)
    else { return .notAvailable }
    return air.map { value, uncertainty in (value * factor, uncertainty.map { $0 * factor }) }
  }

  /// The lowest figure over the climb, with its uncertainty, or the first refusal met on the way
  /// up.
  func minimum(_ figure: (Double) -> AircraftPerformance.Value<Double>)
    -> AircraftPerformance.Value<Double>
  {
    var lowest: AircraftPerformance.Value<Double>?
    for altitude in Array(stride(from: fieldFt, to: topFt, by: Self.samplingStepFt)) + [topFt] {
      let value = figure(altitude)
      guard let nominal = value.nominal else { return value }
      if lowest.flatMap(\.nominal).map({ nominal < $0 }) ?? true { lowest = value }
    }
    return lowest ?? .notAvailable
  }

  /// The ground distance to climb from the field to the top along the course.
  func groundDistance(_ schedule: ClimbSchedule) -> Double? {
    var distance = 0.0
    var altitude = fieldFt
    while altitude < topFt {
      let step = min(Self.samplingStepFt, topFt - altitude)
      guard let low = groundGradient(at: altitude, schedule).nominal,
        let high = groundGradient(at: altitude + step, schedule).nominal, low + high > 0
      else { return nil }
      distance += step / ((low + high) / 2)
      altitude += step
    }
    return distance
  }

  private func feet(_ altitude: Double) -> Measurement<UnitLength> {
    Measurement(value: altitude, unit: .feet)
  }

  private static func tenths(_ value: Double) -> MCP.Value {
    .double((value * 10).rounded() / 10)
  }
}

extension ReportFigure {
  /// Why a figure has no value, or `nil` where the aircraft's data doesn't say.
  fileprivate var refusal: String? {
    question?.message ?? figure?.refusal?.message
  }
}
