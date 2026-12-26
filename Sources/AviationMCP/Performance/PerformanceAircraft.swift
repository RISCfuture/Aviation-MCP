import AircraftPerformance
import Foundation
import MCP
import MeasurementKit

/// Which tool a performance calculation was called through.
///
/// The `sf50_*` tools are deprecated aliases of the aircraft-neutral tools, kept until the clients
/// built against them have moved, and then to be removed. They take `aircraft_generation` in place
/// of the `aircraft` object and leave the multi-aircraft fields out of their results.
enum PerformanceInterface: Sendable {
  case current
  case sf50Alias

  /// The weights an SF50 alias accepts.
  static let sf50AliasWeightRangeLb = 3_000.0...7_000.0
}

/// How the figures are read from an aircraft's data.
enum PerformanceModel: String, CaseIterable, Sendable {
  /// Interpolates the manual's tables.
  case tabular
  /// Reads fitted equations, which extrapolate beyond the tables.
  case regression

  var reader: TableReaderPreference {
    switch self {
    case .tabular: .lookup
    case .regression: .preferEquation
    }
  }
}

/// The aircraft a calculation is for: its manuals, its weight, and what the caller chose.
struct PerformanceAircraft: Sendable {
  /// The weights the `weight_lb` arguments accept, wide enough for every aircraft; each
  /// calculation then holds the weight to its aircraft's structural maximum.
  static let weightRangeLb = 500.0...100_000.0

  /// The altitudes a climb's top may have, wide enough for every aircraft.
  static let topAltitudeRangeFt = 0.0...60_000.0

  let aircraft: Aircraft
  let interface: PerformanceInterface
  let weight: Measurement<UnitMass>?
  let model: PerformanceModel
  let policies: PerformancePolicies
  /// The values the `options` argument chose.
  let options: Choices
  private let named: NamedAircraft

  var limitations: AircraftLimitations { aircraft.limitations }
  var title: String { aircraft.title }
  var calculator: PerformanceCalculator {
    PerformanceCalculator(aircraft: aircraft, policies: policies, reader: model.reader)
  }

  /// The weights the `weight_lb` arguments accept.
  var weightRangeLb: ClosedRange<Double> { Self.weightRangeLb(through: interface) }

  init(
    _ arguments: ToolArguments, through interface: PerformanceInterface,
    in catalog: AircraftCatalog, requiringWeight: Bool = true
  ) throws {
    self.interface = interface
    named = try Self.named(arguments, through: interface, in: catalog)
    aircraft = named.aircraft
    options = try OptionsArgument.parse(arguments, for: aircraft)
    weight = try arguments.number("weight_lb", range: Self.weightRangeLb(through: interface)).map {
      Measurement(value: $0, unit: .pounds)
    }
    if requiringWeight, weight == nil {
      throw MCPError.invalidParams("weight_lb is required")
    }
    guard
      let model = PerformanceModel(
        rawValue: try arguments.string("model") ?? PerformanceModel.tabular.rawValue)
    else { throw ToolInputError(reason: "model must be tabular or regression.") }
    self.model = model
    let safetyFactor = try arguments.number("safety_factor", default: 1, range: 1...3) ?? 1
    let additive = try arguments.number("vref_additive_kt", default: 0, range: 0...20) ?? 0
    policies = PerformancePolicies(
      safetyFactorDry: safetyFactor, safetyFactorContaminated: safetyFactor,
      VREFAdditive: Measurement(value: additive, unit: .knots))
    guard additive == 0 || aircraft.identities.contains(.landingSpeedVref) else {
      throw ToolInputError(
        reason: "vref_additive_kt does not apply to the \(title): its data has no Vref.")
    }
  }

  private static func weightRangeLb(through interface: PerformanceInterface)
    -> ClosedRange<Double>
  {
    switch interface {
    case .current: weightRangeLb
    case .sf50Alias: PerformanceInterface.sf50AliasWeightRangeLb
    }
  }

