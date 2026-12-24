import Foundation
import MCP
import Testing

@testable import AviationMCP

@Suite
struct `Weather hazard records` {
  @Test
  func `reads G-AIRMET heights in hundreds of feet, the surface and the freezing level`() throws {
    let icing = try #require(HazardRecords.gairmet(HazardFixture.icing(top: "170")))
    #expect(icing.record["top_ft"]?.doubleValue == 17000)
    #expect(icing.record["base_ft"] == nil)
    #expect(icing.record["base_at_freezing_level"] == true)
    #expect(icing.record["freezing_level_base_ft"]?.doubleValue == 0)
    #expect(icing.record["freezing_level_top_ft"]?.doubleValue == 8000)
    #expect(icing.span == 0...17000)
    #expect(icing.record["valid_time"] == "2026-12-22T03:00:00Z")
    #expect(icing.record["issue_time"] == "2026-12-22T02:45:00Z")
    let level = try #require(HazardRecords.gairmet(HazardFixture.freezingLevel("080")))
    #expect(level.isArea == false)
    #expect(level.record["freezing_level_ft"]?.doubleValue == 8000)
    #expect(level.span == nil)
    #expect(HazardRecords.Height(.string("SFC")) == .feet(0))
    #expect(HazardRecords.Height(.string("FZL")) == .freezingLevel)
  }

  @Test
  func `reads a SIGMET's movement, change and tops given only as above a level`() throws {
    let convective = try #require(
      HazardRecords.sigmet(HazardFixture.sigmet(hazard: "CONV", top: 26000, from: 0, until: 3600)))
    #expect(convective.span == 0...26000)
    #expect(convective.record["movement_toward_true_deg"]?.doubleValue == 80)
    #expect(convective.record["movement_speed_kt"]?.doubleValue == 55)
    #expect(convective.record["basis"] == "observed")
    #expect(convective.record["extends_above_top"] == nil)
    #expect(convective.record["issue_time"] == "2026-12-22T02:55:00Z")

    let international = try #require(HazardRecords.sigmet(HazardFixture.twoAreaSIGMET))
    #expect(international.span == 0...Double.infinity)
    #expect(international.record["top_ft"]?.doubleValue == 52000)
    #expect(international.record["extends_above_top"] == true)
    #expect(international.record["movement_toward_true_deg"]?.doubleValue == 202.5)
    #expect(international.record["intensity_change"] == "intensifying")
    #expect(international.geometry.objectValue?["type"] == "MultiPolygon")

