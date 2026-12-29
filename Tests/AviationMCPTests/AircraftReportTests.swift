import AircraftPerformance
import Foundation
import MCP
import Synchronization
import Testing

@testable import AviationMCP

extension `Transactional publication` {
  /// A call of each calculation at a weight every aircraft may have, away from any airport.
  private static let calls: [(tool: String, extra: [String: MCP.Value])] = [
    (
      "takeoff_performance",
      runway.merging(["weight_lb": 1_000, "available_takeoff_run_ft": 8_000]) { $1 }
    ),
    (
      "landing_performance",
      runway.merging(["weight_lb": 1_000, "available_landing_distance_ft": 8_000]) { $1 }
    ),
    ("climb_profile", ["weight_lb": 1_000, "top_altitude_ft": 5_000]),
    (
      "takeoff_limits",
      runway.merging(["solve_for": "weight", "available_takeoff_run_ft": 8_000]) { $1 }
    )
  ]
  private static let runway: [String: MCP.Value] = [
    "runway_heading_true_deg": 0, "wind_direction_true_deg": 0, "wind_speed_kt": 0
  ]

  @Test
  func `reports on every aircraft of the catalogue, with a reason for each figure it lacks`()
    async throws
  {
    try await withPerformanceCatalog { catalog in
      let listed = Self.results(try await catalog.call(.init(name: "aircraft_catalog")))
        .compactMap { $0.objectValue?["type"]?.stringValue }
      #expect(listed == AircraftCatalog.bundled.aircraftTypes.map(\.rawValue))
      try await withThrowingTaskGroup { group in
        for type in listed {
          group.addTask { try await Self.checkReports(on: type, from: catalog) }
        }
        try await group.waitForAll()
      }
    }
  }

  @Test
  func `finds a maximum weight that a takeoff accepts for an aircraft whose manual uses kilograms`()
    async throws
  {
    try await withPerformanceCatalog { catalog in
      let configuration = try #require(
        try AircraftCatalog.bundled.package("da40").configurations.first)
      let arguments: [String: MCP.Value] = Self.runway.merging([
        "aircraft": ["type": "da40", "configuration": .string(configuration.id.rawValue)],
        "elevation_ft": 0, "temperature_c": 15, "available_takeoff_run_ft": 15_000
      ]) { $1 }
      let limits = try await catalog.call(
        .init(name: "takeoff_limits", arguments: arguments.merging(["solve_for": "weight"]) { $1 }))
      let limit = try #require(Self.results(limits).first?.objectValue)
      #expect(limit["binding_constraint"] == "structural_limit")
      let weight = try #require(limit["max_takeoff_weight_lb"])
      let takeoff = try await catalog.call(
        .init(
          name: "takeoff_performance", arguments: arguments.merging(["weight_lb": weight]) { $1 }))
      #expect(takeoff.structuredContent?.objectValue?["error"] == nil)
    }
  }

  @Test
  func `compares the takeoff distance with the shorter length when there is no ground run`()
    async throws
  {
    try await withPerformanceCatalog { catalog in
      let result = try await catalog.call(
        .init(
          name: "takeoff_performance",
          arguments: Self.sf50Arguments([
            "surface": "turf", "available_takeoff_run_ft": 4_000,
            "available_takeoff_distance_ft": 9_000
          ])))
      let turf = try #require(Self.results(result).first?.objectValue)
      #expect(turf["takeoff_run_ft"]?.objectValue?["value"] == nil)
      #expect(
        turf["runway_margins"]?.objectValue?["takeoff_distance"]?.objectValue?["available_ft"]
          == 4_000)
    }
  }

  @Test
  func `adds a reported or given gust to the approach speed and not to the landing distance`()
    async throws
  {
    let steady = try await landing()
    let reported = try await landing(weather: PerformanceFixtures.weather(gust: 25))
    let given = try await landing(["wind_gust_kt": 25])
    let steadySpeed = try #require(steady["approach_speed_kt"]?.objectValue?["value"]?.number)
    let gustySpeed = try #require(reported["approach_speed_kt"]?.objectValue?["value"]?.number)
    #expect(gustySpeed > steadySpeed)
    #expect(given["approach_speed_kt"] == reported["approach_speed_kt"])
    #expect(reported["landing_distance_ft"] == steady["landing_distance_ft"])
  }

  private static func sf50Arguments(_ extra: [String: MCP.Value]) -> [String: MCP.Value] {
    [
      "airport": "KOAK", "runway": "28R", "weight_lb": 5_000,
      "aircraft": ["type": "sf50", "generation": "g2_plus"],
      "time": .string(PerformanceFixtures.time.ISO8601Format())
    ].merging(extra) { $1 }
  }

  /// An SF50's landing at KOAK.
  private func landing(
    _ extra: [String: MCP.Value] = [:], weather: WeatherService = PerformanceFixtures.weather()
  ) async throws -> [String: MCP.Value] {
    let result = Mutex<[String: MCP.Value]>([:])
    try await withPerformanceCatalog(weather: weather) { catalog in
      let answer = try await catalog.call(
        .init(
          name: "landing_performance",
          arguments: Self.sf50Arguments(extra)))
      let landing = try #require(Self.results(answer).first?.objectValue)
      result.withLock { $0 = landing }
    }
    return result.withLock(\.self)
  }

  private static func checkReports(on type: String, from catalog: ToolCatalog) async throws {
    let package = try AircraftCatalog.bundled.package(AircraftTypeID(rawValue: type))
    let configuration = try #require(package.configurations.first).id.rawValue
    let aircraft: [String: MCP.Value] = [
      "type": .string(type), "configuration": .string(configuration)
    ]
    let described = try await catalog.call(.init(name: "aircraft_catalog", arguments: aircraft))
    #expect(
      results(described).first?.objectValue?["phases"]?.objectValue?.isEmpty == false, "\(type)")
    for (tool, extra) in calls {
      let arguments: [String: MCP.Value] = [
        "aircraft": .object(aircraft), "elevation_ft": 1_000, "temperature_c": 20,
        "altimeter_inhg": 29.92
      ]
      let result = try await catalog.call(
        .init(name: tool, arguments: arguments.merging(extra) { $1 }))
      #expect(
        result.structuredContent?.objectValue?["error"] == nil,
        "\(type) \(tool): \(result.content)")
      for (name, figure) in figures(results(result).first?.objectValue ?? [:]) {
        #expect(
          figure["value"] != nil || figure["reason"] != nil, "\(type) \(tool) \(name): \(figure)")
      }
    }
  }

  /// The result's figures: the members with both a status and a unit.
  private static func figures(_ result: [String: MCP.Value]) -> [String: [String: MCP.Value]] {
    result.compactMapValues(\.objectValue).filter {
      $0.value["status"] != nil && $0.value["unit"] != nil
    }
  }
}
