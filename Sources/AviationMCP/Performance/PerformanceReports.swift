import AircraftPerformance
import Foundation
import MCP
import MeasurementKit

// MARK: - Takeoff

extension PerformanceTools {
  /// The outputs a takeoff report's fields fill.
  static let takeoffOutputs: [ReportField: String] = [
    .takeoffRun: "takeoff_run_ft", .takeoffDistance: "takeoff_distance_ft",
    .takeoffFieldLength: "takeoff_field_length_ft",
    .accelerateStopDistance: "accelerate_stop_distance_ft",
    .accelerateGoDistance: "accelerate_go_distance_ft",
    .takeoffClimbGradient: "takeoff_climb_gradient_ft_per_nm",
    .takeoffClimbRate: "takeoff_climb_rate_ft_per_min"
  ]

  /// The takeoff figures the aircraft's data defines.
  static func takeoffFigures(
    _ report: TakeoffReport, runway: RunwayInput, figures: inout FigureEncoder
  ) -> [String: MCP.Value] {
    let results = report.results
    var encoder = ReportEncoder(
      outputs: takeoffOutputs, unavailable: report.unavailableFields, notes: report.notes)
    let shorterAvailable = min(runway.availableTakeoffRun, runway.availableTakeoffDistance)
    let hasRun = results.takeoffRun.value.nominal != nil
    encoder.length(
      results.takeoffRun, breakdown: "takeoff_run_breakdown",
      against: ("takeoff_run", runway.availableTakeoffRun), figures: &figures)
    encoder.length(
      results.takeoffDistance, breakdown: "takeoff_distance_breakdown",
      against: (
        "takeoff_distance", hasRun ? runway.availableTakeoffDistance : shorterAvailable
      ), figures: &figures)
    encoder.length(
      results.takeoffFieldLength, breakdown: "takeoff_field_length_breakdown",
      against: ("takeoff_field_length", shorterAvailable), figures: &figures)
    encoder.length(
      results.accelerateStopDistance,
      against: ("accelerate_stop_distance", runway.availableTakeoffRun), figures: &figures)
    encoder.length(results.accelerateGoDistance, figures: &figures)
    encoder.figure(results.takeoffClimbGradient, in: .feetPerNauticalMile, figures: &figures)
    encoder.figure(results.takeoffClimbRate, in: .feetPerMinute, figures: &figures)
    encoder.lists(
      speeds: results.speeds, limitWeights: results.limitWeights,
      otherLengths: results.otherLengths, figures: &figures)
    return encoder.fields
  }
}

extension PerformanceAircraft {
  /// The takeoff settings results echo by the names their arguments have.
  func takeoffEcho(_ choices: ResolvedChoices?) -> [String: MCP.Value] {
    var fields: [String: MCP.Value] = [:]
    fields["flaps"] = choices?.selection[.flaps].map { .string($0.rawValue) }
    fields["air_conditioner"] = choices?.selection[.airConditioner].map {
      .bool($0 != Self.airConditionerOff)
    }
    return fields
  }

  /// The landing settings results echo by the names their arguments have.
  func landingEcho(_ choices: Choices) throws -> [String: MCP.Value] {
    var fields: [String: MCP.Value] = [:]
    fields["flaps"] = try landingFlaps(in: choices).map(MCP.Value.string)
    if aircraft.identities.contains(.landingSpeedVref) {
      fields["vref_additive_kt"] = .double(
        policies.VREFAdditive.converted(to: .knots).value)
    }
    return fields
  }
}

// MARK: - Landing

extension PerformanceTools {
  /// The outputs a landing report's fields fill.
  static let landingOutputs: [ReportField: String] = [
    .Vref: "vref_kt", .approachSpeed: "approach_speed_kt", .landingRun: "landing_run_ft",
    .landingDistance: "landing_distance_ft", .landingFieldLength: "landing_field_length_ft",
    .meetsGoAroundClimbGradient: "meets_go_around_climb_gradient",
    .goAroundClimbGradient: "balked_landing_climb_gradient_ft_per_nm",
    .goAroundClimbRate: "balked_landing_climb_rate_ft_per_min"
  ]

  /// The landing figures the aircraft's data defines.
  static func landingFigures(
    _ report: LandingReport, runway: RunwayInput, figures: inout FigureEncoder
  ) -> [String: MCP.Value] {
    let results = report.results
    var encoder = ReportEncoder(
      outputs: landingOutputs, unavailable: report.unavailableFields, notes: report.notes)
    let available = runway.availableLandingDistance
    encoder.figure(results.Vref, in: .knots, figures: &figures)
    encoder.figure(results.approachSpeed, in: .knots, figures: &figures)
    encoder.length(results.landingRun, breakdown: "landing_run_breakdown", figures: &figures)
    encoder.length(
      results.landingDistance, breakdown: "landing_distance_breakdown",
      against: ("landing_distance", available), figures: &figures)
    encoder.length(
      results.landingFieldLength, breakdown: "landing_field_length_breakdown",
      against: ("landing_field_length", available), figures: &figures)
    encoder.answer(results.meetsGoAroundClimbGradient, figures: &figures)
    encoder.figure(results.goAroundClimbGradient, in: .feetPerNauticalMile, figures: &figures)
    encoder.figure(results.goAroundClimbRate, in: .feetPerMinute, figures: &figures)
    encoder.lists(
      speeds: results.speeds, limitWeights: results.limitWeights,
      otherLengths: results.otherLengths, figures: &figures)
    return encoder.fields
  }
}

