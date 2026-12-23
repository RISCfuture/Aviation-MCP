import Foundation
import MCP

/// An advisory normalized from an AWC entry: the record to return and what a search tests it by.
struct HazardAdvisory: Sendable {
  var record: [String: Value]
  /// The rings of its areas, its lines or its position.
  let shapes: [[GeoPoint]]
  let isArea: Bool
  /// When the advisory is in effect, for one that states a period.
  var validity: DateInterval?
  /// The altitudes the hazard spans; nil when an altitude filter does not apply to it.
  var span: ClosedRange<Double>?

  /// The GeoJSON geometry of the advisory's shapes.
  var geometry: Value {
    if shapes.count == 1, shapes[0].count == 1 {
      return .object(["type": "Point", "coordinates": shapes[0][0].position])
    }
    let shapes = shapes.map { shape -> Value in
      var positions = shape.map(\.position)
      if isArea, let first = shape.first, shape.last != first { positions.append(first.position) }
      return isArea ? .array([.array(positions)]) : .array(positions)
    }
    let type = isArea ? "Polygon" : "LineString"
    guard shapes.count == 1 else {
      return .object(["type": .string("Multi" + type), "coordinates": .array(shapes)])
    }
    return .object(["type": .string(type), "coordinates": shapes[0]])
  }
}
