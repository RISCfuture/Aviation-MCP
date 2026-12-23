import Foundation
import MCP
import Testing

@testable import AviationMCP

@Suite
struct `Weather hazard search` {
  @Test
  func `lists both snapshots around the time and filters icing by altitude`() async throws {
    let requests = Requests()
    let hazards = WeatherHazards(
      fetch: { request in
        await requests.append(request)
        guard case .gairmet(let hour, _) = request else { return HazardFixture.feed([]) }
        return HazardFixture.feed([
          HazardFixture.icing(top: "170", hour: hour),
          HazardFixture.icing(top: "060", hour: hour, tag: "2C"),
          HazardFixture.freezingLevel("080", hour: hour)
        ])
      }, now: { HazardFixture.packageStart })
    let query = HazardQuery(
      products: ["gairmet"],
      path: [GeoPoint(latitude: 39.5, longitude: -105.5)], radiusNM: 10,
      instant: HazardFixture.packageStart.addingTimeInterval(5400), altitudeFT: 9000)
    let result = try await hazards.search(query)
    #expect(
      await requests.all == [
        .gairmet(forecastHour: 0, packageTime: nil), .gairmet(forecastHour: 3, packageTime: nil)
      ])
    let records = result.results.compactMap(\.objectValue)
    #expect(records.filter { $0["hazard"] == "ICE" }.count == 2)
    #expect(records.filter { $0["hazard"] == "FZLVL" }.count == 2)
    #expect(records.allSatisfy { $0["tag"] != "2C" })
    #expect(records.first { $0["hazard"] == "ICE" }?["inside"] == true)
    #expect(result.warnings.contains { $0.contains("between two G-AIRMET snapshots") })
    #expect(result.warnings.contains { $0.hasPrefix("2 entries in the searched area") })
    #expect(result.completeness == "complete")
    #expect(result.liveSources.first?.product == "gairmet")
    #expect(result.liveSources.first?.validUntil == "2026-12-22T15:00:00Z")
  }

  @Test
  func `reports a time past the package's last snapshot as partial`() async throws {
    let hazards = WeatherHazards(
      fetch: { _ in HazardFixture.feed([HazardFixture.icing(top: "170")]) },
      now: { HazardFixture.packageStart })
    let result = try await hazards.search(
      HazardQuery(
        products: ["gairmet"], path: [GeoPoint(latitude: 39.5, longitude: -105.5)],
        instant: HazardFixture.packageStart.addingTimeInterval(13 * 3600)))
    #expect(result.results.isEmpty)
    #expect(result.completeness == "partial")
    #expect(
      result.warnings.contains { $0.contains("No G-AIRMET snapshot covers the requested time") })
  }

  @Test(arguments: [0, 3])
  func `reports a missing G-AIRMET snapshot as partial`(missing: Int) async throws {
    let hazards = WeatherHazards(
      fetch: { request in
        guard case .gairmet(let hour, _) = request, hour != missing else {
          return HazardFixture.feed([])
        }
        return HazardFixture.feed([HazardFixture.icing(top: "170", hour: hour)])
      }, now: { HazardFixture.packageStart })
    let result = try await hazards.search(
      HazardQuery(
        products: ["gairmet"], path: [GeoPoint(latitude: 39.5, longitude: -105.5)],
        instant: HazardFixture.packageStart.addingTimeInterval(5400)))
    #expect(result.completeness == "partial")
    #expect(result.warnings.contains { $0.hasPrefix("AWC returned no G-AIRMET snapshot") })
    #expect(result.results.count == (missing == 0 ? 0 : 1))
  }

  @Test
  func `keeps SIGMETs in effect at the time whose altitudes span the filter`() async throws {
    let hazards = WeatherHazards(
      fetch: { _ in
        HazardFixture.feed([
          HazardFixture.sigmet(hazard: "CONV", top: 26000, from: 0, until: 3600),
          HazardFixture.sigmet(hazard: "TURB", top: 13000, from: 0, until: 14400),
          HazardFixture.sigmet(hazard: "ICE", top: 20000, from: 7200, until: 14400)
        ])
      }, now: { HazardFixture.packageStart })
    let result = try await hazards.search(
      HazardQuery(
        products: ["sigmet"], path: [GeoPoint(latitude: 39.5, longitude: -105.5)],
        instant: HazardFixture.packageStart.addingTimeInterval(1800), altitudeFT: 18000))
    let records = result.results.compactMap(\.objectValue)
    #expect(records.map { $0["hazard"] } == ["CONV"])
    #expect(records.first?["top_ft"]?.doubleValue == 26000)
    #expect(records.first?["valid_until"] == "2026-12-22T04:00:00Z")
  }

  @Test
  func `asks for the SIGMETs of a past time and cautions about a future one`() async throws {
    let requests = Requests()
    let hazards = WeatherHazards(
      fetch: { request in
        await requests.append(request)
        return HazardFixture.feed([])
      }, now: { HazardFixture.packageStart })
    let past = HazardFixture.packageStart.addingTimeInterval(-86400)
    let position = [GeoPoint(latitude: 39.5, longitude: -105.5)]
    let earlier = try await hazards.search(
      HazardQuery(products: ["sigmet"], path: position, instant: past))
    #expect(earlier.warnings.isEmpty)
    #expect(earlier.completeness == "complete")
    let later = try await hazards.search(
      HazardQuery(
        products: ["sigmet"], path: position,
        instant: HazardFixture.packageStart.addingTimeInterval(7200)))
    #expect(later.warnings.contains { $0.hasPrefix("SIGMETs cover only a few hours") })
    #expect(later.completeness == "partial")
    #expect(await requests.all == [.sigmet(at: past), .sigmet(at: nil)])
  }

  @Test
  func `lists the nearest PIREPs near the altitude with layer heights in feet`() async throws {
    let requests = Requests()
    let hazards = WeatherHazards(
      fetch: { request in
        await requests.append(request)
        return HazardFixture.feed([
          HazardFixture.pirep(latitude: 39.6, altitude: 90, icing: "MOD", observedMinutesAgo: 20),
          HazardFixture.pirep(latitude: 39.9, altitude: 100, icing: "LGT", observedMinutesAgo: 10),
          HazardFixture.pirep(latitude: 39.55, altitude: 350, icing: nil, observedMinutesAgo: 5),
          HazardFixture.pirep(
            latitude: 39.7, altitude: 110, icing: nil, observedMinutesAgo: 30, urgent: true)
        ])
      }, now: { HazardFixture.packageStart })
    let result = try await hazards.search(
      HazardQuery(
        products: ["pirep"], path: [GeoPoint(latitude: 39.5, longitude: -105.5)], radiusNM: 30,
        instant: HazardFixture.packageStart, altitudeFT: 9000, pirepLimit: 2))
    guard case .pirep(let box, let hours, let end) = try #require(await requests.all.first) else {
      Issue.record("Expected a PIREP request")
      return
    }
    #expect(box == "39.000,-106.153,40.000,-104.847")
    #expect(hours == 3)
    #expect(end == nil)
    let records = result.results.compactMap(\.objectValue)
    #expect(records.count == 2)
    #expect(records.first?["altitude_ft"]?.doubleValue == 9000)
    let icing = try #require(records.first?["icing"]?.arrayValue?.first?.objectValue)
    #expect(icing["intensity"] == "MOD")
    #expect(icing["base_ft"]?.doubleValue == 8000)
    #expect(icing["top_ft"]?.doubleValue == 11000)
    #expect(records.first?["flight_phase"] == "descent")
    let unknown = try #require(
      HazardRecords.pirep(
        HazardFixture.pirep(latitude: 39.6, altitude: 0, icing: nil, observedMinutesAgo: 1)))
    #expect(unknown.altitudeFT == nil)
    #expect(unknown.record["altitude_ft"] == nil)
    #expect(records.last?["urgent"] == true)
    #expect(result.completeness == "partial")
    #expect(result.warnings.contains { $0.hasPrefix("1 more PIREPs match") })
  }

  @Test(
    arguments: zip([4000.0, 5000, 9500, 14000, 15000], [false, true, true, true, false]))
  func `matches a PIREP with no flight level by its reported layer`(altitude: Double, near: Bool)
    throws
  {
    // The fixture reports icing from 8,000 to 11,000 ft.
    let pirep = try #require(
      HazardRecords.pirep(
        HazardFixture.pirep(latitude: 39.6, altitude: 0, icing: "MOD", observedMinutesAgo: 5)))
    #expect(pirep.altitudeFT == nil)
    #expect(pirep.isNear(altitude, toleranceFT: 3000) == near)
  }

  @Test
  func `answers a future time with the latest PIREPs and says so`() async throws {
    let requests = Requests()
    let hazards = WeatherHazards(
      fetch: { request in
        await requests.append(request)
        return HazardFixture.feed([])
      }, now: { HazardFixture.packageStart })
    let result = try await hazards.search(
      HazardQuery(
        products: ["pirep"], path: [GeoPoint(latitude: 39.5, longitude: -105.5)],
        instant: HazardFixture.packageStart.addingTimeInterval(86400)))
    guard case .pirep(_, _, let end) = try #require(await requests.all.first) else {
      Issue.record("Expected a PIREP request")
      return
    }
    #expect(end == nil)
    #expect(result.warnings.contains { $0.hasPrefix("PIREPs are observations") })
  }

  @Test
  func `keeps the products that answered and fails only when none did`() async throws {
    let partial = WeatherHazards(
      fetch: { request in
        if case .sigmet = request {
          throw WeatherFailure(provider: "awc", reason: "Upstream returned HTTP 502.")
        }
        return HazardFixture.feed([])
      }, now: { HazardFixture.packageStart })
    let query = HazardQuery(
      products: ["sigmet", "pirep"], path: [GeoPoint(latitude: 39.5, longitude: -105.5)],
      instant: HazardFixture.packageStart)
    let answered = try await partial.search(query)
    #expect(answered.error == nil)
    #expect(answered.completeness == "partial")
    #expect(answered.warnings.contains("awc sigmet: Upstream returned HTTP 502."))
    let failing = WeatherHazards(
      fetch: { _ in throw WeatherFailure(provider: "awc", reason: "Upstream returned HTTP 502.") },
      now: { HazardFixture.packageStart })
    let failed = try await failing.search(query)
    #expect(failed.completeness == "unavailable")
    #expect(failed.error?.objectValue?["code"] == "weather_unavailable")
    #expect(try failed.response().isError == true)
  }

  @Test
  func `counts altitude exclusions only within the searched area`() async throws {
    let hazards = WeatherHazards(
      fetch: { _ in
        HazardFixture.feed([
          HazardFixture.pirep(latitude: 39.6, altitude: 350, icing: nil, observedMinutesAgo: 5),
          HazardFixture.pirep(latitude: 45, altitude: 350, icing: nil, observedMinutesAgo: 5)
        ])
      }, now: { HazardFixture.packageStart })
    let result = try await hazards.search(
      HazardQuery(
        products: ["pirep"], path: [GeoPoint(latitude: 39.5, longitude: -105.5)], radiusNM: 30,
        instant: HazardFixture.packageStart, altitudeFT: 9000))
    #expect(result.results.isEmpty)
    #expect(result.warnings.contains { $0.hasPrefix("1 entries in the searched area") })
  }

  @Test(arguments: [399, 400])
  func `reports PIREPs as partial when AWC returns its limit`(count: Int) async throws {
    let distant = HazardFixture.pirep(
      latitude: 45, altitude: 90, icing: nil, observedMinutesAgo: 5)
    let hazards = WeatherHazards(
      fetch: { _ in HazardFixture.feed(Array(repeating: distant, count: count)) },
      now: { HazardFixture.packageStart })
    let result = try await hazards.search(
      HazardQuery(
        products: ["pirep"], path: [GeoPoint(latitude: 39.5, longitude: -105.5)],
        instant: HazardFixture.packageStart))
    let isCapped = count == WeatherHazards.pirepResponseLimit
    #expect(result.completeness == (isCapped ? "partial" : "complete"))
    #expect(result.warnings.contains { $0.hasPrefix("AWC returned its limit") } == isCapped)
  }
}

