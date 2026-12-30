import Foundation
import MCP
import Testing

@testable import AviationMCP

extension `Weather selection and provenance` {
  @Test
  func `gives modeled cloud cover by height only above the ground`() throws {
    let data = Data(
      """
      {"elevation":1000,"hourly":{"time":[1700000000],"freezing_level_height":[3000],
      "geopotential_height_1000hPa":[100],"cloud_cover_1000hPa":[90],
      "geopotential_height_700hPa":[3048],"cloud_cover_700hPa":[60],
      "relative_humidity_700hPa":[85],
      "geopotential_height_500hPa":[5500],"cloud_cover_500hPa":[null]}}
      """.utf8)
    let sample = try JSONDecoder().decode(OpenMeteoForecast.self, from: data).sample(
      at: Date(timeIntervalSince1970: 1_700_000_050), retrievedAt: .now)
    #expect(sample.fields.keys.sorted() == ["freezing_level_ft", "modeled_cloud_levels"])
    #expect(sample.fields["freezing_level_ft"]?.value == 9843.0)
    let cloud = try #require(sample.fields["modeled_cloud_levels"])
    #expect(cloud.modeled)
    #expect(cloud.notes.first?.contains("approximates it from relative humidity") == true)
    #expect(
      cloud.value == [
        [
          "pressure_hpa": 700, "height_ft_msl": 10000.0, "cloud_cover_percent": 60.0,
          "relative_humidity_percent": 85.0
        ]
      ])
  }

  @Test(arguments: [-2240.0, 132.0])
  func `reports a freezing level under the terrain as at or below the ground`(
    height: Double
  ) throws {
    let data = Data(
      """
      {"elevation":132,"hourly":{"time":[1700000000],"freezing_level_height":[\(height)]}}
      """.utf8)
    let sample = try JSONDecoder().decode(OpenMeteoForecast.self, from: data).sample(
      at: Date(timeIntervalSince1970: 1_700_000_050), retrievedAt: .now)
    let level = try #require(sample.fields["freezing_level_ft"])
    #expect(level.value == "at_or_below_ground")
    #expect(level.notes.first?.contains("433 ft MSL") == true)
  }

  @Test
  func `requests cloud and humidity by level only when they are named`() throws {
    let defaults = try WeatherQuery(arguments: ToolArguments(["station": "KOAK"])).fields
    #expect(!defaults.contains("modeled_cloud_levels") && !defaults.contains("freezing_level_ft"))
    #expect(
      !OpenMeteoForecast.variables(for: defaults).contains {
        $0.hasPrefix("cloud_cover") || $0.hasPrefix("relative_humidity")
          || $0 == "freezing_level_height"
      })
    let named = OpenMeteoForecast.variables(for: ["modeled_cloud_levels", "freezing_level_ft"])
    #expect(named.count == 3 * OpenMeteoForecast.pressureLevels.count + 1)
    #expect(named.contains("cloud_cover_700hPa") && named.contains("geopotential_height_700hPa"))
    let both = OpenMeteoForecast.variables(for: ["pressure_levels", "modeled_cloud_levels"])
    #expect(Set(both).count == both.count)
  }

  @Test
  func `tells fields that were not requested from fields that are unavailable`() async throws {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let service = WeatherService(
      awc: { _ in throw WeatherFailure(provider: "awc", reason: "None.", noCoverage: true) },
      openMeteo: { _ in
        Self.sample(provider: "open_meteo", instant: now, values: ["temperature_c": 20])
      })
    func warnings(_ fields: [String], sources: [String]?) async throws -> [String] {
      try await service.weather(
        WeatherQuery(
          station: "KOAK", latitude: 37.7, longitude: -122.2, instant: now, fields: fields,
          sources: sources)
      ).warnings
    }
    let hint =
      "Modeled cloud cover by height was not requested; name modeled_cloud_levels in fields "
      + "to get it from open_meteo."
    let fields = ["temperature_c", "wind_gust_kt", "visibility", "cloud_layers"]
    let all = try await warnings(fields, sources: nil)
    #expect(all.contains("Unavailable fields: wind_gust_kt."))
    #expect(
      all.contains(
        "No METAR or TAF supplied these fields, and no modeled value is requested for them: "
          + "visibility, cloud_layers."))
    #expect(all.contains(hint))
    let modeled = try await warnings(fields, sources: ["open_meteo"])
    #expect(
      modeled.contains(
        "Not requested, because their provider was not consulted: visibility, cloud_layers."))
    let reported = WeatherService(
      awc: { _ in Self.sample(provider: "awc", instant: now, values: ["temperature_c": 20]) },
      openMeteo: nil)
    let withoutModel = try await reported.weather(
      WeatherQuery(
        station: "KOAK", latitude: 37.7, longitude: -122.2, instant: now, fields: fields,
        sources: nil))
    #expect(!withoutModel.warnings.contains(hint))
    let named = try await warnings(fields + ["modeled_cloud_levels"], sources: nil)
    #expect(!named.contains(hint))
    #expect(named.contains("Unavailable fields: wind_gust_kt, modeled_cloud_levels."))
  }
}
