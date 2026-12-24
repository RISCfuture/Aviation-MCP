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

  @Test
  func `reports a time before the package's first snapshot as partial`() async throws {
    let hazards = WeatherHazards(
      fetch: { _ in HazardFixture.feed([HazardFixture.icing(top: "170")]) },
      now: { HazardFixture.packageStart.addingTimeInterval(-600) })
    let result = try await hazards.search(
      HazardQuery(
        products: ["gairmet"], path: [GeoPoint(latitude: 39.5, longitude: -105.5)],
        instant: HazardFixture.packageStart.addingTimeInterval(-600)))
    #expect(result.results.count == 1)
    #expect(result.completeness == "partial")
    #expect(result.warnings.contains { $0.hasPrefix("The requested time precedes") })
  }

  @Test(
    arguments: [
      ("gairmet", [GeoPoint(latitude: 51.5, longitude: -0.5)], true),
      ("pirep", [GeoPoint(latitude: 51.5, longitude: -0.5)], false),
      // Passes over the eastern United States between ends that lie outside it.
      (
        "gairmet",
        [GeoPoint(latitude: 51.5, longitude: -0.5), GeoPoint(latitude: 19.4, longitude: -99.1)],
        false
      )
    ])
  func `warns of an area without G-AIRMETs only when they are asked for`(
    product: String, path: [GeoPoint], warns: Bool
  ) async throws {
    let hazards = WeatherHazards(
      fetch: { _ in HazardFixture.feed([]) }, now: { HazardFixture.packageStart })
    let result = try await hazards.search(
      HazardQuery(products: [product], path: path, instant: HazardFixture.packageStart))
    #expect(result.warnings.contains { $0.hasPrefix("G-AIRMETs cover only") } == warns)
  }

  @Test(arguments: zip([[0], [3], [0, 3, 6, 9, 12]], [1, 1, 0]))
  func `reports missing G-AIRMET snapshots as partial`(missing: [Int], listed: Int) async throws {
    let hazards = WeatherHazards(
      fetch: { request in
        guard case .gairmet(let hour, _) = request, !missing.contains(hour) else {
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
    #expect(result.results.count == listed)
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
    #expect(await requests.all == [.sigmet(date: past), .sigmet(date: nil)])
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
struct `Weather hazard search failures` {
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
  func `fails when the airport lookup fails, and not as a bad argument`() async throws {
    var service = WeatherService(awc: nil, openMeteo: nil)
    service.hazardFeed = { _ in HazardFixture.feed([]) }
    service.locate = { _ in throw StorageError.databaseUnsettled }
    let failing = service
    await #expect(throws: StorageError.self) {
      try await failing.hazards(ToolArguments(["airport": "KLMO"]))
    }
    service.locate = { $0.unlocated("KLMO has no published position; supply coordinates.") }
    let unlocated = service
    await #expect(throws: ToolInputError.self) {
      try await unlocated.hazards(ToolArguments(["airport": "KLMO"]))
    }
  }

  @Test
  func `asks for every product at once and keeps the answers that beat the limit`() async throws {
    let requests = Requests()
    var hazards = WeatherHazards(
      fetch: { request in
        await requests.append(request)
        if case .pirep = request { try await Task.sleep(for: .seconds(60)) }
        // The others answer only once all three requests are under way.
        while await requests.all.count < 3 { try await Task.sleep(for: .milliseconds(1)) }
        guard case .sigmet = request else {
          return HazardFixture.feed([HazardFixture.icing(top: "170")])
        }
        return HazardFixture.feed([
          HazardFixture.sigmet(hazard: "CONV", top: 26000, from: 0, until: 3600)
        ])
      }, now: { HazardFixture.packageStart })
    hazards.productLimit = .seconds(1)
    let result = try await hazards.search(
      HazardQuery(
        path: [GeoPoint(latitude: 39.5, longitude: -105.5)], instant: HazardFixture.packageStart))
    #expect(
      result.results.map { $0.objectValue?["record_kind"] } == ["g_airmet", "sigmet"])
    #expect(result.liveSources.map(\.product) == ["gairmet", "sigmet"])
    #expect(result.completeness == "partial")
    #expect(result.warnings.contains("awc pirep: The product took too long to answer."))
  }
}

private actor Requests {
  private(set) var all: [HazardRequest] = []
  func append(_ request: HazardRequest) { all.append(request) }
}
