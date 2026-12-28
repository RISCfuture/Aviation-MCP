import AircraftPerformance
import Foundation
import MCP

/// The `aircraft_catalog` tool: which aircraft have performance data, and what each one's
/// calculations need and give.
///
/// Three levels of detail follow from the arguments. Without a type it lists every type; with a
/// type it lists that type's manuals; with a configuration, or an airframe only one configuration
/// fits, it describes that aircraft.
struct AircraftCatalogTool {
  private static let mostConfigurationsListed = 25
  private static let phases: [Phase] = [.takeoff, .climb, .landing]

  let catalog: AircraftCatalog

  func call(_ arguments: ToolArguments) throws -> ToolResult {
    guard arguments.values["type"] != nil else { return try types() }
    let package = try AircraftArgument.package(arguments, in: catalog)
    let airframe = try AircraftArgument.airframe(arguments, of: package)
    if let name = try arguments.string("configuration") {
      let configuration = try AircraftArgument.configuration(named: name, of: package)
      return try aircraft(
        Aircraft(package: package, configuration: configuration, airframe: airframe))
    }
    let candidates = Aircraft.candidates(in: package, for: airframe)
    guard let only = candidates.first, candidates.count == 1 else {
      return try type(package, candidates: candidates)
    }
    return try aircraft(Aircraft(package: package, configuration: only, airframe: airframe))
  }

  private func types() throws -> ToolResult {
    ToolResult(
      results: try catalog.aircraftTypes.map { type in
        let summary = try catalog.summary(of: type)
        return .object([
          "type": .string(type.rawValue), "title": .string(summary.title),
          "configuration_count": .int(summary.configurations.count)
        ])
      })
  }

  private func type(_ package: PerformancePackage, candidates: [ConfigurationID]) throws
    -> ToolResult
  {
    let configurations = package.configurations.filter { candidates.contains($0.id) }
    let shown = configurations.prefix(Self.mostConfigurationsListed)
    let isCut = shown.count < configurations.count
    let value: MCP.Value = .object([
      "type": .string(package.id.rawValue), "title": .string(package.title),
      "airframe_models": .array(package.models.map(MCP.Value.string)),
      "modifications": .array(package.modifications.map(CatalogJSON.modification)),
      "configuration_count": .int(configurations.count),
      "configurations": .array(
        try shown.map { configuration in
          let documents = try Aircraft(package: package, configuration: configuration.id).documents
          return .object([
            "configuration": .string(configuration.id.rawValue),
            "documents": .array(documents.map { .string($0.title) }),
            "applies_to": .array(
              documents.first?.effectivity.map { .string($0.text) } ?? [])
          ])
        })
    ])
    return ToolResult(
      results: [value], completeness: isCut ? "partial" : "complete",
      warnings: isCut
        ? [
          "\(configurations.count) configurations fit; only \(shown.count) are listed. Narrow them "
            + "with airframe_model, serial_number, model_year or modifications."
        ] : [])
  }

  private func aircraft(_ aircraft: Aircraft) throws -> ToolResult {
    let limits = aircraft.limitations.all
    return ToolResult(results: [
      .object([
        "type": .string(aircraft.package.id.rawValue), "title": .string(aircraft.title),
        "configuration": .string(aircraft.configuration.rawValue),
        "documents": .array(aircraft.documents.map(CatalogJSON.document)),
        "capabilities": .array(
          PerformanceCapability.capabilities(of: aircraft).map { .string($0.rawValue) }),
        "phases": .object(
          try Self.phases.reduce(into: [:]) { phases, phase in
            phases[phase.rawValue] = try self.phase(phase, of: aircraft)
          }),
        "climb_schedules": .array(
          try NamedClimbSchedule.schedules(for: aircraft, options: [:]).map {
            .string($0.name)
          }),
        "limits": .array(limits.map(CatalogJSON.limit)),
        "notes": .array(aircraft.disclaimers.map(CatalogJSON.note))
      ])
    ])
  }

  /// The figures a phase has, the options that change them or something else its tool shows, and the
  /// inputs they read.
  private func phase(_ phase: Phase, of aircraft: Aircraft) throws -> MCP.Value? {
    let figures = aircraft.principalIdentities(of: phase)
    guard !figures.isEmpty else { return nil }
    let options = try ReportOptions(for: phase, of: aircraft)
    return .object([
      "figures": .array(figures.map(\.rawValue).sorted().map(MCP.Value.string)),
      "options": .array(options.principal.map(CatalogJSON.option)),
      "options_for_other_figures": .array(options.secondary.map(CatalogJSON.option)),
      "additional_inputs": .array(
        try AdditionalInputs.accepted(by: aircraft, phase: phase).map(CatalogJSON.input))
    ])
  }
}

