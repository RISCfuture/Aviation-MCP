import Foundation
import MCP
import SwiftMETAR
import Testing

@testable import AviationMCP

@Suite
struct `Weather selection and provenance` {
  @Test
  func `prefers aviation fields and keeps modeled values in a separate supplement`() async throws {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let query = WeatherQuery(
      station: "KOAK", latitude: 37.7, longitude: -122.2,
      instant: now, fields: ["temperature_c", "wind_gust_kt", "wind_speed_kt"], sources: nil)
    let service = WeatherService(
      awc: { _ in
        Self.sample(
          provider: "awc", instant: now, values: ["temperature_c": 18, "wind_gust_kt": .null])
      },
      openMeteo: { request in
        #expect(request.fields == ["wind_speed_kt"])
        return Self.sample(
          provider: "open_meteo", instant: now,
          values: ["temperature_c": 20, "wind_gust_kt": 25, "wind_speed_kt": 12])
      })
    let result = try await service.weather(query)
    let weather = try #require(result.results.first?.objectValue)
    let fields = try #require(weather["fields"]?.objectValue)
    #expect(fields["temperature_c"]?.objectValue?["value"] == 18)
    #expect(fields["temperature_c"]?.objectValue?["provider"] == "awc")
    #expect(fields["wind_gust_kt"]?.objectValue?["value"] == .null)
    #expect(fields["wind_speed_kt"] == nil)
    let modeled = try #require(weather["model_supplement"]?.objectValue?["fields"]?.objectValue)
    #expect(modeled.keys.sorted() == ["wind_speed_kt"])
    #expect(modeled["wind_speed_kt"]?.objectValue?["modeled"] == true)
    #expect(result.completeness == "complete")
    let disabled = WeatherService(awc: service.awc, openMeteo: nil)
    var selected = query
    selected.sources = ["open_meteo"]
    let request = selected
    await #expect(throws: MCPError.self) { try await disabled.weather(request) }
  }