    var stationary = HazardFixture.twoAreaSIGMET
    stationary["dir"] = "-"
    stationary["spd"] = "0"
    let record = try #require(HazardRecords.sigmet(stationary)).record
    #expect(record["movement_speed_kt"]?.doubleValue == 0)
    #expect(record["movement_toward_true_deg"] == nil)
    stationary["coords"] = [["lat": 53.317, "lon": -5.7]]
    let position = try #require(HazardRecords.sigmet(stationary))
    #expect(position.isArea == false)
    #expect(position.geometry == ["type": "Point", "coordinates": [-5.7, 53.317]])
    #expect(
      HazardArea(path: [GeoPoint(latitude: 53.4, longitude: -6)], radiusNM: 25)
        .match(shapes: position.shapes, isArea: false) != nil)
    stationary["coords"] = []
    #expect(HazardRecords.sigmet(stationary) == nil)
  }

  @Test(
    arguments: zip(
      [
        "OCNL VIS BLW 3SM IN WDSPR DS BLW 150. CONDS CONTG BYD 2358Z.", "SEV TURB SFC/FL150=",
        "SEV TURB BLW 150FT="
      ], [15000.0, 15000, 150]))
  func `reads a SIGMET top that AWC leaves in hundreds of feet`(raw: String, top: Double) throws {
    let sigmet = try #require(
      HazardRecords.sigmet(
        HazardFixture.sigmet(hazard: "DS", top: 150, from: 0, until: 14400, raw: raw)))
    #expect(sigmet.record["top_ft"]?.doubleValue == top)
    #expect(sigmet.span == 0...top)
  }

  @Test
  func `reads a SIGMET's level given only as above it as its base`() throws {
    let sigmet = try #require(
      HazardRecords.sigmet(
        HazardFixture.sigmet(
          hazard: "TURB", top: 32000, from: 0, until: 14400,
          raw: "SEV TURB FCST WI S3733 W06816 - S3942 W06516\nABV FL320 STNR NC=")))
    #expect(sigmet.record["base_ft"]?.doubleValue == 32000)
    #expect(sigmet.record["top_ft"] == nil)
    #expect(sigmet.span == 32000...Double.infinity)
  }

  @Test(arguments: [
    CloudReport(sky: "OVC025", awcBase: 0, awcTop: 2500, base: 2500),
    CloudReport(sky: "BKN025-TOPUNKN", awcBase: 0, awcTop: 2500, base: 2500),
    CloudReport(sky: "OVC-TOP043", awcBase: 0, awcTop: 4300, top: 4300),
    CloudReport(sky: "TOPS OVC040", awcBase: 0, awcTop: 4000, top: 4000),
    CloudReport(sky: "OVC045-TOP060", awcBase: 4500, awcTop: 6000, base: 4500, top: 6000),
    CloudReport(sky: "IMC", awcBase: 0, awcTop: 0),
    CloudReport(sky: "OVC025", awcBase: 0, awcTop: 1e30, base: 1e30)
  ])
  func `reads the base and top of a PIREP's clouds`(report: CloudReport) throws {
    var entry = HazardFixture.pirep(
      latitude: 39.6, altitude: 90, icing: nil, observedMinutesAgo: 5)
    entry["clouds"] = [
      ["cover": "OVC", "base": .double(report.awcBase), "top": .double(report.awcTop)]
    ]
    entry["rawOb"] = .string("DEN UA /OV DEN/TM 0240/FL090/TP C208/SK \(report.sky)")
    let record = try #require(HazardRecords.pirep(entry)).record
    let cloud = try #require(record["clouds"]?.arrayValue?.first?.objectValue)
    #expect(cloud["base_ft"]?.doubleValue == report.base)
    #expect(cloud["top_ft"]?.doubleValue == report.top)
  }

  @Test
  func `accepts only a list as a response`() async throws {
    #expect(throws: WeatherFailure.self) {
      try HazardFeed(payload: ["error": "busy"], retrievedAt: .now, rateLimit: nil)
    }
    let hazards = WeatherHazards(
      fetch: { _ in try HazardFeed(payload: ["busy"], retrievedAt: .now, rateLimit: nil) },
      now: { HazardFixture.packageStart })
    let result = try await hazards.search(
      HazardQuery(
        products: ["sigmet"], path: [GeoPoint(latitude: 39.5, longitude: -105.5)],
        instant: HazardFixture.packageStart))
    #expect(result.completeness == "partial")
    #expect(result.warnings == ["1 AWC entries could not be read and are not listed."])
  }

  @Test
  func `asks AWC for the package and PIREPs at a past time`() {
    let past = Date(timeIntervalSince1970: 1_797_866_520)  // 2026-12-21T15:22:00Z
    #expect(
      HazardRequest.gairmet(forecastHour: 6, packageTime: past).parameters
        == ["format": "json", "fore": "6", "date": "2026-12-21T15:00:00Z"])
    #expect(
      HazardRequest.pirep(boundingBox: "39,-106,40,-105", hours: 2, endingAt: past).parameters
        == [
          "format": "json", "bbox": "39,-106,40,-105", "age": "2", "date": "2026-12-21T15:22:00Z"
        ])
  }

  @Test
  func `requires exactly one location and whole PIREP hours`() throws {
    #expect(throws: MCPError.self) { try HazardQuery(arguments: ToolArguments([:])) }
    #expect(throws: MCPError.self) {
      try HazardQuery(
        arguments: ToolArguments(["airport": "KLMO", "latitude": 40, "longitude": -105]))
    }
    #expect(throws: MCPError.self) {
      try HazardQuery(arguments: ToolArguments(["airport": "KLMO", "pirep_hours": 1.5]))
    }
    #expect(throws: MCPError.self) {
      try HazardQuery(arguments: ToolArguments(["airport": "KLMO", "products": ["airmet"]]))
    }
    #expect(throws: MCPError.self) {
      try HazardQuery(
        arguments: ToolArguments(["airport": "KLMO", "time": "2020-01-01T00:00:00Z"]))
    }
    let shuttle = (0..<20).map { Value.array([.int($0.isMultiple(of: 2) ? -179 : 0), 0]) }
    #expect(throws: MCPError.self) {
      try HazardQuery(arguments: ToolArguments(["route": .array(shuttle)]))
    }
    let route = try HazardQuery(
      arguments: ToolArguments([
        "route": [[-111.73, 33.46], [-105.16, 40.16]], "products": ["pirep", "gairmet"]
      ]))
    #expect(route.isRoute)
    #expect(route.path.first == GeoPoint(latitude: 33.46, longitude: -111.73))
    #expect(route.products == ["gairmet", "pirep"])
  }
}

/// A PIREP's sky condition, the heights AWC decodes it to and those it means.
struct CloudReport: Sendable {
  let sky: String
  let awcBase: Double
  let awcTop: Double
  var base: Double?
  var top: Double?
}
