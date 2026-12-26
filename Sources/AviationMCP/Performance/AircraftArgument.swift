import AircraftData
import AircraftPerformance
import Foundation
import MCP

extension AircraftCatalog {
  /// Every aircraft whose data is built into the server. A package is read when first asked for.
  static let bundled: Self = {
    do {
      return try Self(bundles: AircraftData.bundles)
    } catch {
      preconditionFailure("The aircraft data built into the server can't be listed: \(error)")
    }
  }()
}

/// An aircraft as a caller names it.
struct NamedAircraft: Sendable {
  let aircraft: Aircraft
  /// The aircraft as results echo it, in the shape the caller used.
  let description: [String: MCP.Value]
  /// The landing flaps to use when the caller names none; `nil` leaves it to the aircraft's data.
  var defaultLandingFlaps: AxisValue?
}

/// The `aircraft` argument: an object whose `type` names an aircraft of the catalogue, and whose
/// other fields say which of its manuals applies.
enum AircraftArgument {
  static let fieldNames = [
    "type", "configuration", "airframe_model", "serial_number", "model_year", "modifications"
  ]

  private static let mostConfigurationsListed = 12

  /// The aircraft an `aircraft` object names.
  ///
  /// - Throws: `MCPError.invalidParams` for a malformed object, and ``ToolInputError`` for one that
  ///   names something the catalogue doesn't hold, or that fits several configurations.
  static func parse(_ value: MCP.Value?, in catalog: AircraftCatalog) throws -> NamedAircraft {
    guard let fields = value?.objectValue else {
      throw MCPError.invalidParams("aircraft must be an object with a type")
    }
    if let legacy = try LegacyAircraft.parse(fields, in: catalog) { return legacy }
    let arguments = ToolArguments(fields)
    try rejectUnknownFields(fields, accepted: fieldNames)
    let package = try package(arguments, in: catalog)
    let airframe = try airframe(arguments, of: package)
    let configuration = try configuration(arguments, airframe: airframe, of: package)
    return NamedAircraft(
      aircraft: try Aircraft(package: package, configuration: configuration, airframe: airframe),
      description: fields.merging(["configuration": .string(configuration.rawValue)]) { $1 })
  }

  /// The package the `type` field names.
  static func package(_ arguments: ToolArguments, in catalog: AircraftCatalog) throws
    -> PerformancePackage
  {
    let type = AircraftTypeID(
      rawValue: try arguments.string("type", required: true)?.lowercased() ?? "")
    guard catalog.contains(type) else {
      throw ToolInputError(
        reason: "No aircraft type \(type) has performance data. aircraft_catalog lists the types.")
    }
    return try catalog.package(type)
  }

  /// What the fields say of the airframe, refusing a model or modification its data doesn't know.
  static func airframe(_ arguments: ToolArguments, of package: PerformancePackage) throws
    -> Airframe
  {
    let model = try arguments.string("airframe_model")
    if let model { try check([model], among: package.models, as: "airframe_model", of: package) }
    let modifications = try arguments.strings("modifications")
    try check(
      modifications ?? [], among: package.modifications.map(\.id.rawValue), as: "modifications",
      of: package)
    return Airframe(
      model: model, serial: try arguments.string("serial_number"),
      modelYear: try arguments.number("model_year", range: 1_900...2_100).map { Int($0) },
      embodied: modifications.map { Set($0.map(ModificationID.init(rawValue:))) })
  }

  /// The configuration of a package by name.
  static func configuration(named name: String, of package: PerformancePackage) throws
    -> ConfigurationID
  {
    let all = package.configurations.map(\.id)
    guard let configuration = all.first(where: { $0.rawValue == name }) else {
      throw ToolInputError(
        reason: "\(name) is not a configuration of the \(package.title). \(listing(all))")
    }
    return configuration
  }

  static func rejectUnknownFields(_ fields: [String: MCP.Value], accepted: [String]) throws {
    let unknown = Set(fields.keys).subtracting(accepted).sorted()
    guard unknown.isEmpty else {
      throw MCPError.invalidParams(
        "aircraft does not accept \(unknown.joined(separator: ", ")); it accepts "
          + "\(accepted.sorted().joined(separator: ", ")).")
    }
  }

