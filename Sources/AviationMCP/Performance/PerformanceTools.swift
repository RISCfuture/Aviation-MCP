import AircraftPerformance
import Foundation
import MCP
import MeasurementKit

/// The performance tools: takeoff, landing, climb profile and takeoff limits, for each aircraft
/// of the catalogue, and the catalogue itself.
///
/// Each calculation resolves its runway from the current NASR cycle and its weather from the
/// weather service, lets the caller override any input, and echoes every input with its origin.
struct PerformanceTools: Sendable {
  private static let runwayLengths: Set<ReportField> = [
    .takeoffRun, .takeoffDistance, .landingRun, .landingDistance
  ]

  let store: AviationStore
  let weather: WeatherService
  var catalog = AircraftCatalog.bundled

  /// Runs one of the performance tools, or one of their SF50 aliases.
  func call(_ tool: ToolDefinition, _ arguments: ToolArguments) async throws -> ToolResult {
    do {
      return try await run(tool, arguments)
    } catch let refusal as Refusal {
      throw ToolInputError(reason: refusal.message)
    }
  }

  private func run(_ tool: ToolDefinition, _ arguments: ToolArguments) async throws -> ToolResult {
    switch tool {
    case .aircraftCatalog: try AircraftCatalogTool(catalog: catalog).call(arguments)
    case .takeoffPerformance: try await takeoff(arguments, through: .current)
    case .landingPerformance: try await landing(arguments, through: .current)
    case .climbProfile: try await climbProfile(arguments, through: .current)
    case .takeoffLimits: try await takeoffLimits(arguments, through: .current)
    case .sf50TakeoffPerformance: try await takeoff(arguments, through: .sf50Alias)
    case .sf50LandingPerformance: try await landing(arguments, through: .sf50Alias)
    case .sf50ClimbProfile: try await climbProfile(arguments, through: .sf50Alias)
    case .sf50TakeoffLimits: try await takeoffLimits(arguments, through: .sf50Alias)
    default: throw MCPError.invalidParams("\(tool.rawValue) is not a performance tool")
    }
  }

  /// Takeoff lengths, climb, speeds and margins.
  func takeoff(_ arguments: ToolArguments, through interface: PerformanceInterface) async throws
    -> ToolResult
  {
    let aircraft = try PerformanceAircraft(arguments, through: interface, in: catalog)
    let choices = try aircraft.takeoffChoices(arguments)
    let weight = try aircraft.weight(
      within: aircraft.limitations.maxTakeoffWeight(choices: choices), operation: "takeoff")
    let obstacle = try arguments.obstacle()
    let contamination = try PerformanceContamination.parse(arguments)
    let loadout = try aircraft.loadout(
      arguments, phase: .takeoff, weight: weight, choices: choices)
    let site = try await site(arguments)
    let runway = try site.runway(arguments, requiring: "available_takeoff_run_ft") {
      $0.takeoffRunFt
    }
    let input = runway.input()
    let weather = try await surfaceWeather(arguments, airport: site.airport, needsTemperature: true)
    let conditions = weather.resolved.conditions(runwayHeadingDeg: runway.headingTrueDeg.value)
    var request = RunwayRequest(conditions: conditions, loadout: loadout, runway: input)
    request.contamination = contamination
    request.obstacle = obstacle
    let report = aircraft.calculator.takeoff(request)
    var figures = FigureEncoder(model: aircraft.model)
    var value = Self.takeoffFigures(report, runway: input, figures: &figures)
    value.merge([
      "aircraft": aircraft.description(choices: report.choices, in: .takeoff).merging(
        aircraft.takeoffEcho(report.choices)),
      "inputs": .object(
        try site.inputs(
          runway: runway, weather: weather.resolved, pressureAltitude: report.pressureAltitude,
          contamination: contamination)),
      "wind_components": PerformanceJSON.windComponents(input, conditions: conditions),
      "disclaimers": .array(
        Self.disclaimers(aircraft, contamination: contamination, notes: report.notes).map(
          MCP.Value.string))
    ]) { $1 }
    value.merge(
      Self.reportFields(
        aircraft, notes: report.notes.filter { !$0.isRefusal }, questions: report.questions,
        unavailable: report.unavailableFields.compactMap { Self.takeoffOutputs[$0] })
    ) { $1 }
    value["obstacle"] = obstacle.map { Self.obstacle($0, report: report) }
    return Self.result(
      [.object(value)], site: site, weather: weather.reported, figures: figures,
      warnings: runway.warnings + weather.resolved.warnings)
  }

