import Foundation
import MCP

/// Normalizes AWC G-AIRMET, SIGMET and PIREP JSON entries into hazard records.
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

  struct GAIRMET {
    let record: [String: Value]
    let shape: [GeoPoint]
    let isArea: Bool
    /// The altitudes the hazard spans, when it publishes a vertical extent an altitude filter
    /// applies to.
    let span: ClosedRange<Double>?
  }

  static func gairmet(_ entry: [String: Value]) -> GAIRMET? {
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
    return GAIRMET(record: record, shape: shape, isArea: isArea, span: span)
  }

  // MARK: SIGMET

  struct SIGMET {
    let record: [String: Value]
    let ring: [GeoPoint]
    let validity: DateInterval?
    let span: ClosedRange<Double>
  }

  static func sigmet(_ entry: [String: Value]) -> SIGMET? {
    let ring = points(entry["coords"])
    guard ring.count >= 3 else { return nil }
    var record: [String: Value] = ["record_kind": "sigmet"]
    record["sigmet_type"] = text(entry["airSigmetType"])
    record["hazard"] = text(entry["hazard"])
    record["series"] = text(entry["seriesId"])
    record["issuer"] = text(entry["icaoId"])
    record["severity"] = number(entry["severity"]).map { .int(Int($0)) }
    let from = date(entry["validTimeFrom"])
    let until = date(entry["validTimeTo"])
    record["valid_from"] = from.map { .string($0.ISO8601Format()) }
    record["valid_until"] = until.map { .string($0.ISO8601Format()) }
    let base = number(entry["altitudeLow1"]) ?? number(entry["altitudeLow2"])
    let top = number(entry["altitudeHi2"]) ?? number(entry["altitudeHi1"])
    record["base_ft"] = base.map(Value.double)
    record["top_ft"] = top.map(Value.double)
    record["movement_direction_true_deg"] = number(entry["movementDir"]).map(Value.double)
    record["movement_speed_kt"] = number(entry["movementSpd"]).map(Value.double)
    record["raw_text"] = text(entry["rawAirSigmet"])
    var validity: DateInterval?
    if let from, let until, from <= until { validity = DateInterval(start: from, end: until) }
    let lowest = base ?? 0
    return SIGMET(
      record: record, ring: ring, validity: validity,
      span: min(lowest, top ?? .infinity)...(top ?? .infinity))
  }

  // MARK: PIREP

  struct PIREP {
    let record: [String: Value]
    let position: GeoPoint
    let observed: Date?
    let altitudeFT: Double?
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
    record["clouds"] = clouds(entry["clouds"])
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

  /// Cloud layers, whose heights AWC already gives in feet.
  private static func clouds(_ value: Value?) -> Value? {
    let layers: [Value] = (value?.arrayValue ?? []).compactMap(\.objectValue).map { layer in
      var cloud: [String: Value] = [:]
      cloud["cover"] = text(layer["cover"])
      cloud["base_ft"] = number(layer["base"]).map(Value.double)
      cloud["top_ft"] = number(layer["top"]).map(Value.double)
      return .object(cloud)
    }
    return layers.isEmpty ? nil : .array(layers)
  }

  // MARK: Values

  static func number(_ value: Value?) -> Double? {
    guard let value else { return nil }
    if let number = value.doubleValue ?? value.intValue.map(Double.init) {
      return number.isFinite ? number : nil
    }
    return value.stringValue.flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
  }

  private static func text(_ value: Value?) -> Value? {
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

  private static func time(_ value: Value?) -> Value? {
    date(value).map { .string($0.ISO8601Format()) }
  }

  static func points(_ value: Value?) -> [GeoPoint] {
    (value?.arrayValue ?? []).compactMap(\.objectValue).compactMap { point in
      guard let latitude = number(point["lat"]), let longitude = number(point["lon"]),
        (-90...90).contains(latitude), (-180...180).contains(longitude)
      else { return nil }
      return GeoPoint(latitude: latitude, longitude: longitude)
    }
  }

  /// The GeoJSON geometry of a hazard's shape.
  static func geometry(_ shape: [GeoPoint], isArea: Bool) -> Value {
    var positions = shape.map(\.position)
    if isArea, let first = shape.first, shape.last != first { positions.append(first.position) }
    return isArea
      ? .object(["type": "Polygon", "coordinates": .array([.array(positions)])])
      : .object(["type": "LineString", "coordinates": .array(positions)])
  }
}