  /// The configuration the fields name, or the only one the airframe may fly.
  private static func configuration(
    _ arguments: ToolArguments, airframe: Airframe, of package: PerformancePackage
  ) throws -> ConfigurationID {
    if let name = try arguments.string("configuration") {
      return try self.configuration(named: name, of: package)
    }
    let candidates = Aircraft.candidates(in: package, for: airframe)
    guard let only = candidates.first else {
      throw ToolInputError(
        reason: "No manual of the \(package.title) covers the airframe described. "
          + listing(package.configurations.map(\.id)))
    }
    guard candidates.count == 1 else {
      throw ToolInputError(
        reason: "The \(package.title) has several manuals with different figures, so aircraft "
          + "needs a configuration. \(listing(candidates))")
    }
    return only
  }

  private static func listing(_ configurations: [ConfigurationID]) -> String {
    let shown = configurations.prefix(mostConfigurationsListed).map(\.rawValue)
    let rest = configurations.count - shown.count
    return "Its configurations are \(shown.joined(separator: ", "))"
      + (rest > 0 ? " and \(rest) more" : "")
      + ". aircraft_catalog describes them."
  }

  private static func check(
    _ names: [String], among known: [String], as field: String, of package: PerformancePackage
  ) throws {
    let unknown = names.filter { !known.contains($0) }
    guard unknown.isEmpty else {
      let accepted = known.isEmpty ? "none" : known.sorted().joined(separator: ", ")
      throw ToolInputError(
        reason: "\(field) \(unknown.joined(separator: ", ")) is not known for the "
          + "\(package.title), which has \(accepted).")
    }
  }
}

/// The aircraft shapes that name an SF50 by `generation` and an SR22 by its installed options.
///
/// These need no look at the catalogue first. Each one stands for a configuration of the
/// aircraft's package, with landing flaps 100 unless the caller says otherwise.
enum LegacyAircraft {
  static let hartzell = "hartzell_propeller"
  static let turbo = "turbonormalized"

  /// SF50 configurations by the names `generation` takes.
  static let generations: KeyValuePairs<String, ConfigurationID> = [
    "g1": "g1", "g2": "g2", "g2_updated_thrust": "g2+", "g2_plus": "g2+", "g3": "g2+"
  ]

  static var generationNames: [String] { generations.map(\.key) }

  private static let landingFlaps: AxisValue = "100"

  /// The aircraft the fields name in one of these shapes, or `nil` for any other shape.
  static func parse(_ fields: [String: MCP.Value], in catalog: AircraftCatalog) throws
    -> NamedAircraft?
  {
    let arguments = ToolArguments(fields)
    switch fields["type"]?.stringValue {
    case "sf50" where fields["generation"] != nil:
      try AircraftArgument.rejectUnknownFields(fields, accepted: ["type", "generation"])
      let name = try arguments.string("generation", required: true) ?? ""
      return try sf50(generation: name, field: "An SF50's generation", in: catalog)
    case "sr22" where fields[hartzell] != nil || fields[turbo] != nil:
      try AircraftArgument.rejectUnknownFields(fields, accepted: ["type", hartzell, turbo])
      return try sr22(arguments, in: catalog)
    default: return nil
    }
  }

  /// The SF50 of a generation.
  ///
  /// - Parameter field: What an error calls the argument that named the generation.
  static func sf50(generation: String, field: String, in catalog: AircraftCatalog) throws
    -> NamedAircraft
  {
    guard let configuration = generations.first(where: { $0.key == generation })?.value else {
      throw ToolInputError(
        reason: "\(field) must be one of \(generationNames.joined(separator: ", ")).")
    }
    return try named(
      "sf50", configuration, ["type": "sf50", "generation": .string(generation)], in: catalog)
  }

  private static func sr22(_ arguments: ToolArguments, in catalog: AircraftCatalog) throws
    -> NamedAircraft
  {
    guard let hasHartzell = try arguments.boolean(hartzell),
      let hasTurbo = try arguments.boolean(turbo)
    else { throw MCPError.invalidParams("An SR22 requires \(hartzell) and \(turbo).") }
    let supplements = (hasHartzell ? ["hartzell"] : []) + (hasTurbo ? ["tornado-alley"] : [])
    return try named(
      "sr22", ConfigurationID(rawValue: (["poh"] + supplements).joined(separator: "+")),
      ["type": "sr22", hartzell: .bool(hasHartzell), turbo: .bool(hasTurbo)], in: catalog)
  }

  private static func named(
    _ type: AircraftTypeID, _ configuration: ConfigurationID, _ description: [String: MCP.Value],
    in catalog: AircraftCatalog
  ) throws -> NamedAircraft {
    NamedAircraft(
      aircraft: try Aircraft(package: catalog.package(type), configuration: configuration),
      description: description.merging(["configuration": .string(configuration.rawValue)]) { $1 },
      defaultLandingFlaps: landingFlaps)
  }
}