  /// Landing speeds, lengths, go-around climb and margins.
  func landing(_ arguments: ToolArguments, through interface: PerformanceInterface) async throws
    -> ToolResult
  {
    let aircraft = try PerformanceAircraft(arguments, through: interface, in: catalog)
    let choices = try aircraft.landingChoices(arguments)
    let weight = try aircraft.weight(
      within: aircraft.limitations.maxLandingWeight(choices: choices), operation: "landing")
    let contamination = try PerformanceContamination.parse(arguments)
    let loadout = try aircraft.loadout(
      arguments, phase: .landing, weight: weight, choices: choices)
    let site = try await site(arguments)
    let runway = try site.runway(arguments, requiring: "available_landing_distance_ft") {
      $0.landingDistanceFt
    }
    let input = runway.input()
    let weather = try await surfaceWeather(arguments, airport: site.airport, needsTemperature: true)
    let conditions = weather.resolved.conditions(runwayHeadingDeg: runway.headingTrueDeg.value)
    var request = RunwayRequest(conditions: conditions, loadout: loadout, runway: input)
    request.contamination = contamination
    request.windGust = weather.resolved.windGustKt.map {
      Measurement(value: $0.value, unit: .knots)
    }
    let report = aircraft.calculator.landing(request)
    var figures = FigureEncoder(model: aircraft.model)
    var value = Self.landingFigures(report, runway: input, figures: &figures)
    value.merge([
      "aircraft": aircraft.description(choices: report.choices, in: .landing).merging(
        try aircraft.landingEcho(report.choices?.selection ?? choices)),
      "inputs": .object(
        try site.inputs(
          runway: runway, weather: weather.resolved, pressureAltitude: report.pressureAltitude,
          contamination: contamination)),
      "wind_components": PerformanceJSON.windComponents(input, conditions: conditions),
      "disclaimers": .array(
        Self.disclaimers(aircraft, contamination: contamination, notes: report.notes).map(
          MCP.Value.string))
    ]) { $1 }
    value.merge(
      Self.reportFields(
        aircraft, notes: report.notes.filter { !$0.isRefusal }, questions: report.questions,
        unavailable: report.unavailableFields.compactMap { Self.landingOutputs[$0] })
    ) { $1 }
    return Self.result(
      [.object(value)], site: site, weather: weather.reported, figures: figures,
      warnings: runway.warnings + weather.resolved.warnings)
  }

  /// The aircraft's disclaimers, and the manuals' qualification of contaminated-runway data when a
  /// run or distance uses it.
  private static func disclaimers(
    _ aircraft: PerformanceAircraft, contamination: Contamination?, notes: [PerformanceNote]
  ) -> [String] {
    let usesUnapprovedData = notes.contains { note in
      guard case .dataNotApproved = note.kind else { return false }
      return note.fields.contains { runwayLengths.contains($0) }
    }
    return aircraft.disclaimers
      + (contamination != nil && usesUnapprovedData
        ? [FigureEncoder.contaminationDisclaimer] : [])
  }

  /// The parts every report has: its notes, open questions and the outputs it leaves out.
  static func reportFields(
    _ aircraft: PerformanceAircraft, notes: [PerformanceNote], questions: [ChoiceQuestion],
    unavailable: [String]
  ) -> [String: MCP.Value] {
    var fields = ["notes": PerformanceJSON.notes(notes)]
    fields["questions"] = PerformanceJSON.questions(questions)
    fields["unavailable_outputs"] = aircraft.unavailable(unavailable)
    return fields
  }
}

// MARK: - Inputs

extension PerformanceTools {

  /// The airport the arguments name, if any, with the NASR cycle it came from, which is the best
  /// published cycle even when it has expired.
  func site(_ arguments: ToolArguments) async throws -> PerformanceSite {
    guard let identifier = try arguments.string("airport") else { return PerformanceSite() }
    let found = try await PeriodicQueries(store: store).search(
      kinds: ["airport"], sources: [], only: [.nasr],
      arguments: ToolArguments(["identifier": .string(identifier), "limit": 10]))
    let records = found.results.compactMap(\.objectValue)
    guard let record = records.first else {
      throw ToolInputError(reason: "No airport \(identifier) is in the published NASR data.")
    }
    guard records.count == 1 else {
      throw ToolInputError(
        reason: "\(identifier) matches several airports: "
          + records.compactMap { $0["id"]?.stringValue }.joined(separator: ", ") + ".")
    }
    return PerformanceSite(
      airport: PerformanceAirport(record), sources: found.sources,
      warnings: found.warnings
        + found.sources.filter { $0.status == "expired" }.map {
          "\($0.source) release \($0.cycle) has expired; its runway data may be out of date."
        })
  }

