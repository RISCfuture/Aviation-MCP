import AircraftPerformance
import Foundation
import MCP
import Testing

@testable import AviationMCP

@Suite
struct `Aircraft argument and options` {
  @Test(
    arguments: [
      (["type": "sf50", "generation": "g1"], "g1"),
      (["type": "sf50", "generation": "g2_updated_thrust"], "g2+"),
      (["type": "sr22", "hartzell_propeller": false, "turbonormalized": false], "poh"),
      (
        ["type": "sr22", "hartzell_propeller": true, "turbonormalized": true],
        "poh+hartzell+tornado-alley"
      ),
      (["type": "SR22", "configuration": "poh+hartzell"], "poh+hartzell")
    ] as [([String: MCP.Value], ConfigurationID)])
  func `finds the manuals an aircraft object names`(
    _ fields: [String: MCP.Value], _ configuration: ConfigurationID
  ) throws {
    let named = try AircraftArgument.parse(.object(fields), in: .bundled)
    #expect(named.aircraft.configuration == configuration)
    #expect(named.description["configuration"]?.stringValue == configuration.rawValue)
  }

  @Test(
    arguments: [
      "sf50", ["generation": "g1"], ["type": "concorde"], ["type": "sf50", "generation": "g4"],
      ["type": "sf50", "generation": "g1", "turbo": true],
      ["type": "sr22", "hartzell_propeller": true],
      ["type": "sr22", "hartzell_propeller": true, "turbonormalized": "yes"],
      ["type": "sr22", "configuration": "poh+floats"],
      ["type": "sr22", "modifications": ["floats"]],
      ["type": "sr22", "tail_number": "N12345"]
    ] as [MCP.Value])
  func `refuses an aircraft object that names nothing the catalogue holds`(_ value: MCP.Value) {
    #expect(throws: (any Error).self) { try AircraftArgument.parse(value, in: .bundled) }
  }

  @Test
  func `lists the configurations when the airframe fits several`() throws {
    let error = try #require(throws: ToolInputError.self) {
      try AircraftArgument.parse(["type": "sf50"], in: .bundled)
    }
    #expect(error.reason.contains("g1, g2, g2+"))
  }

  @Test
  func `sets the landing flaps and ice from the flaps argument`() throws {
    let legacy = try PerformanceFixtures.aircraft(["type": "sf50", "generation": "g2_plus"])
    func flaps(_ aircraft: PerformanceAircraft, _ setting: String?) throws -> Choices {
      try aircraft.landingChoices(ToolArguments(setting.map { ["flaps": .string($0)] } ?? [:]))
    }
    #expect(try flaps(legacy, nil)[.flaps] == "100")
    let iced = try flaps(legacy, "up_ice")
    #expect(iced[.flaps] == "up" && iced[.airframeIce] != nil)
    #expect(try legacy.landingFlaps(in: iced) == "up_ice")

    let catalogued = try PerformanceFixtures.aircraft(["type": "sf50", "configuration": "g2+"])
    #expect(try flaps(catalogued, nil)[.flaps] == nil)
    let sr22 = try PerformanceFixtures.aircraft(["type": "sr22", "configuration": "poh"])
    for setting in ["50", "100_ice"] {
      #expect(throws: ToolInputError.self) { try flaps(sr22, setting) }
    }
  }

  @Test
  func `takes only options, inputs and policies the aircraft has`() throws {
    let sr22: [String: MCP.Value] = ["type": "sr22", "configuration": "poh"]
    #expect(
      try PerformanceFixtures.aircraft(sr22).takeoffChoices(
        ToolArguments(["air_conditioner": true]))[.airConditioner] == "on")
    #expect(throws: ToolInputError.self) {
      try PerformanceFixtures.aircraft(["type": "sf50", "configuration": "g2+"]).takeoffChoices(
        ToolArguments(["air_conditioner": true]))
    }
    let refused: [[String: MCP.Value]] = [
      ["options": ["afterburner": "on"]], ["options": ["air-conditioner": "turbo"]],
      ["options": ["air-conditioner": ["on", "off"]]]
    ]
    for arguments in refused {
      #expect(throws: ToolInputError.self, "\(arguments)") {
        try PerformanceFixtures.aircraft(sr22, arguments)
      }
    }
    #expect(throws: ToolInputError.self) {
      try PerformanceFixtures.aircraft(
        ["type": "pa30"], ["vref_additive_kt": 5])
    }
    let refusal = try #require(throws: ToolInputError.self) {
      try AdditionalInputs.parse(
        ToolArguments(["additional_inputs": ["weight": 3_000, "cg": 140]]),
        for: PerformanceFixtures.aircraft(sr22).aircraft, phase: .takeoff, choices: [:])
    }
    #expect(refusal.reason.contains("cg, weight"))
  }

  @Test(arguments: [
    ("sf50", "g1", Phase.landing, Axis.landingTechnique),
    ("learjet60", "afm", .landing, .antiIce), ("c172", "172r-rev9", .climb, "category")
  ])
  func `sets apart the options that change only other figures of a report`(
    type: AircraftTypeID, configuration: ConfigurationID, phase: Phase, axis: Axis
  ) throws {
    let aircraft = try Aircraft(
      package: AircraftCatalog.bundled.package(type), configuration: configuration)
    let options = try ReportOptions(for: phase, of: aircraft)
    #expect(options.secondary.map(\.variation.axis).contains(axis))
    #expect(
      Set(options.principal.map(\.variation.axis))
        .isDisjoint(with: options.secondary.map(\.variation.axis)))
  }

  @Test
  func `names the climb schedules and capabilities the older aircraft shapes always had`() throws {
    let sf50 = try PerformanceFixtures.aircraft(["type": "sf50", "generation": "g2_plus"]).aircraft
    #expect(
      try Set(NamedClimbSchedule.schedules(for: sf50, options: [:]).map(\.name)) == [
        "takeoff", "enroute_obstacle", "enroute_obstacle_ice", "enroute", "enroute_ice",
        "enroute_ice_anti_ice"
      ])
    #expect(
      PerformanceCapability.capabilities(of: sf50) == [
        .contamination, .enrouteObstacleClimb, .goAroundClimbGradient, .iceProtection,
        .timeFuelDistanceToClimb, .vref
      ])
    let sr22 = try PerformanceFixtures.aircraft([
      "type": "sr22", "hartzell_propeller": false, "turbonormalized": false
    ]).aircraft
    #expect(
      try NamedClimbSchedule.schedules(for: sr22, options: [:]).map(\.name)
        == ["takeoff", "enroute"])
    #expect(
      PerformanceCapability.capabilities(of: sr22) == [
        .airConditionerCorrection, .balkedLandingClimb, .timeFuelDistanceToClimb, .vref,
        .wetUnpavedCorrection
      ])
  }
}