/// JSON for what an aircraft's package says of its manuals, options and limits.
enum CatalogJSON {
  /// A manual or supplement, with the airframes it covers and the errors found in it.
  static func document(_ document: DocumentInfo) -> MCP.Value {
    var fields: [String: MCP.Value] = [
      "title": .string(document.title),
      "kind": .string(document.kind == .base ? "manual" : "supplement"),
      "part_number": .string(document.partNumber), "revision": .string(document.revision),
      "status": .string(document.status.rawValue)
    ]
    if !document.effectivity.isEmpty {
      fields["applies_to"] = .array(document.effectivity.map { .string($0.text) })
    }
    if !document.errata.isEmpty {
      fields["errata"] = .array(document.errata.map { .string($0.reason) })
    }
    return .object(fields)
  }

  static func modification(_ modification: ModificationInfo) -> MCP.Value {
    .object([
      "id": .string(modification.id.rawValue), "kind": .string(modification.kind),
      "title": .string(modification.title)
    ])
  }

  /// An option, what happens when the caller doesn't choose it, and what each value gives.
  static func option(_ axis: AxisOptions) -> MCP.Value {
    let variation = axis.variation
    var fields: [String: MCP.Value] = [
      "option": .string(variation.axis.rawValue), "kind": .string(variation.kind.rawValue),
      "description": .string(variation.description),
      "values": .array(axis.options.map(value))
    ]
    fields.merge(defaultChoice(axis.defaultChoice)) { $1 }
    if variation.allowsMultiple { fields["allows_multiple"] = true }
    return .object(fields)
  }

  static func input(_ input: InputRequirement) -> MCP.Value {
    var fields: [String: MCP.Value] = [
      "input": .string(input.variable.rawValue), "unit": .string(input.unit.rawValue),
      "required": .bool(input.isRequired)
    ]
    if !input.alternatives.isEmpty {
      fields["or_instead"] = .array(
        input.alternatives.map { .array($0.map(\.rawValue).sorted().map(MCP.Value.string)) })
    }
    fields["only_value"] = input.onlyValue.map { .double($0.value) }
    return .object(fields)
  }

  static func limit(_ limit: OperatingLimit) -> MCP.Value {
    var fields: [String: MCP.Value] = ["name": .string(limit.name)]
    switch limit.value {
    case .number(let number): fields["value"] = .double(number)
    case .identity(let identity): fields["value_from"] = .string(identity.rawValue)
    case .values(let values):
      fields["allowed_values"] = .array(values.map(\.rawValue).sorted().map(MCP.Value.string))
    }
    fields["unit"] = (limit.unit?.rawValue).map(MCP.Value.string)
    if !limit.conditions.valuesByAxis.isEmpty { fields["when"] = choices(limit.conditions) }
    if limit.hasTests { fields["only_under_some_conditions"] = true }
    fields["not_checked_because"] = limit.unenforcedReason.map(MCP.Value.string)
    return .object(fields)
  }

  static func note(_ note: ConfigurationNote) -> MCP.Value {
    var fields: [String: MCP.Value] = [
      "subject": .string(note.subject),
      "sources": .array(note.sources.map(MCP.Value.string))
    ]
    fields["text"] = note.text.map(MCP.Value.string)
    if note.isUnapplied { fields["left_out_of_figures"] = true }
    if !note.conditions.valuesByAxis.isEmpty { fields["when"] = choices(note.conditions) }
    return .object(fields)
  }

  private static func choices(_ choices: Choices) -> MCP.Value {
    .object(
      Dictionary(
        uniqueKeysWithValues: choices.valuesByAxis.map { axis, chosen in
          (axis.rawValue, .array(chosen.values.map(\.rawValue).sorted().map(MCP.Value.string)))
        }))
  }

  private static func value(_ option: AxisOption) -> MCP.Value {
    var fields: [String: MCP.Value] = [
      "value": .string(option.value.rawValue), "label": .string(option.label),
      "has_data": .bool(option.availability == .available)
    ]
    fields["reason"] = reason(option.availability).map(MCP.Value.string)
    if !option.prohibitions.isEmpty {
      fields["prohibited_by"] = .array(option.prohibitions.map { .string($0.name) })
    }
    return .object(fields)
  }

  private static func reason(_ availability: Availability) -> String? {
    switch availability {
    case .available: nil
    case .unsupported(let reason): "The manual permits it but prints no data: \(reason)"
    case .unextracted(let reason): "Its data is not held here: \(reason)"
    case .ineffective(let reason): "This aircraft can't have it: \(reason)"
    case .noData: "No table gives figures for it."
    }
  }

  private static func defaultChoice(_ choice: DefaultChoice) -> [String: MCP.Value] {
    func settled(_ value: AxisValue) -> [String: MCP.Value] { ["default": .string(value.rawValue)] }
    return switch choice {
    case .required: ["required": true]
    case .unset: [:]
    case .equipment(let chosen):
      chosen.only.map(settled)
        ?? ["default": .array(chosen.values.map(\.rawValue).sorted().map(MCP.Value.string))]
    case .embodied(let value), .implied(let value), .baseline(let value),
      .onlyValueWithData(let value):
      settled(value)
    }
  }
}
