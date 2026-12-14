import Foundation
import MCP

/// The `magnetic_variation` tool: World Magnetic Model variation at an airport, a position or
/// a list of positions, converting a bearing between true and magnetic when one is given.
struct MagneticVariationTool: Sendable {
  let store: AviationStore

  func call(_ arguments: ToolArguments) async throws -> ToolResult {
    let date = try arguments.instant("time", default: .now) ?? .now
    let bearing = try Self.bearing(arguments)
    var result = ToolResult(results: [])
    var points: [(point: GeoPoint, airport: AirportReference?)]
    if let identifier = try arguments.string("airport") {
      let airport = try await AirportReference.resolve(
        identifier, recordID: try arguments.string("record_id"), store: store)
      points = [(try airport.position(), airport)]
      result.sources = airport.sources
      result.warnings = airport.warnings
    } else if let point = try arguments.coordinate() {
      points = [(GeoPoint(latitude: point.latitude, longitude: point.longitude), nil)]
    } else if arguments.values["coordinates"] != nil {
      points = try Self.positions(arguments).map { ($0, nil) }
    } else {
      throw MCPError.invalidParams("Supply airport, latitude and longitude, or coordinates.")
    }
    for (point, airport) in points {
      let variation = try MagneticVariation(at: point, on: date)
      result.results.append(.object(Self.value(variation, at: point, bearing: bearing, airport)))
      if let warning = variation.reliabilityWarning {
        result.warnings.append("At \(point.latitude), \(point.longitude): \(warning)")
      }
    }
    return result
  }

  /// A bearing to convert, and whether it is true rather than magnetic.
  private typealias BearingToConvert = (degrees: Double, isTrue: Bool)

  private static func bearing(_ arguments: ToolArguments) throws -> BearingToConvert? {
    let trueBearing = try arguments.number("true_bearing_deg", range: 0...360)
    let magneticBearing = try arguments.number("magnetic_bearing_deg", range: 0...360)
    switch (trueBearing, magneticBearing) {
    case (let degrees?, nil): return (degrees, true)
    case (nil, let degrees?): return (degrees, false)
    case (nil, nil): return nil
    default:
      throw MCPError.invalidParams("Supply true_bearing_deg or magnetic_bearing_deg, not both.")
    }
  }

  private static func positions(_ arguments: ToolArguments) throws -> [GeoPoint] {
    try arguments.coordinatePairs("coordinates", count: 1...200).compactMap {
      guard let pair = $0.arrayValue, let longitude = pair.first?.number,
        let latitude = pair.last?.number
      else { return nil }
      return GeoPoint(latitude: latitude, longitude: longitude)
    }
  }

  private static func value(
    _ variation: MagneticVariation, at point: GeoPoint, bearing: BearingToConvert?,
    _ airport: AirportReference?
  ) -> [String: Value] {
    var value: [String: Value] = [
      "latitude": .double(point.latitude), "longitude": .double(point.longitude),
      "variation_deg": .double(rounded(variation.declinationDeg, places: 1)),
      "variation": .string(described(variation.declinationDeg)),
      "annual_change_deg": .double(rounded(variation.annualChangeDeg, places: 2)),
      "model": .string(MagneticVariation.modelName)
    ]
    value["grid_variation_deg"] = variation.gridVariationDeg.map {
      .double(rounded($0, places: 1))
    }
    if let bearing {
      value[bearing.isTrue ? "magnetic_bearing_deg" : "true_bearing_deg"] = .double(
        rounded(
          bearing.isTrue
            ? variation.magnetic(fromTrue: bearing.degrees)
            : variation.trueBearing(fromMagnetic: bearing.degrees), places: 1))
    }
    if let airport {
      var summary = airport.summary
      summary["published_variation_deg"] = airport.publishedVariationDeg.map(Value.double)
      value["airport"] = .object(summary)
    }
    return value
  }

  /// The variation as charts write it, such as `12.8° E`.
  private static func described(_ declination: Double) -> String {
    let magnitude = rounded(abs(declination), places: 1)
    guard magnitude > 0 else { return "0.0°" }
    return "\(magnitude)° " + (declination > 0 ? "E" : "W")
  }

  private static func rounded(_ value: Double, places: Int) -> Double {
    let scale = pow(10, Double(places))
    return (value * scale).rounded() / scale
  }
}
