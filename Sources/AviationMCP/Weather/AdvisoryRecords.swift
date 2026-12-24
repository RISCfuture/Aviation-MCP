import Foundation
import MCP

/// Normalizes the AWC advisories that are issued for a period, such as SIGMETs.
extension HazardRecords {
  private static let compassPoints = [
    "N", "NNE", "NE", "ENE", "E", "ESE", "SE", "SSE", "S", "SSW", "SW", "WSW", "W", "WNW", "NW",
    "NNW"
  ]

  static func sigmet(_ entry: [String: Value]) -> HazardAdvisory? {
    var record: [String: Value] = ["record_kind": "sigmet"]
    record["hazard"] = text(entry["hazard"])
    record["qualifier"] = text(entry["qualifier"])
    record["series"] = text(entry["seriesId"])
    record["issuer"] = text(entry["icaoId"])
    record["fir"] = text(entry["firId"])
    record["fir_name"] = text(entry["firName"])
    record["basis"] = basis(entry["sigmetType"])
    record["intensity_change"] = intensityChange(entry["chng"])
    record["issue_time"] = time(entry["issueTime"])
    let speed = number(entry["spd"])
    record["movement_speed_kt"] = speed.map(Value.double)
    if speed != 0 {
      record["movement_toward_true_deg"] = direction(entry["dir"]).map(Value.double)
    }
    return advisory(entry, record: record, rawText: "rawSigmet")
  }

  /// The advisory of an entry that gives `coords`, a validity period and heights in feet.
  private static func advisory(
    _ entry: [String: Value], record: [String: Value], rawText: String
  ) -> HazardAdvisory? {
    let shapes = shapes(entry["coords"]).filter { !$0.isEmpty }
    guard !shapes.isEmpty else { return nil }
    // AWC calls a SIGMET observed at one position an area too.
    let isArea =
      entry["geom"]?.stringValue?.uppercased() != "LINE" && shapes.allSatisfy { $0.count >= 3 }
    var advisory = HazardAdvisory(record: record, shapes: shapes, isArea: isArea)
    advisory.setValidity(from: entry["validTimeFrom"], until: entry["validTimeTo"])
    let raw = text(entry[rawText])
    advisory.record["raw_text"] = raw
    var base = height(entry["base"], rawText: raw?.stringValue)
    var top = height(entry["top"], rawText: raw?.stringValue)
    // AWC drops the "above" from tops such as "TOPS ABV FL450".
    let isOpen = raw?.stringValue?.contains(/TOPS?\s+(TO\s+)?ABV\b/) == true
    // AWC gives the level of a hazard "ABV FL320" as its top.
    if !isOpen, base == nil, let level = top, isAbove(level, rawText: raw?.stringValue) {
      (base, top) = (level, nil)
    }
    advisory.record["base_ft"] = base.map(Value.double)
    advisory.record["top_ft"] = top.map(Value.double)
    if isOpen, top != nil { advisory.record["extends_above_top"] = true }
    let lowest = base ?? 0
    let highest = isOpen ? .infinity : top ?? .infinity
    if lowest <= highest { advisory.span = lowest...highest }
    return advisory
  }

  /// A height in feet. AWC converts most from the flight levels of the advisory's text, but leaves
  /// some, such as a dust storm's "BLW 150", in hundreds of feet.
  private static func height(_ value: Value?, rawText: String?) -> Double? {
    guard let height = number(value) else { return nil }
    guard height > 0, height < 1000, height == height.rounded(), let level = levelText(height)
    else { return height }
    return words(rawText).contains { $0 == level || $0 == "FL" + level } ? height * 100 : height
  }

  /// Whether the advisory's text puts the hazard above `height` feet.
  private static func isAbove(_ height: Double, rawText: String?) -> Bool {
    guard let level = levelText(height / 100) else { return false }
    let words = words(rawText)
    return zip(words, words.dropFirst()).contains {
      $0 == "ABV" && ($1 == level || $1 == "FL" + level)
    }
  }

  private static func words(_ text: String?) -> [Substring] {
    text?.split { !$0.isLetter && !$0.isNumber } ?? []
  }

  /// The rings or lines of `coords`, which nests them for an advisory with several areas.
  private static func shapes(_ coords: Value?) -> [[GeoPoint]] {
    let values = coords?.arrayValue ?? []
    return values.first?.arrayValue == nil ? [points(coords)] : values.map(points)
  }

  private static func basis(_ type: Value?) -> Value? {
    switch type?.stringValue {
    case "OBS": "observed"
    case "FCST": "forecast"
    default: text(type)
    }
  }

  private static func intensityChange(_ change: Value?) -> Value? {
    switch change?.stringValue {
    case "NC": "none"
    case "WKN": "weakening"
    case "INTSF": "intensifying"
    default: text(change)
    }
  }

  /// A direction AWC gives as a compass point or in degrees.
  private static func direction(_ value: Value?) -> Double? {
    if let degrees = number(value) { return degrees }
    return value?.stringValue.flatMap(compassPoints.firstIndex).map { Double($0) * 22.5 }
  }
}

extension HazardAdvisory {
  /// Records when the advisory is in effect.
  mutating func setValidity(from: Value?, until: Value?) {
    let from = HazardRecords.date(from)
    let until = HazardRecords.date(until)
    record["valid_from"] = from.map { .string($0.ISO8601Format()) }
    record["valid_until"] = until.map { .string($0.ISO8601Format()) }
    if let from, let until, from <= until { validity = DateInterval(start: from, end: until) }
  }
}