@Suite
struct `Weather hazard records` {
  @Test
  func `measures positions and routes against areas and lines`() throws {
    let square = [
      GeoPoint(latitude: 39, longitude: -106), GeoPoint(latitude: 39, longitude: -105),
      GeoPoint(latitude: 40, longitude: -105), GeoPoint(latitude: 40, longitude: -106)
    ]
    let inside = HazardArea(path: [GeoPoint(latitude: 39.5, longitude: -105.5)], radiusNM: 0)
    let match = inside.match(polygon: square)
    #expect(match?.inside == true)
    #expect(match?.distanceNM == 0)
    #expect(match?.routeSegmentsNM == nil)

    let east = HazardArea(path: [GeoPoint(latitude: 39.5, longitude: -104.5)], radiusNM: 30)
    let near = try #require(east.match(polygon: square))
    #expect(near.inside == false)
    #expect(abs(near.distanceNM - 23.1) < 0.5)
    #expect(HazardArea(path: east.samples.map(\.point), radiusNM: 20).match(polygon: square) == nil)

    let route = HazardArea(
      path: [GeoPoint(latitude: 39.5, longitude: -107), GeoPoint(latitude: 39.5, longitude: -104)],
      radiusNM: 0)
    let crossing = try #require(route.match(polygon: square))
    #expect(crossing.inside == true)
    let segments = try #require(crossing.routeSegmentsNM)
    #expect(segments.count == 1)
    #expect(abs(segments[0].lowerBound - 46.3) < 1.5)
    #expect(abs(segments[0].upperBound - 92.6) < 1.5)
    let twice = HazardArea(
      path: [
        GeoPoint(latitude: 39.5, longitude: -107), GeoPoint(latitude: 39.5, longitude: -104),
        GeoPoint(latitude: 41, longitude: -104), GeoPoint(latitude: 41, longitude: -107),
        GeoPoint(latitude: 39.7, longitude: -107), GeoPoint(latitude: 39.7, longitude: -105.5)
      ], radiusNM: 0)
    #expect(try #require(twice.match(polygon: square)).routeSegmentsNM?.count == 2)

    let line = [GeoPoint(latitude: 41, longitude: -106), GeoPoint(latitude: 41, longitude: -104)]
    #expect(inside.match(line: line) == nil)
    let lineNearby = HazardArea(path: [GeoPoint(latitude: 40.5, longitude: -105)], radiusNM: 40)
    #expect(abs(try #require(lineNearby.match(line: line)).distanceNM - 30) < 0.5)
  }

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