  /// Surface weather at the airport, fetched only for the fields the caller did not override.
  ///
  /// - Throws: ``WeatherFailure`` when the temperature or wind the calculation needs is neither
  ///   overridden nor available.
  func surfaceWeather(
    _ arguments: ToolArguments, airport: PerformanceAirport?, needsTemperature: Bool
  ) async throws -> (resolved: ResolvedWeather, reported: ReportedWeather) {
    let overrides = try WeatherOverrides(arguments)
    let time = try arguments.instant("time", default: .now) ?? .now
    let reported = try await report(
      overrides.missingSurfaceFields(
        needsTemperature: needsTemperature, hasAirport: airport != nil),
      at: time, airport: airport, required: true)
    return (
      try ResolvedWeather.resolve(
        reported: reported, overrides: overrides, time: time, needsTemperature: needsTemperature),
      reported
    )
  }

  /// The weather service's report of `fields` at the airport.
  ///
  /// - Parameter required: Whether a missing report fails the calculation; otherwise an empty
  ///   report comes back carrying the reason as a warning.
  /// - Throws: ``WeatherFailure`` when a required report is unavailable, naming the overrides
  ///   that would let the calculation proceed without it.
  func report(
    _ fields: [String], at time: Date, airport: PerformanceAirport?, required: Bool
  ) async throws -> ReportedWeather {
    guard !fields.isEmpty else { return ReportedWeather() }
    let overrides = Self.overrideNames(for: fields)
    guard let airport, let position = airport.position else {
      return try unavailable(
        "Weather is looked up only for an airport with a published position; supply "
          + "\(overrides) instead.", required: required)
    }
    let result = try await weather.weather(
      WeatherQuery(
        station: airport.identifier, latitude: position.latitude,
        longitude: position.longitude, instant: time, fields: fields, sources: nil
      ).fieldsOnly())
    guard result.error == nil, !result.results.isEmpty else {
      let reasons = result.warnings.isEmpty ? "" : " (\(result.warnings.joined(separator: " ")))"
      return try unavailable(
        "No report or forecast covers \(airport.identifier) at \(time.ISO8601Format())"
          + "\(reasons). Supply \(overrides) to calculate without it.", required: required)
    }
    return ReportedWeather(result)
  }

  private func unavailable(_ reason: String, required: Bool) throws -> ReportedWeather {
    guard !required else { throw WeatherFailure(provider: "weather", reason: reason) }
    var report = ReportedWeather()
    report.warnings = [reason]
    return report
  }

  private static func overrideNames(for fields: [String]) -> String {
    let names = fields.compactMap { field -> String? in
      switch field {
      case "temperature_c", "altimeter_inhg": field
      case "wind_speed_kt": "wind_direction_true_deg and wind_speed_kt"
      default: nil
      }
    }
    return names.isEmpty ? "temperature_c" : names.joined(separator: ", ")
  }

}

// MARK: - Results

extension PerformanceTools {

  static func result(
    _ results: [MCP.Value], site: PerformanceSite, weather: ReportedWeather,
    figures: FigureEncoder, warnings: [String]
  ) -> ToolResult {
    var seen = Set<String>()
    let sources = (site.sources + weather.sources).filter {
      seen.insert($0.source + "/" + $0.cycle).inserted
    }
    return ToolResult(
      results: results, sources: sources,
      completeness: figures.isPartial
        || ![warnings, site.warnings, weather.warnings].allSatisfy(\.isEmpty)
        ? "partial" : "complete",
      warnings: warnings + figures.allWarnings + site.warnings + weather.warnings,
      rateLimits: weather.rateLimits,
      liveSources: weather.liveSources(for: Array(weather.fields.keys).sorted()))
  }

  private static func obstacle(_ obstacle: Obstacle, report: TakeoffReport) -> MCP.Value {
    var fields: [String: MCP.Value] = [
      "height_ft": .double(obstacle.height.converted(to: .feet).value),
      "distance_from_departure_end_ft": .double(
        obstacle.distanceFromDepartureEnd.converted(to: .feet).value)
    ]
    guard let requirement = report.climbRequirement else {
      fields["requirement"] = "unknown"
      return .object(fields)
    }
    let climb = report.results.takeoffClimbGradient.value.nominal
    fields["cleared"] = .bool(requirement.isMet(by: climb))
    switch requirement {
    case .none: fields["requirement"] = "none"
    case .unclearable: fields["requirement"] = "unclearable"
    case .gradient(let required):
      let requiredFtNM = PerformanceJSON.feetPerNauticalMile(required)
      fields["requirement"] = "gradient"
      fields["required_gradient_ft_per_nm"] = .double(requiredFtNM)
      if let climb {
        fields["margin_ft_per_nm"] = .double(
          PerformanceJSON.feetPerNauticalMile(climb) - requiredFtNM)
      }
    }
    return .object(fields)
  }
}

extension PerformanceNote {
  /// Whether the note only says why a figure is missing, which the figure's own reason says.
  fileprivate var isRefusal: Bool {
    if case .noFigure = kind { true } else { false }
  }
}
