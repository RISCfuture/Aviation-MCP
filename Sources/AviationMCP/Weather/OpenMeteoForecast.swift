import Foundation
import MCP

struct OpenMeteoForecast: Decodable, Sendable {
  /// The ground's elevation in meters, from Open-Meteo's 90 m terrain model.
  let elevation: Double
  let hourly: [String: [Double?]]

  static let pressureLevels = [
    1000, 975, 950, 925, 900, 850, 800, 700, 600, 500, 400, 300, 250, 200
  ]
  static let surfaceVariables = [
    "temperature_c": "temperature_2m", "dewpoint_c": "dew_point_2m",
    "wind_speed_kt": "wind_speed_10m",
    "wind_direction_true_deg": "wind_direction_10m", "wind_gust_kt": "wind_gusts_10m"
  ]

  private static let altimeterFields = ["altimeter_hpa", "altimeter_inhg"]

  static func variables(for fields: [String]) -> [String] {
    var variables = fields.compactMap { surfaceVariables[$0] }
    if fields.contains(where: altimeterFields.contains) { variables.append("pressure_msl") }
    if fields.contains("freezing_level_ft") { variables.append("freezing_level_height") }
    var levelVariables: Set<String> = []
    if fields.contains("pressure_levels") {
      levelVariables.formUnion(["temperature", "wind_speed", "wind_direction"])
    }
    if fields.contains("modeled_cloud_levels") {
      levelVariables.formUnion(["cloud_cover", "relative_humidity"])
    }
    if !levelVariables.isEmpty { levelVariables.insert("geopotential_height") }
    variables += levelVariables.flatMap { name in pressureLevels.map { "\(name)_\($0)hPa" } }
    return variables.sorted()
  }

  func sample(at instant: Date, retrievedAt: Date) throws -> WeatherSample {
    guard let times = hourly["time"],
      let index = times.lastIndex(where: { $0.map { $0 <= instant.timeIntervalSince1970 } == true }
      ),
      let seconds = times[index], instant.timeIntervalSince1970 - seconds < 3600
    else {
      throw WeatherFailure(
        provider: "open_meteo", reason: "The model forecast does not cover the requested hour.")
    }
    let start = Date(timeIntervalSince1970: seconds)
    func field(_ value: Value) -> WeatherField {
      WeatherField(
        value: value, provider: "open_meteo", product: "hourly_forecast", modeled: true,
        validFrom: start, validUntil: start.addingTimeInterval(3600), retrievedAt: retrievedAt)
    }
    var fields: [String: WeatherField] = [:]
    for (name, variable) in Self.surfaceVariables {
      if let value = value(variable, at: index) { fields[name] = field(.double(value)) }
    }
    if let pressure = value("pressure_msl", at: index) {
      for (name, setting) in ReportedConditions.altimeterSettings(
        Measurement(value: pressure, unit: .hectopascals))
      {
        fields[name] = field(setting)
        fields[name]?.notes = [
          "Modeled mean sea-level pressure is an approximation to an altimeter setting."
        ]
      }
    }
    let levels = Self.pressureLevels.compactMap { level -> Value? in
      guard let height = value("geopotential_height_\(level)hPa", at: index), height > elevation,
        let temperature = value("temperature_\(level)hPa", at: index),
        let speed = value("wind_speed_\(level)hPa", at: index),
        let direction = value("wind_direction_\(level)hPa", at: index)
      else { return nil }
      return .object([
        "pressure_hpa": .int(level), "geopotential_height_m": .double(height),
        "temperature_c": .double(temperature), "wind_speed_kt": .double(speed),
        "wind_direction_true_deg": .double(direction)
      ])
    }
    if !levels.isEmpty { fields["pressure_levels"] = field(.array(levels)) }
    fields.merge(cloudFields(at: index, field: field)) { $1 }
    return WeatherSample(fields: fields)
  }

  /// The modeled cloud cover by height and the freezing level, where the forecast has them.
  private func cloudFields(
    at index: Int, field: (Value) -> WeatherField
  ) -> [String: WeatherField] {
    var fields: [String: WeatherField] = [:]
    let cloud = cloudLevels(at: index)
    if !cloud.isEmpty {
      fields["modeled_cloud_levels"] = field(.array(cloud))
      fields["modeled_cloud_levels"]?.notes = [
        "Modeled cloud cover at each pressure level above the ground, not reported layers. "
          + "Open-Meteo approximates it from relative humidity. A level's height is not a cloud "
          + "base or top, and cloud between levels is not shown."
      ]
    }
    if let height = value("freezing_level_height", at: index) {
      // Open-Meteo extrapolates the level below the terrain, where it describes no air.
      let aboveGround = height > elevation
      fields["freezing_level_ft"] = field(
        aboveGround ? .double(Self.feet(height)) : "at_or_below_ground")
      fields["freezing_level_ft"]?.notes = [
        aboveGround
          ? "Modeled height MSL of the 0 °C level; an inversion can hold colder air below it."
          : "The modeled 0 °C level is at or below the ground, whose elevation here is "
            + "\(Int(Self.feet(elevation))) ft MSL."
      ]
    }
    return fields
  }

  private static func feet(_ meters: Double) -> Double {
    Measurement(value: meters, unit: UnitLength.meters).converted(to: .feet).value.rounded()
  }

  /// Cloud cover and humidity at each pressure level above ``elevation``.
  private func cloudLevels(at index: Int) -> [Value] {
    Self.pressureLevels.compactMap { level in
      guard let height = value("geopotential_height_\(level)hPa", at: index), height > elevation,
        let cover = value("cloud_cover_\(level)hPa", at: index)
      else { return nil }
      var entry: [String: Value] = [
        "pressure_hpa": .int(level), "height_ft_msl": .double(Self.feet(height)),
        "cloud_cover_percent": .double(cover)
      ]
      entry["relative_humidity_percent"] = value("relative_humidity_\(level)hPa", at: index)
        .map(Value.double)
      return .object(entry)
    }
  }

  private func value(_ name: String, at index: Int) -> Double? {
    guard let column = hourly[name], column.indices.contains(index), let value = column[index],
      value.isFinite
    else { return nil }
    return value
  }
}