  @Test(arguments: [
    (-16.5, 179.0, true), (-16.5, -179.0, true), (-11, 171, true), (-16.5, -176, false)
  ])
  func `finds an advisory's areas on either side of the antimeridian`(
    latitude: Double, longitude: Double, inside: Bool
  ) throws {
    let sigmet = try #require(HazardRecords.sigmet(HazardFixture.twoAreaSIGMET))
    let area = HazardArea(
      path: [GeoPoint(latitude: latitude, longitude: longitude)], radiusNM: 100)
    let match = try #require(area.match(shapes: sigmet.shapes, isArea: true))
    #expect(match.inside == inside)
    #expect(inside == (match.distanceNM == 0))
    // The same shape with longitudes kept within 180 degrees.
    let wrapped = sigmet.shapes.map { shape in
      shape.map {
        GeoPoint(
          latitude: $0.latitude, longitude: $0.longitude > 180 ? $0.longitude - 360 : $0.longitude)
      }
    }
    #expect(area.match(shapes: wrapped, isArea: true)?.inside == inside)
  }

  @Test
  func `joins the parts of a route that an advisory's areas affect`() throws {
    let shape = { (west: Double, east: Double) in
      [
        GeoPoint(latitude: 39, longitude: west), GeoPoint(latitude: 39, longitude: east),
        GeoPoint(latitude: 40, longitude: east), GeoPoint(latitude: 40, longitude: west)
      ]
    }
    let route = HazardArea(
      path: [GeoPoint(latitude: 39.5, longitude: -107), GeoPoint(latitude: 39.5, longitude: -100)],
      radiusNM: 0)
    let match = try #require(
      route.match(
        shapes: [shape(-102, -101), shape(-106, -104.5), shape(-105, -104)], isArea: true))
    let segments = try #require(match.routeSegmentsNM)
    #expect(segments.count == 2)
    #expect(abs(segments[0].lowerBound - 46.3) < 3)
    #expect(abs(segments[0].upperBound - 138.9) < 3)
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
    let route = try HazardQuery(
      arguments: ToolArguments([
        "route": [[-111.73, 33.46], [-105.16, 40.16]], "products": ["pirep", "gairmet"]
      ]))
    #expect(route.isRoute)
    #expect(route.path.first == GeoPoint(latitude: 33.46, longitude: -111.73))
    #expect(route.products == ["gairmet", "pirep"])
  }
}

private actor Requests {
  private(set) var all: [HazardRequest] = []
  func append(_ request: HazardRequest) { all.append(request) }
}
