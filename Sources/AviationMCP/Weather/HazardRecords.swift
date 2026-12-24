import Foundation
import MCP

/// Normalizes AWC G-AIRMET and PIREP JSON entries into hazard records.
enum HazardRecords {
  /// Heights G-AIRMETs give as text: hundreds of feet MSL, `SFC`, or `FZL` for the freezing level.
  enum Height: Equatable {
    case feet(Double)
    case freezingLevel

    init?(_ value: Value?) {
      guard let text = value?.stringValue?.trimmingCharacters(in: .whitespaces).uppercased(),
        !text.isEmpty
      else {
        guard let number = HazardRecords.number(value) else { return nil }
        self = .feet(number * 100)
        return
      }
      switch text {
      case "SFC": self = .feet(0)
      case "FZL": self = .freezingLevel
      default:
        guard let hundreds = Double(text) else { return nil }
        self = .feet(hundreds * 100)
      }
    }

    var feet: Double? {
      if case .feet(let feet) = self { return feet }
      return nil
    }
  }

  // MARK: G-AIRMET

  /// The G-AIRMET hazards whose vertical extent an altitude filter applies to.
  private static let layeredHazards: Set<String> = ["ICE", "TURB-HI", "TURB-LO"]

  static func gairmet(_ entry: [String: Value]) -> HazardAdvisory? {
    let shape = points(entry["coords"])
    guard !shape.isEmpty, let hazard = entry["hazard"]?.stringValue else { return nil }
    let geometry = (entry["geom"] ?? entry["geometryType"])?.stringValue?.uppercased()
    let isArea = geometry != "LINE" && shape.count >= 3
    var record: [String: Value] = [
      "record_kind": "g_airmet", "hazard": .string(hazard),
      "geometry_type": .string(isArea ? "area" : "line")
    ]
    record["product"] = entry["product"].flatMap(\.stringValue).map(Value.string)
    record["tag"] = entry["tag"].flatMap(\.stringValue).map(Value.string)
    record["severity"] = text(entry["severity"])
    record["due_to"] = text(entry["due_to"])
    record["frequency"] = text(entry["frequency"])
    record["status"] = text(entry["status"])
    record["forecast_hour"] = number(entry["forecastHour"]).map { .int(Int($0)) }
    record["valid_time"] = time(entry["validTime"])
    record["issue_time"] = time(entry["issueTime"])
    let top = Height(entry["top"])
    let base = Height(entry["base"])
    let freezingTop = Height(entry["fzltop"])?.feet
    let freezingBase = Height(entry["fzlbase"])?.feet
    record["top_ft"] = top?.feet.map(Value.double)
    record["base_ft"] = base?.feet.map(Value.double)
    if base == .freezingLevel {
      record["base_at_freezing_level"] = true
      record["freezing_level_base_ft"] = freezingBase.map(Value.double)
      record["freezing_level_top_ft"] = freezingTop.map(Value.double)
    }
    if hazard == "FZLVL" {
      record["freezing_level_ft"] = Height(entry["level"])?.feet.map(Value.double)
    }
    var span: ClosedRange<Double>?
    if layeredHazards.contains(hazard), let top = top?.feet {
      let lowest = base == .freezingLevel ? (freezingBase ?? 0) : (base?.feet ?? 0)
      span = min(lowest, top)...top
    }
    return HazardAdvisory(record: record, shapes: [shape], isArea: isArea, span: span)
  }

  // MARK: PIREP

  struct PIREP {
    let record: [String: Value]
    let position: GeoPoint
    let observed: Date?
    let altitudeFT: Double?

    /// Whether the aircraft, or an icing or turbulence layer it reported, was within `toleranceFT`
    /// of `altitude`.
    func isNear(_ altitude: Double, toleranceFT: Double) -> Bool {
      let layers = ["icing", "turbulence"].flatMap { record[$0]?.arrayValue ?? [] }
      let spans = layers.map { layer in
        ["base_ft", "top_ft"].compactMap { layer.objectValue?[$0]?.doubleValue }
      }
      return (spans + [[altitudeFT].compactMap(\.self)]).contains { heights in
        guard let lowest = heights.min(), let highest = heights.max() else { return false }
        return lowest - toleranceFT <= altitude && altitude <= highest + toleranceFT
      }
    }
  }