// MARK: - Encoding

/// Gathers a report's figures under their output names, leaving out those the aircraft's data
/// doesn't define.
private struct ReportEncoder {
  let outputs: [ReportField: String]
  let unavailable: [ReportField]
  let notes: [PerformanceNote]
  private var values: [String: MCP.Value] = [:]
  private var margins: [String: MCP.Value] = [:]

  var fields: [String: MCP.Value] {
    margins.isEmpty ? values : values.merging(["runway_margins": .object(margins)]) { $1 }
  }

  init(outputs: [ReportField: String], unavailable: [ReportField], notes: [PerformanceNote]) {
    self.outputs = outputs
    self.unavailable = unavailable
    self.notes = notes
  }

  mutating func figure<UnitType: Dimension>(
    _ figure: ReportFigure<UnitType>, in unit: UnitType, figures: inout FigureEncoder
  ) {
    guard let name = name(of: figure.field) else { return }
    values[name] = figures.encode(figure, name, in: unit, notes: notes)
  }

  mutating func answer(_ answer: ReportAnswer, figures: inout FigureEncoder) {
    guard let name = name(of: answer.field) else { return }
    values[name] = figures.encode(answer, name, notes: notes)
  }

  /// A length in feet, with its breakdown and its margin against what the runway has available.
  mutating func length(
    _ length: ReportFigure<UnitLength>, breakdown: String? = nil,
    against available: (name: String, length: Measurement<UnitLength>)? = nil,
    figures: inout FigureEncoder
  ) {
    guard name(of: length.field) != nil else { return }
    figure(length, in: .feet, figures: &figures)
    if let breakdown { values[breakdown] = PerformanceJSON.breakdown(length) }
    if let available {
      margins[available.name] = PerformanceJSON.margin(
        required: length, available: available.length)
    }
  }

  /// The speeds, limit weights and lengths an aircraft gives under names of its own.
  mutating func lists(
    speeds: [ReportFigure<UnitSpeed>], limitWeights: [LimitWeight],
    otherLengths: [ReportFigure<UnitLength>], figures: inout FigureEncoder
  ) {
    values["speeds"] = list(speeds.map { named($0, of: "speeds", in: .knots, figures: &figures) })
    values["other_lengths"] = list(
      otherLengths.map { named($0, of: "other_lengths", in: .feet, figures: &figures) })
    values["limit_weights"] = list(limitWeights.map { limitWeight($0, figures: &figures) })
  }

  private func name(of field: ReportField) -> String? {
    unavailable.contains(field) ? nil : outputs[field]
  }

  private func list(_ entries: [[String: MCP.Value]]) -> MCP.Value? {
    entries.isEmpty ? nil : .array(entries.map(MCP.Value.object))
  }

  private func limitWeight(_ weight: LimitWeight, figures: inout FigureEncoder)
    -> [String: MCP.Value]
  {
    let fields =
      weight.standing == .noLimit
      ? ["name": .string(name(of: weight.figure.identity))]
      : named(
        weight.figure, of: "limit_weights", in: .pounds, rounding: .down, figures: &figures)
    return fields.merging(["standing": standing(weight.standing)]) { $1 }
  }

  private func named<UnitType: Dimension>(
    _ figure: ReportFigure<UnitType>, of list: String, in unit: UnitType,
    rounding: FigureEncoder.Rounding = .toNearest, figures: inout FigureEncoder
  ) -> [String: MCP.Value] {
    let name = name(of: figure.identity)
    let encoded = figures.encode(
      figure, "\(list) \(name)", in: unit, notes: notes, rounding: rounding)
    var fields = encoded.objectValue ?? [:]
    fields["name"] = .string(name)
    fields["measured_as"] = airspeed(figure.figure?.unit).map(MCP.Value.string)
    return fields
  }

  private func name(of identity: Identity) -> String { identity.quantity ?? identity.rawValue }

  private func airspeed(_ unit: PackageUnit?) -> String? {
    switch unit?.airspeed {
    case .indicated: "indicated"
    case .calibrated: "calibrated"
    case .true: "true"
    case .unstated, nil: nil
    }
  }

  private func standing(_ standing: LimitWeight.Standing) -> MCP.Value {
    switch standing {
    case .limits: "limits"
    case .noLimit: "no_limit"
    case .unavailable: "unavailable"
    }
  }
}
