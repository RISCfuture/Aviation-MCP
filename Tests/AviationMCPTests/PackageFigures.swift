import AircraftData
import AircraftPerformance
import Foundation
import MeasurementKit
import Testing

/// The package's figures, rounded and keyed as results give them, for the fixtures' runway and
/// weather built from their raw values, so a tool reading any of them wrongly disagrees.
enum PackageFigures {
  /// The fixture METAR's wind and temperature with the model's altimeter setting.
  private static let reportedConditions = Conditions(
    windDirection: .init(value: 280, unit: .degrees), windSpeed: .init(value: 10, unit: .knots),
    temperature: .init(value: 15, unit: .celsius),
    seaLevelPressure: .init(value: 30.12, unit: .inchesOfMercury))

  /// Runway 28R as the fixture airport publishes it. A shortened takeoff run also shortens the
  /// takeoff distance, as the tools treat an `available_takeoff_run_ft` override.
  static func runway28R(availableTakeoffRunFt: Double? = nil) -> RunwayInput {
    let takeoffRunFt = availableTakeoffRunFt ?? 10_000
    let takeoffDistanceFt = availableTakeoffRunFt ?? 10_500
    return RunwayInput(
      id: "28R", elevation: .init(value: 6, unit: .feet),
      trueHeading: .init(value: 295, unit: .degrees), gradient: 0.001,
      length: .init(value: max(takeoffDistanceFt, 9_000), unit: .feet),
      takeoffRun: .init(value: takeoffRunFt, unit: .feet),
      takeoffDistance: .init(value: takeoffDistanceFt, unit: .feet),
      landingDistance: .init(value: 9_000, unit: .feet), notam: nil,
      airportVariation: .init(value: 0, unit: .degrees))
  }

  /// A G2+ takeoff at 5,800 lb from 28R, and the ground run's correction multipliers.
  static func takeoff() throws -> (figures: [String: Double], runMultipliers: [Double]) {
    let results = try calculator(configuration: "g2+").takeoff(
      RunwayRequest(
        conditions: reportedConditions, loadout: loadout(weightLb: 5_800), runway: runway28R())
    ).results
    return (
      [
        "takeoff_run_ft": try whole(results.takeoffRun.value.nominal, in: .feet),
        "takeoff_distance_ft": try whole(results.takeoffDistance.value.nominal, in: .feet),
        "takeoff_climb_gradient_ft_per_nm": try whole(
          results.takeoffClimbGradient.value.nominal, in: .feetPerNauticalMile)
      ],
      try #require(results.takeoffRun.breakdown).adjustments.compactMap(\.multiplier).map {
        ($0 * 1000).rounded() / 1000
      }
    )
  }

  /// A dry G2+ flaps 100 landing on 28R.
  static func landing(weightLb: Double) throws -> [String: Double] {
    let results = try calculator(configuration: "g2+").landing(
      RunwayRequest(
        conditions: reportedConditions,
        loadout: loadout(weightLb: weightLb, choices: [.flaps: "100"]),
        runway: runway28R())
    ).results
    return [
      "landing_run_ft": try whole(results.landingRun.value.nominal, in: .feet),
      "landing_distance_ft": try whole(results.landingDistance.value.nominal, in: .feet),
      "vref_kt": try whole(results.Vref.value.nominal, in: .knots)
    ]
  }

  /// A G2+ climb profile at 5,800 lb from the field, at the METAR's temperature and the lowest
  /// level's wind, through the fixture forecast's two pressure levels.
  static func forecastClimb() throws -> ClimbProfile {
    func level(
      _ altitude: Measurement<UnitLength>, temperatureC: Double, windFrom: Double, windKt: Double
    )
      -> ClimbLevel
    {
      ClimbLevel(
        altitude: altitude.converted(to: .feet),
        conditions: Conditions(
          windDirection: .init(value: windFrom, unit: .degrees),
          windSpeed: .init(value: windKt, unit: .knots),
          temperature: .init(value: temperatureC, unit: .celsius),
          seaLevelPressure: .init(value: 30.12, unit: .inchesOfMercury)))
    }
    return try calculator(configuration: "g2+").climbProfile(
      ClimbRequest(
        loadout: loadout(weightLb: 5_800), schedules: [ClimbSchedule(phase: .takeoff)],
        levels: [
          level(.init(value: 6, unit: .feet), temperatureC: 15, windFrom: 290, windKt: 20),
          level(.init(value: 780, unit: .meters), temperatureC: 12, windFrom: 290, windKt: 20),
          level(.init(value: 3_100, unit: .meters), temperatureC: -2, windFrom: 270, windKt: 30)
        ]))
  }

  /// The G1 maximum takeoff weight from 5,000 lb up, and what binds it.
  static func maxTakeoffWeight(runway: RunwayInput) throws -> (
    limit: Double, constraint: BindingConstraint?
  ) {
    let search = try calculator(configuration: "g1").maxTakeoffWeight(
      RunwayRequest(
        conditions: reportedConditions, loadout: loadout(weightLb: 5_000), runway: runway))
    return (try whole(search.limit, in: .pounds), search.bindingConstraint)
  }

  /// The G1 maximum takeoff temperature from 28R at a weight, and what binds it.
  static func maxTakeoffTemperature(weightLb: Double, availableTakeoffRunFt: Double) throws -> (
    limit: Double, constraint: BindingConstraint?
  ) {
    let search = try calculator(configuration: "g1").maxTakeoffTemperature(
      RunwayRequest(
        conditions: reportedConditions, loadout: loadout(weightLb: weightLb),
        runway: runway28R(availableTakeoffRunFt: availableTakeoffRunFt)))
    return (try whole(search.limit, in: .celsius), search.bindingConstraint)
  }

  private static func calculator(configuration: ConfigurationID) throws -> PerformanceCalculator {
    let package = try AircraftCatalog(bundles: AircraftData.bundles).package("sf50")
    return PerformanceCalculator(
      aircraft: try Aircraft(package: package, configuration: configuration))
  }

  private static func loadout(weightLb: Double, choices: Choices = [:]) -> Loadout {
    Loadout(weight: .init(value: weightLb, unit: .pounds), choices: choices)
  }

  /// A figure in whole units, failing the test where the package gives none.
  private static func whole<UnitType: Dimension>(
    _ measurement: Measurement<UnitType>?, in unit: UnitType
  ) throws -> Double {
    try #require(measurement).converted(to: unit).value.rounded()
  }
}
