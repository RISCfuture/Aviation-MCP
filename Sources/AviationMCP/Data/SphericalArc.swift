import Foundation

/// A vector from the Earth's center; a unit one stands for a position on a sphere.
typealias SphericalVector = SIMD3<Double>

extension SphericalVector {
  var length: Double { dot(self).squareRoot() }

  init(_ point: GeoPoint) {
    let latitude = point.latitude * .pi / 180
    let longitude = point.longitude * .pi / 180
    self.init(
      x: cos(latitude) * cos(longitude), y: cos(latitude) * sin(longitude), z: sin(latitude))
  }

  func dot(_ other: Self) -> Double { (self * other).sum() }

  func cross(_ other: Self) -> Self {
    Self(
      x: y * other.z - z * other.y, y: z * other.x - x * other.z, z: x * other.y - y * other.x)
  }

  /// The angle to another vector in radians.
  func angle(to other: Self) -> Double { atan2(cross(other).length, dot(other)) }
}

/// The shorter great-circle arc between two positions, with distances and places along it in
/// radians. An arc whose ends coincide stands for a position.
struct SphericalArc: Sendable {
  private static let coincidence = 1e-9

  let start: SphericalVector
  let end: SphericalVector
  let length: Double
  /// The pole of the arc's great circle, to the left of the way from start to end.
  private let pole: SphericalVector
  /// The position a quarter circle beyond the start.
  private let quarter: SphericalVector

  init(from start: SphericalVector, to end: SphericalVector) {
    self.start = start
    self.end = end
    let product = start.cross(end)
    let size = product.length
    guard size > Self.coincidence else {
      length = 0
      pole = .zero
      quarter = pole
      return
    }
    length = start.angle(to: end)
    pole = product * (1 / size)
    quarter = pole.cross(start)
  }

  var midpoint: SphericalVector { position(at: length / 2) }

  func position(at angle: Double) -> SphericalVector {
    start * cos(angle) + quarter * sin(angle)
  }

  /// The places on the arc where its latitude peaks, between its ends.
  var latitudeExtremes: [Double] {
    guard length > 0 else { return [] }
    let highest = atan2(quarter.z, start.z)
    return [highest - .pi, highest, highest + .pi].filter { 0 < $0 && $0 < length }
  }

  func distance(to point: SphericalVector) -> Double {
    if length > 0, isBeside(point) { return abs(asin(max(-1, min(1, point.dot(pole))))) }
    return min(start.angle(to: point), end.angle(to: point))
  }

  /// The least distance between two arcs. Those that do not cross are nearest at an end of one.
  func distance(to other: Self) -> Double {
    guard crossings(of: other).isEmpty else { return 0 }
    return min(
      distance(to: other.start), distance(to: other.end), other.distance(to: start),
      other.distance(to: end))
  }

  /// The places on this arc where `other` crosses it.
  func crossings(of other: Self) -> [Double] {
    guard length > 0, other.length > 0 else { return [] }
    let along = start.dot(other.pole)
    let across = quarter.dot(other.pole)
    // Arcs of one great circle overlap or miss, and never cross.
    guard hypot(along, across) > Self.coincidence else { return [] }
    let first = atan2(across, along) + .pi / 2
    return [first - 2 * .pi, first - .pi, first].filter {
      (0...length).contains($0) && other.isBeside(position(at: $0))
    }
  }

  /// The parts of this arc within `reach` of `other`, which may overlap.
  func parts(within reach: Double, of other: Self) -> [ClosedRange<Double>] {
    let ends = (other.length > 0 ? [other.start, other.end] : [other.start])
      .flatMap { parts(toward: $0, atLeast: cos(reach)) }
    guard other.length > 0 else { return ends }
    // Beside `other`, the distance to it is the distance to its great circle.
    let height = -sin(reach)
    let beside = [
      parts(toward: other.pole, atLeast: height), parts(toward: -other.pole, atLeast: height),
      parts(toward: other.quarter, atLeast: 0),
      parts(toward: other.end.cross(other.pole), atLeast: 0)
    ]
    return ends
      + beside.reduce([0...length]) { kept, parts in
        kept.flatMap { range in
          parts.filter(range.overlaps).map { range.clamped(to: $0) }
        }
      }
  }

  /// The parts of this arc whose positions have a product with `vector` of at least `minimum`.
  private func parts(toward vector: SphericalVector, atLeast minimum: Double)
    -> [ClosedRange<Double>]
  {
    // Along the arc the product is a cosine wave.
    let along = start.dot(vector)
    guard length > 0 else { return along >= minimum ? [0...0] : [] }
    let across = quarter.dot(vector)
    let amplitude = hypot(along, across)
    if minimum <= -amplitude { return [0...length] }
    guard minimum <= amplitude else { return [] }
    let peak = atan2(across, along)
    let width = acos(minimum / amplitude)
    return [peak - 2 * .pi, peak, peak + 2 * .pi].compactMap { center in
      let low = max(0, center - width)
      let high = min(length, center + width)
      return low <= high ? low...high : nil
    }
  }

  /// Whether the point of the great circle nearest `point` lies on the arc.
  private func isBeside(_ point: SphericalVector) -> Bool {
    point.dot(quarter) >= -Self.coincidence
      && point.dot(end.cross(pole)) >= -Self.coincidence
  }
}