  /// The aircraft the `aircraft` object names, or the SF50 that `aircraft_generation` names.
  private static func named(
    _ arguments: ToolArguments, through interface: PerformanceInterface,
    in catalog: AircraftCatalog
  ) throws -> NamedAircraft {
    switch interface {
    case .current: try AircraftArgument.parse(arguments.values["aircraft"], in: catalog)
    case .sf50Alias:
      try LegacyAircraft.sf50(
        generation: arguments.string("aircraft_generation", required: true) ?? "",
        field: "aircraft_generation", in: catalog)
    }
  }

  /// The weight, refused when it exceeds the structural maximum for the operation.
  func weight(within maximum: Measurement<UnitMass>?, operation: String) throws
    -> Measurement<UnitMass>
  {
    guard let weight else { throw MCPError.invalidParams("weight_lb is required") }
    if let maximum, weight > maximum {
      throw ToolInputError(
        reason: "weight_lb exceeds the \(title) maximum \(operation) weight of "
          + "\(Int(maximum.converted(to: .pounds).value)) lb.")
    }
    return weight
  }

  /// The altitude a climb ends at, refused above the aircraft's maximum operating altitude.
  func climbTopFt(_ arguments: ToolArguments) throws -> Double {
    let altitudeFt =
      try arguments.number("top_altitude_ft", range: Self.topAltitudeRangeFt) ?? 0
    let ceilingFt = limitations.maxEnrouteAltitude(choices: options)?.converted(to: .feet).value
    if interface == .current, let ceilingFt, altitudeFt > ceilingFt {
      throw ToolInputError(
        reason: "top_altitude_ft is above the \(title) maximum operating altitude of "
          + "\(Int(ceilingFt)) ft.")
    }
    return altitudeFt
  }
}

// MARK: - Choices and inputs

extension PerformanceAircraft {
  static let airConditionerOff: AxisValue = "off"
  private static let airConditionerOn: AxisValue = "on"
  private static let iceSuffix = "_ice"

  /// What the aircraft carries and the values chosen for a phase.
  func loadout(
    _ arguments: ToolArguments, phase: Phase, weight: Measurement<UnitMass>, choices: Choices
  ) throws -> Loadout {
    Loadout(
      weight: weight, choices: choices,
      additionalInputs: try AdditionalInputs.parse(
        arguments, for: aircraft, phase: phase, choices: choices))
  }

  /// The options chosen for a takeoff, with the air conditioner the `air_conditioner` argument
  /// turns on.
  func takeoffChoices(_ arguments: ToolArguments) throws -> Choices {
    guard try arguments.boolean("air_conditioner") == true else { return options }
    let offered = try axis(.airConditioner, for: .takeoff)?.availableValues ?? []
    guard offered.contains(Self.airConditionerOn) else {
      throw ToolInputError(
        reason: "air_conditioner does not apply to the \(title): its manuals have no takeoff "
          + "figures with it on.")
    }
    return options.merging([.airConditioner: ChosenValues(Self.airConditionerOn)])
  }

  /// The options chosen for a landing, with the flaps the `flaps` argument names.
  ///
  /// `flaps` sets the landing flaps where the aircraft tells them from the takeoff flaps. A setting
  /// that ends in `_ice` is that setting with ice on the airframe.
  func landingChoices(_ arguments: ToolArguments) throws -> Choices {
    let argument = try arguments.string("flaps")
    guard let axis = try axis(.landingFlaps, for: .landing) ?? axis(.flaps, for: .landing) else {
      guard argument == nil else {
        throw ToolInputError(
          reason: "flaps does not apply to the \(title): its landing figures don't depend on them.")
      }
      return options
    }
    let chosen = options[axis.variation.axis]
    guard let name = argument ?? (chosen == nil ? named.defaultLandingFlaps?.rawValue : nil) else {
      return options
    }
    let isIced = name.hasSuffix(Self.iceSuffix)
    let setting = AxisValue(
      rawValue: isIced ? String(name.dropLast(Self.iceSuffix.count)) : name)
    guard axis.availableValues.contains(setting) else {
      throw try unknownFlaps(axis)
    }
    let flaps = options.merging(Choices([axis.variation.axis: ChosenValues(setting)]))
    guard isIced else { return flaps }
    guard let ice = try airframeIce(for: .landing) else { throw try unknownFlaps(axis) }
    return flaps.merging([.airframeIce: ChosenValues(ice)])
  }