  @Test
  func `reports each provider failure when no source covers the request`() async throws {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let query = WeatherQuery(
      station: "KOAK", latitude: 37.7, longitude: -122.2,
      instant: now, fields: ["temperature_c"], sources: nil)
    let retry = now.addingTimeInterval(60)
    let budget = BudgetReport(
      provider: "open_meteo", allowed: false, requestedUnits: 1,
      limits: [.init(period: .minute, limit: 600, remaining: 0, resetsAt: retry.ISO8601Format())],
      retryAt: retry.ISO8601Format(), retrySource: "upstream")
    let unavailable = WeatherService(
      awc: { _ in throw WeatherFailure(provider: "awc", reason: "No reporting station.") },
      openMeteo: { _ in
        throw WeatherFailure(
          provider: "open_meteo", reason: "Provider throttled.", retryAt: retry,
          retrySource: "upstream", rateLimits: budget)
      })
    let failure = try await unavailable.weather(query)
    #expect(failure.completeness == "unavailable")
    #expect(failure.results.isEmpty)
    let errors = try #require(failure.error?.objectValue?["providers"]?.arrayValue)
    #expect(errors.compactMap { $0.objectValue?["provider"]?.stringValue } == ["awc", "open_meteo"])
    #expect(errors.last?.objectValue?["retrySource"] == "upstream")
    #expect(errors.last?.objectValue?["retryAt"] != nil)
    #expect(
      failure.rateLimits?.arrayValue?.first?.objectValue?["retryAt"]
        == .string(retry.ISO8601Format()))
    #expect(try failure.response().isError == true)
  }

  @Test
  func `answers an uncovered time as an empty result rather than an error`() async throws {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let query = WeatherQuery(
      station: "PAWD", latitude: 59.0, longitude: -158.0,
      instant: now, fields: ["temperature_c"], sources: ["awc"])
    let service = WeatherService(
      awc: { _ in
        throw WeatherFailure(
          provider: "awc", reason: "No usable METAR or TAF from PAWD covers the requested time.",
          noCoverage: true)
      },
      openMeteo: { _ in throw WeatherFailure(provider: "open_meteo", reason: "Not consulted.") })
    let result = try await service.weather(query)
    #expect(result.results.isEmpty)
    #expect(result.completeness == "unavailable")
    #expect(result.error == nil)
    #expect(
      result.warnings.first == "awc: No usable METAR or TAF from PAWD covers the requested time.")
    #expect(
      result.warnings.last
        == "No report or forecast covers the requested time. Sources consulted: awc. "
        + "Including open_meteo in sources would give a modeled estimate.")
    #expect(try result.response().isError != true)
  }

  @Test
  func `rejects uncovered model hours and excludes levels below terrain`() throws {
    let data = Data(
      """
      {"elevation":1000,"hourly":{"time":[1700000000],"temperature_2m":[18],
      "wind_speed_10m":[9],"geopotential_height_1000hPa":[100],
      "temperature_1000hPa":[22],"wind_speed_1000hPa":[15],"wind_direction_1000hPa":[280],
      "geopotential_height_850hPa":[1600],"temperature_850hPa":[10],
      "wind_speed_850hPa":[25],"wind_direction_850hPa":[270]}}
      """.utf8)
    let response = try JSONDecoder().decode(OpenMeteoForecast.self, from: data)
    let sample = try response.sample(
      at: Date(timeIntervalSince1970: 1_700_000_050), retrievedAt: .now)
    let levels = try #require(sample.fields["pressure_levels"]?.value.arrayValue)
    #expect(levels.count == 1)
    #expect(levels.first?.objectValue?["pressure_hpa"] == 850)
    #expect(throws: WeatherFailure.self) {
      try response.sample(at: Date(timeIntervalSince1970: 1_700_003_600), retrievedAt: .now)
    }
  }

  @Test
  func `normalizes supplied reports without inventing variable wind headings`() async throws {
    let result = try await WeatherParsing.parse(
      ToolArguments([
        "type": "metar", "reference_date": "2026-10-28T12:00:00Z",
        "report": "KOAK 281153Z VRB03KT 10SM BKN020 18/12 A2992"
      ]))
    let report = try #require(result.results.first?.objectValue)
    let fields = try #require(report["fields"]?.objectValue)
    #expect(fields["wind_direction_true_deg"] == nil)
    #expect(fields["wind_speed_kt"]?.doubleValue == 3)
    #expect(fields["wind_variable"] == true)
    #expect(fields["temperature_c"] == 18)
    #expect(fields["altimeter_inhg"] == 29.92)
    #expect(fields["visibility"]?.objectValue?["statute_miles"] == 10.0)
    #expect(report["observation_time"] == "2026-10-28T11:53:00Z")
  }

  @Test(arguments: [
    // A US station, one the US runs abroad, and stations in Canada and Mexico
    ParsedReport("KOAK 281153Z 24008KT 10SM BKN020 18/12 A2992", clouds: ["BKN020"]),
    ParsedReport("RODN 281155Z 05008KT 7SM -RA OVC045 21/20 A3008 RMK AO2A", clouds: ["OVC045"]),
    ParsedReport("CYYZ 281200Z 12008KT 6SM BR BKN004 13/12 A2944 RMK SC7", clouds: ["BKN004"]),
    ParsedReport("MMMX 281142Z 06003KT 10SM FEW120 16/09 A3021", clouds: ["FEW120"]),
    // Corrected reports as issued and as aviationweather.gov writes them, and unobserved cloud
    ParsedReport("COR EGLL 281150Z AUTO 24012KT 9999 NCD 10/07 Q1022 NOSIG", clouds: ["NCD"]),
    ParsedReport("EGLL 281150Z COR AUTO 24012KT 9999 NCD 10/07 Q1022 NOSIG", clouds: ["NCD"]),
    ParsedReport("NZAA 281200Z AUTO 22007KT 9999 OVC037/// 21/15 Q1018", clouds: ["OVC037///"])
  ])
  func `parses each METAR by its station's standard`(_ expected: ParsedReport) async throws {
    let fields = try await Self.fields(ofMETAR: expected.text)
    for name in ["wind_speed_kt", "visibility", "temperature_c", "altimeter_hpa"] {
      #expect(fields[name] != nil, "\(name)")
    }
    let layers = fields["cloud_layers"]?.arrayValue ?? []
    #expect(layers.compactMap { $0.objectValue?["code"]?.stringValue } == expected.clouds)
  }

  @Test
  func `leaves out what a station could not observe`() async throws {
    let fields = try await Self.fields(
      ofMETAR: "EGLL 281150Z AUTO /////KT //// // ////// 10/07 Q1022")
    #expect(fields["wind_speed_kt"] == nil)
    #expect(fields["visibility"] == nil)
    #expect(fields["temperature_c"] == 10)
  }

  @Test
  func `keeps the probability of temporary forecast changes`() async throws {
    let result = try await WeatherParsing.parse(
      ToolArguments([
        "type": "taf", "reference_date": "2026-10-28T12:00:00Z",
        "report": "TAF EGLL 281100Z 2812/2918 25012KT 9999 FEW020 PROB30 TEMPO 2815/2820 7000 -RADZ"
      ]))
    let groups = try #require(result.results.first?.objectValue?["groups"]?.arrayValue)
    let change = try #require(groups.last?.objectValue)
    #expect(change["type"] == "temporary")
    #expect(change["probability_percent"] == 30)
    #expect(change["fields"]?.objectValue?["cloud_layers"] == nil)
  }

  @Test
  func `rejects unparseable reports as invalid input`() async throws {
    let error = await #expect(throws: ToolInputError.self) {
      try await WeatherParsing.parse(ToolArguments(["type": "metar", "report": "flights to Rome"]))
    }
    #expect(error?.reason.contains("‘flights’") == true)
  }

  @Test
  func `bounds combined TAF fields at the next transition`() async throws {
    let reference = Date(timeIntervalSince1970: 1_793_188_800)
    let taf = try await TAF.from(
      report:
        "TAF KOAK 281130Z 2812/2918 28010KT P6SM SCT020 FM281500 30015KT P6SM BKN025 TEMPO 2816/2818 3SM BR",
      on: reference)
    let instant = try #require(ISO8601DateFormatter().date(from: "2026-10-28T17:00:00Z"))
    let sample = try AviationReports.sample(taf: taf, at: instant, retrievedAt: reference)
    #expect(sample.fields["wind_speed_kt"]?.validUntil.ISO8601Format() == "2026-10-28T18:00:00Z")
    #expect(sample.fields["wind_speed_kt"]?.value.doubleValue == 15)
    #expect(!sample.warnings.isEmpty)
    #expect(throws: WeatherFailure.self) {
      try AviationReports.sample(
        taf: taf, at: instant.addingTimeInterval(48 * 3600), retrievedAt: reference)
    }
  }

  private static func fields(ofMETAR text: String) async throws -> [String: Value] {
    let result = try await WeatherParsing.parse(
      ToolArguments([
        "type": "metar", "reference_date": "2026-10-28T12:00:00Z", "report": .string(text)
      ]))
    return try #require(result.results.first?.objectValue?["fields"]?.objectValue)
  }

  private static func sample(provider: String, instant: Date, values: [String: Value])
    -> WeatherSample
  {
    WeatherSample(
      fields: values.mapValues {
        WeatherField(
          value: $0, provider: provider, product: provider == "awc" ? "METAR" : "forecast",
          modeled: provider == "open_meteo", validFrom: instant,
          validUntil: instant.addingTimeInterval(3600), retrievedAt: instant)
      })
  }
}

struct ParsedReport: Sendable {
  let text: String
  let clouds: [String]

  init(_ text: String, clouds: [String]) {
    self.text = text
    self.clouds = clouds
  }
}
