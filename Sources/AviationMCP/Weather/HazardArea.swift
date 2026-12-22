import Foundation

/// The area a hazard query searches: every point within `radiusNM` of a position or of a route,
/// tested at sample points no more than a few nautical miles apart along the route.
struct HazardArea: Sendable {
  private static let earthRadiusNM = 3440.065
  private static let maximumSpacingNM = 5.0
  private static let minimumSpacingNM = 1.0

  /// A point of the searched path and its distance along the route from the first point.
  struct Sample: Sendable {
    let point: GeoPoint
    let alongNM: Double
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

  let samples: [Sample]
  let radiusNM: Double
  let isRoute: Bool

  init(path: [GeoPoint], radiusNM: Double) {
    self.radiusNM = radiusNM
    isRoute = path.count > 1
    let spacing = min(Self.maximumSpacingNM, max(Self.minimumSpacingNM, radiusNM / 2))
    var samples: [Sample] = []
    var along = 0.0
    for (index, point) in path.enumerated() {
      guard index > 0 else {
        samples.append(Sample(point: point, alongNM: 0))
        continue
      }
      let start = path[index - 1]
      let length = Geodesy.sphericalDistanceNM(from: start, to: point)
      let course = Geodesy.initialCourse(from: start, to: point)
      let steps = max(1, Int((length / spacing).rounded(.up)))
      for step in 1..<steps {
        let distance = length * Double(step) / Double(steps)
        samples.append(
          Sample(
            point: Geodesy.destination(from: start, courseDeg: course, distanceNM: distance),
            alongNM: along + distance))
      }
      along += length
      samples.append(Sample(point: point, alongNM: along))
    }
    self.samples = samples
  }

  /// The AWC bounding box (`lat0,lon0,lat1,lon1`, three decimals) enclosing the searched area.
  var boundingBox: String {
    let latitudes = samples.map(\.point.latitude)
    let longitudes = samples.map(\.point.longitude)
    let margin = radiusNM / 60
    let south = max(-90, (latitudes.min() ?? 0) - margin)
    let north = min(90, (latitudes.max() ?? 0) + margin)
    let widest = max(abs(south), abs(north))
    let longitudeMargin = margin / max(0.05, cos(widest * .pi / 180))
    let west = max(-180, (longitudes.min() ?? 0) - longitudeMargin)
    let east = min(180, (longitudes.max() ?? 0) + longitudeMargin)
    return [
      Self.rounded(south, .down), Self.rounded(west, .down), Self.rounded(north, .up),
      Self.rounded(east, .up)
    ].joined(separator: ",")
  }

  /// How the area relates to an advisory's areas or lines taken together, or nil when all of them
  /// lie beyond the radius.
  func match(shapes: [[GeoPoint]], isArea: Bool) -> Match? {
    let matches = shapes.compactMap { isArea ? match(polygon: $0) : match(line: $0) }
    guard let nearest = matches.map(\.distanceNM).min() else { return nil }
    return Match(
      distanceNM: nearest, inside: matches.contains(where: \.inside),
      routeSegmentsNM: isRoute ? Self.merged(matches.flatMap { $0.routeSegmentsNM ?? [] }) : nil)
  }

  /// How the area relates to a polygon ring, or nil when the polygon lies beyond the radius.
  func match(polygon ring: [GeoPoint]) -> Match? {
    guard ring.count >= 3 else { return nil }
    let ring = Self.continuous(ring)
    return match(edges: Self.edges(ring, closed: true), enclosing: ring)
  }

  /// How the area relates to a line, or nil when the line lies beyond the radius.
  func match(line: [GeoPoint]) -> Match? {
    guard line.count >= 2 else { return line.first.flatMap(match(point:)) }
    return match(edges: Self.edges(Self.continuous(line), closed: false), enclosing: nil)
  }

  /// How the area relates to a point, or nil when the point lies beyond the radius.
  func match(point: GeoPoint) -> Match? {
    var nearest = Double.infinity
    var segments = Segments()
    for sample in samples {
      let distance = Geodesy.sphericalDistanceNM(from: sample.point, to: point)
      nearest = min(nearest, distance)
      segments.add(sample, within: distance <= radiusNM)
    }
    guard nearest <= radiusNM else { return nil }
    return Match(distanceNM: nearest, inside: false, routeSegmentsNM: isRoute ? segments.all : nil)
  }

  private func match(edges: [(GeoPoint, GeoPoint)], enclosing ring: [GeoPoint]?) -> Match? {
    let bounds = Self.bounds(edges.flatMap { [$0.0, $0.1] }, marginNM: radiusNM)
    var nearest = Double.infinity
    var inside = false
    var segments = Segments()
    for sample in samples {
      guard let point = bounds.locating(sample.point) else {
        segments.add(sample, within: false)
        continue
      }
      let within = ring.map { Self.contains($0, point) } ?? false
      let distance =
        within
        ? 0 : edges.map { Self.distanceNM(from: point, to: $0.0, $0.1) }.min() ?? .infinity
      inside = inside || within
      nearest = min(nearest, distance)
      segments.add(sample, within: distance <= radiusNM)
    }
    guard nearest <= radiusNM else { return nil }
    return Match(
      distanceNM: nearest, inside: inside, routeSegmentsNM: isRoute ? segments.all : nil)
  }