  static func pirep(_ entry: [String: Value]) -> PIREP? {
    guard let latitude = number(entry["lat"]), let longitude = number(entry["lon"]) else {
      return nil
    }
    let type = entry["pirepType"]?.stringValue
    var record: [String: Value] = [
      "record_kind": "pirep", "latitude": .double(latitude), "longitude": .double(longitude),
      "urgent": .bool(type?.localizedCaseInsensitiveContains("urgent") == true)
    ]
    record["report_type"] = type.map(Value.string)
    let observed = date(entry["obsTime"])
    record["observed_at"] = observed.map { .string($0.ISO8601Format()) }
    record["aircraft_type"] = text(entry["acType"])
    let phase = phaseName(entry["fltLvlType"]?.stringValue)
    // AWC gives flight level 0 when a report says only that it was made climbing or descending.
    let altitude = number(entry["fltLvl"]).flatMap { level in
      level == 0 && phase != "ground" ? nil : level * 100
    }
    record["altitude_ft"] = altitude.map(Value.double)
    record["flight_phase"] = phase.map(Value.string)
    record["icing"] = layers(entry, prefix: "icg", fields: ["Int": "intensity", "Type": "type"])
    record["turbulence"] = layers(
      entry, prefix: "tb", fields: ["Int": "intensity", "Type": "type", "Freq": "frequency"])
    record["clouds"] = clouds(entry["clouds"], rawText: entry["rawOb"]?.stringValue)
    record["temperature_c"] = number(entry["temp"]).map(Value.double)
    record["wind_direction_true_deg"] = number(entry["wdir"]).map(Value.double)
    record["wind_speed_kt"] = number(entry["wspd"]).map(Value.double)
    record["weather"] = text(entry["wxString"])
    record["raw_text"] = text(entry["rawOb"])
    return PIREP(
      record: record, position: GeoPoint(latitude: latitude, longitude: longitude),
      observed: observed, altitudeFT: altitude)
  }

  private static func phaseName(_ type: String?) -> String? {
    switch type?.uppercased() {
    case "DURC": "climb"
    case "DURD": "descent"
    case "GRND": "ground"
    default: nil
    }
  }

  /// The first and second icing or turbulence layers a PIREP reports; heights are in hundreds
  /// of feet.
  private static func layers(
    _ entry: [String: Value], prefix: String, fields: [String: String]
  ) -> Value? {
    let layers: [Value] = ["1", "2"].compactMap { index in
      var layer: [String: Value] = [:]
      for (suffix, name) in fields {
        layer[name] = text(entry[prefix + suffix + index])
      }
      guard layer["intensity"] != nil || layer["type"] != nil else { return nil }
      layer["base_ft"] = number(entry[prefix + "Bas" + index]).map { .double($0 * 100) }
      layer["top_ft"] = number(entry[prefix + "Top" + index]).map { .double($0 * 100) }
      return .object(layer)
    }
    return layers.isEmpty ? nil : .array(layers)
  }

  /// Cloud layers, whose heights AWC already gives in feet, with 0 for one not reported.
  private static func clouds(_ value: Value?, rawText: String?) -> Value? {
    let layers: [Value] = (value?.arrayValue ?? []).compactMap(\.objectValue).map { layer in
      var cloud: [String: Value] = [:]
      cloud["cover"] = text(layer["cover"])
      var base = number(layer["base"]).flatMap { $0 == 0 ? nil : $0 }
      var top = number(layer["top"]).flatMap { $0 == 0 ? nil : $0 }
      // AWC gives a lone height, such as "OVC025", as a top even when the report means a base.
      if base == nil, let height = top, !isCloudTop(height, rawText: rawText) {
        (base, top) = (height, nil)
      }
      cloud["base_ft"] = base.map(Value.double)
      cloud["top_ft"] = top.map(Value.double)
      return .object(cloud)
    }
    return layers.isEmpty ? nil : .array(layers)
  }

  /// Whether a report calls `height` feet a top, as in "OVC-TOP043" or "TOPS OVC040".
  private static func isCloudTop(_ height: Double, rawText: String?) -> Bool {
    guard let level = levelText(height / 100) else { return false }
    let tops = rawText?.matches(of: /TOPS?\s*(?:FEW|SCT|BKN|OVC)?\s*(\d{3})/) ?? []
    return tops.contains { $0.1 == level }
  }

  // MARK: Values

  /// A height in hundreds of feet as reports write it, in at least three digits; nil for a number
  /// too large to be one.
  static func levelText(_ hundreds: Double) -> String? {
    guard let digits = Int(exactly: hundreds.rounded()).map(String.init) else { return nil }
    return String(repeating: "0", count: max(0, 3 - digits.count)) + digits
  }

  static func number(_ value: Value?) -> Double? {
    guard let value else { return nil }
    if let number = value.doubleValue ?? value.intValue.map(Double.init) {
      return number.isFinite ? number : nil
    }
    return value.stringValue.flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
  }

  static func text(_ value: Value?) -> Value? {
    guard let text = value?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
      !text.isEmpty
    else { return nil }
    return .string(text)
  }

  /// A time AWC gives as Unix seconds or as ISO 8601 text.
  static func date(_ value: Value?) -> Date? {
    if let seconds = number(value), value?.stringValue == nil {
      return Date(timeIntervalSince1970: seconds)
    }
    return value?.stringValue.flatMap(ISO8601Timestamp.parse)
  }

  static func time(_ value: Value?) -> Value? {
    date(value).map { .string($0.ISO8601Format()) }
  }

  /// The positions of a shape. AWC runs longitudes past 180 degrees for a shape that crosses the
  /// antimeridian.
  static func points(_ value: Value?) -> [GeoPoint] {
    (value?.arrayValue ?? []).compactMap(\.objectValue).compactMap { point in
      guard let latitude = number(point["lat"]), let longitude = number(point["lon"]),
        (-90...90).contains(latitude), (-360...360).contains(longitude)
      else { return nil }
      return GeoPoint(latitude: latitude, longitude: longitude)
    }
  }
}
