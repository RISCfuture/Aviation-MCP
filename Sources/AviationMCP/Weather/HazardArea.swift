import Foundation

/// The area a hazard query searches: every point within `radiusNM` of a position or of the
/// great-circle legs of a route.
struct HazardArea: Sendable {
  /// The longest route searched, a little more than the longest airline flights.
  static let maximumRouteNM = 10_000.0
  private static let earthRadiusNM = 6_371_008.8 / 1852
  /// The rounding error, some 10 m, allowed for a shape that just touches the area.
  private static let toleranceNM = 0.005

  /// A leg of the route, or the position alone, and its start's distance along the route.
  private struct Leg: Sendable {
    let arc: SphericalArc
    let startNM: Double
  }

  /// How a feature relates to the searched area.
  struct Match: Sendable {
    /// The least distance from the searched path to the feature; 0 inside an area.
    let distanceNM: Double
    /// Whether the position, or some part of the route, lies inside the area.
    let inside: Bool
    /// The parts of the route within the radius of the feature, in order, as distances from the
    /// route's first point; nil for a position.
    let routeSegmentsNM: [ClosedRange<Double>]?
  }

  let path: [GeoPoint]
  let radiusNM: Double
  private let legs: [Leg]

  init(path: [GeoPoint], radiusNM: Double) {
    self.path = path
    self.radiusNM = radiusNM
    legs = Self.legs(path)
  }

  var isRoute: Bool { path.count > 1 }

  /// The length of a route through `path`.
  static func lengthNM(_ path: [GeoPoint]) -> Double {
    legs(path).last.map { $0.startNM + $0.arc.length * earthRadiusNM } ?? 0
  }

  private static func legs(_ path: [GeoPoint]) -> [Leg] {
    let points = path.map(SphericalVector.init)
    guard points.count > 1 else {
      return points.map { Leg(arc: SphericalArc(from: $0, to: $0), startNM: 0) }
    }
    var along = 0.0
    return zip(points, points.dropFirst()).map { start, end in
      let leg = Leg(arc: SphericalArc(from: start, to: end), startNM: along)
      along += leg.arc.length * earthRadiusNM
      return leg
    }
  }

  /// How the area relates to an advisory's areas or lines taken together, or nil when all of them
  /// lie beyond the radius.
  func match(shapes: [[GeoPoint]], isArea: Bool) -> Match? {
    match(shapes.compactMap { HazardShape($0, isArea: isArea) })
  }

  /// How the area relates to a point, or nil when the point lies beyond the radius.
  func match(point: GeoPoint) -> Match? {
    match([HazardShape([point], isArea: false)].compactMap(\.self))
  }

  private func match(_ shapes: [HazardShape]) -> Match? {
    let reach = (radiusNM + Self.toleranceNM) / Self.earthRadiusNM
    var nearest = Double.infinity
    var inside = false
    var segments: [ClosedRange<Double>] = []
    for leg in legs {
      for contact in shapes.compactMap({ $0.contact(with: leg.arc, within: reach) }) {
        nearest = min(nearest, contact.distance * Self.earthRadiusNM)
        inside = inside || contact.inside
        segments += contact.parts.map {
          leg.startNM + $0.lowerBound * Self.earthRadiusNM...leg.startNM + $0.upperBound
            * Self.earthRadiusNM
        }
      }
    }
    guard !segments.isEmpty else { return nil }
    return Match(
      distanceNM: nearest, inside: inside, routeSegmentsNM: isRoute ? Self.merged(segments) : nil)
  }

  /// The union of `segments`, in order.
  private static func merged(_ segments: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
    segments.sorted { $0.lowerBound < $1.lowerBound }.reduce(into: []) { merged, segment in
      if let last = merged.last, segment.lowerBound <= last.upperBound + toleranceNM {
        merged[merged.count - 1] = last.lowerBound...max(last.upperBound, segment.upperBound)
      } else {
        merged.append(segment)
      }
    }
  }
}

extension HazardArea {
  /// The AWC bounding boxes (`lat0,lon0,lat1,lon1`, three decimals) enclosing the searched area: one
  /// on each side of the antimeridian when the area crosses it. One that reaches a pole takes in
  /// every longitude.
  var boundingBoxes: [String] {
    let peaks = legs.flatMap { leg in
      leg.arc.latitudeExtremes.map { asin(leg.arc.position(at: $0).z) * 180 / .pi }
    }
    let latitudes = path.map(\.latitude) + peaks
    let longitudes = path.reduce(into: [Double]()) { longitudes, point in
      let turns = longitudes.last.map { (($0 - point.longitude) / 360).rounded() } ?? 0
      longitudes.append(point.longitude + turns * 360)
    }
    let margin = radiusNM / 60
    let south = max(-90, (latitudes.min() ?? 0) - margin)
    let north = min(90, (latitudes.max() ?? 0) + margin)
    let widest = max(abs(south), abs(north))
    let longitudeMargin = margin / max(0.01, cos(widest * .pi / 180))
    let west = (longitudes.min() ?? 0) - longitudeMargin
    let east = (longitudes.max() ?? 0) + longitudeMargin
    let ranges =
      widest > 89 ? [(-180, 180)] : Self.withinHalfTurn(west: west, east: east)
    return ranges.map { west, east in
      [
        Self.rounded(south, .down), Self.rounded(west, .down), Self.rounded(north, .up),
        Self.rounded(east, .up)
      ].joined(separator: ",")
    }
  }

  /// The longitudes from `west` to `east`, which may run past 180 degrees, as ranges that do not.
  private static func withinHalfTurn(west: Double, east: Double) -> [(Double, Double)] {
    if east - west >= 360 { return [(-180, 180)] }
    if west < -180 { return [(west + 360, 180), (-180, east)] }
    if east > 180 { return [(west, 180), (-180, east - 360)] }
    return [(west, east)]
  }

  private static func rounded(_ degrees: Double, _ rule: FloatingPointRoundingRule) -> String {
    degrees.formatted(
      .number.grouping(.never).precision(.fractionLength(3)).rounded(rule: rule).locale(
        Locale(identifier: "en_US_POSIX")))
  }
}