  /// The runs of consecutive samples within the radius, as ranges of distance along the route.
  private struct Segments {
    private(set) var all: [ClosedRange<Double>] = []
    private var extending = false

    mutating func add(_ sample: Sample, within: Bool) {
      guard within else {
        extending = false
        return
      }
      if extending, let last = all.last {
        all[all.count - 1] = last.lowerBound...sample.alongNM
      } else {
        all.append(sample.alongNM...sample.alongNM)
      }
      extending = true
    }
  }

  /// The union of `segments`, in order.
  private static func merged(_ segments: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
    segments.sorted { $0.lowerBound < $1.lowerBound }.reduce(into: []) { merged, segment in
      if let last = merged.last, segment.lowerBound <= last.upperBound {
        merged[merged.count - 1] = last.lowerBound...max(last.upperBound, segment.upperBound)
      } else {
        merged.append(segment)
      }
    }
  }

  /// `points` with longitudes that run on past 180 degrees where the shape crosses the
  /// antimeridian.
  private static func continuous(_ points: [GeoPoint]) -> [GeoPoint] {
    points.reduce(into: []) { shape, point in
      let turns = shape.last.map { (($0.longitude - point.longitude) / 360).rounded() } ?? 0
      shape.append(
        GeoPoint(latitude: point.latitude, longitude: point.longitude + turns * 360))
    }
  }

  private static func edges(_ points: [GeoPoint], closed: Bool) -> [(GeoPoint, GeoPoint)] {
    var edges = zip(points, points.dropFirst()).map { ($0, $1) }
    if closed, let first = points.first, let last = points.last, first != last {
      edges.append((last, first))
    }
    return edges
  }

  /// Whether `point` lies inside `ring`, by ray casting in longitude and latitude.
  static func contains(_ ring: [GeoPoint], _ point: GeoPoint) -> Bool {
    var inside = false
    var previous = ring[ring.count - 1]
    for current in ring {
      if (current.latitude > point.latitude) != (previous.latitude > point.latitude) {
        let crossing =
          (previous.longitude - current.longitude) * (point.latitude - current.latitude)
          / (previous.latitude - current.latitude) + current.longitude
        if point.longitude < crossing { inside.toggle() }
      }
      previous = current
    }
    return inside
  }

  /// The least great-circle distance from `point` to the segment from `start` to `end`.
  static func distanceNM(from point: GeoPoint, to start: GeoPoint, _ end: GeoPoint) -> Double {
    let toPoint = Geodesy.sphericalDistanceNM(from: start, to: point) / earthRadiusNM
    let length = Geodesy.sphericalDistanceNM(from: start, to: end) / earthRadiusNM
    guard length > 0 else { return toPoint * earthRadiusNM }
    let bearingDifference =
      (Geodesy.initialCourse(from: start, to: point) - Geodesy.initialCourse(from: start, to: end))
      * .pi / 180
    let crossTrack = asin(max(-1, min(1, sin(toPoint) * sin(bearingDifference))))
    let alongTrack =
      acos(max(-1, min(1, cos(toPoint) / max(1e-12, cos(crossTrack)))))
      * (cos(bearingDifference) < 0 ? -1 : 1)
    if alongTrack <= 0 { return toPoint * earthRadiusNM }
    if alongTrack >= length { return Geodesy.sphericalDistanceNM(from: end, to: point) }
    return abs(crossTrack) * earthRadiusNM
  }

  private static func rounded(_ degrees: Double, _ rule: FloatingPointRoundingRule) -> String {
    String(format: "%.3f", (degrees * 1000).rounded(rule) / 1000)
  }

  private static func bounds(_ points: [GeoPoint], marginNM: Double) -> Bounds {
    let latitudes = points.map(\.latitude)
    let longitudes = points.map(\.longitude)
    let margin = marginNM / 60 + 0.01
    let widest = max(abs(latitudes.min() ?? 0), abs(latitudes.max() ?? 0)) + margin
    let longitudeMargin = margin / max(0.05, cos(min(89, widest) * .pi / 180))
    return Bounds(
      latitudes: ((latitudes.min() ?? 0) - margin)...((latitudes.max() ?? 0) + margin),
      longitudes: ((longitudes.min() ?? 0) - longitudeMargin)...((longitudes.max() ?? 0)
        + longitudeMargin))
  }

  private struct Bounds {
    let latitudes: ClosedRange<Double>
    let longitudes: ClosedRange<Double>

    /// `point` at the turn of longitude that puts it within the bounds, or nil outside them.
    func locating(_ point: GeoPoint) -> GeoPoint? {
      guard latitudes.contains(point.latitude) else { return nil }
      return [0, -360, 360].map { point.longitude + $0 }.first(where: longitudes.contains)
        .map { GeoPoint(latitude: point.latitude, longitude: $0) }
    }
  }
}