  /// The flaps of a landing's settled choices, as the `flaps` argument names them.
  func landingFlaps(in choices: Choices) throws -> String? {
    guard let setting = choices[.landingFlaps] ?? choices[.flaps] else { return nil }
    let isIced = try choices[.airframeIce].map { try $0 == airframeIce(for: .landing) } ?? false
    return setting.rawValue + (isIced ? Self.iceSuffix : "")
  }

  /// The value for ice on the airframe, where a phase has figures for exactly one kind of it.
  private func airframeIce(for phase: Phase) throws -> AxisValue? {
    guard let axis = try axis(.airframeIce, for: phase) else { return nil }
    let iced = axis.availableValues.filter { $0 != axis.variation.baseline }
    return iced.count == 1 ? iced[0] : nil
  }

  private func axis(_ axis: Axis, for phase: Phase) throws -> AxisOptions? {
    try aircraft.options(for: phase, given: options).first { $0.variation.axis == axis }
  }

  private func unknownFlaps(_ axis: AxisOptions) throws -> ToolInputError {
    let plain = axis.availableValues.map(\.rawValue)
    let iced = try airframeIce(for: .landing) == nil ? [] : plain.map { $0 + Self.iceSuffix }
    return ToolInputError(
      reason: "The \(title) manuals give landing figures for flaps "
        + "\((plain + iced).joined(separator: ", ")).")
  }
}

extension AxisOptions {
  /// The values the aircraft has figures for.
  var availableValues: [AxisValue] {
    options.filter { $0.availability == .available }.map(\.value)
  }
}

// MARK: - Results

extension PerformanceAircraft {
  /// The aircraft as results echo it, with the manuals its figures come from and the options they
  /// were calculated with.
  ///
  /// - Parameters:
  ///   - choices: What the options settled on, including those the data chose itself.
  ///   - phase: The phase whose options to echo.
  ///   - includingSafetyFactor: Whether to echo the safety factor, which does not apply to a climb
  ///     profile.
  func description(
    choices: ResolvedChoices? = nil, in phase: Phase? = nil, includingSafetyFactor: Bool = true
  ) -> MCP.Value {
    var fields =
      interface == .sf50Alias
      ? ["generation": named.description["generation"] ?? .null] : named.description
    fields["model"] = .string(model.rawValue)
    if includingSafetyFactor { fields["safety_factor"] = .double(policies.safetyFactorDry) }
    fields["weight_lb"] = weight.map { .double($0.converted(to: .pounds).value) }
    guard interface == .current else { return .object(fields) }
    fields.merge([
      "title": .string(title),
      "capabilities": .array(
        PerformanceCapability.capabilities(of: aircraft).map { .string($0.rawValue) }),
      "documents": .array(aircraft.documents.map(PerformanceJSON.document))
    ]) { $1 }
    if let choices, let phase {
      let axes = (try? aircraft.options(for: phase, given: options).map(\.variation.axis)) ?? []
      fields["options"] = PerformanceJSON.options(choices, on: Set(axes))
    }
    return .object(fields)
  }

  /// The planning disclaimer and the guidance that goes with the aircraft's manuals.
  var disclaimers: [String] {
    guard interface == .current else { return [FigureEncoder.disclaimer] }
    return [FigureEncoder.disclaimer]
      + aircraft.disclaimers.compactMap { note in
        note.text.map { text in
          "\(note.subject.prefix(1).uppercased())\(note.subject.dropFirst()): \(text)"
            + (note.sources.isEmpty ? "" : " Sources: \(note.sources.joined(separator: "; ")).")
        }
      }
  }

  /// The outputs a result leaves out because the aircraft's data doesn't define them, or `nil` when
  /// it leaves none out or answers through an SF50 alias.
  func unavailable(_ outputs: [String]) -> MCP.Value? {
    guard interface == .current, !outputs.isEmpty else { return nil }
    return .array(
      outputs.map {
        .object([
          "output": .string($0), "reason": .string("The \(title) data has no such figure.")
        ])
      })
  }
}
