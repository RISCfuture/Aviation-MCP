import Foundation

/// An advisory's area, line or position on a sphere, whose edges are great-circle arcs.
struct HazardShape: Sendable {
  /// Where an arc comes within reach of the shape.
  struct Contact: Sendable {
    /// The parts of the arc within reach, which may overlap.
    var parts: [ClosedRange<Double>] = []
    /// The least distance from the arc to the shape, 0 inside an area.
    var distance = Double.infinity
    var inside = false
  }

  private let edges: [SphericalArc]
  private let isArea: Bool
  /// The middle of a circle around the shape.
  private let center: SphericalVector
  private let radius: Double

  /// Reads the ring of an area or the points of a line; one point alone is a position.
  init?(_ points: [GeoPoint], isArea: Bool) {
    guard points.count >= (isArea ? 3 : 1) else { return nil }
    let corners = points.map(SphericalVector.init)
    var edges = zip(corners, corners.dropFirst()).map(SphericalArc.init)
    if edges.isEmpty || isArea {
      edges.append(SphericalArc(from: corners[corners.count - 1], to: corners[0]))
    }
    self.edges = edges
    self.isArea = isArea
    let sum = corners.reduce(.zero, +)
    center = sum.length > 0 ? sum * (1 / sum.length) : corners[0]
    let farthest = corners.map(center.angle).max() ?? 0
    // A circle no wider than a hemisphere holds the arcs between the points it holds.
    radius = farthest < .pi / 2 ? farthest : .pi
  }

  /// How `arc` relates to the shape, or nil when no part of it lies within `reach`.
  func contact(with arc: SphericalArc, within reach: Double) -> Contact? {
    let middle = arc.midpoint
    guard middle.angle(to: center) <= arc.length / 2 + radius + reach else { return nil }
    var contact = Contact()
    var cuts = [0, arc.length]
    for edge in edges
    where middle.angle(to: edge.midpoint) <= (arc.length + edge.length) / 2 + reach {
      let parts = arc.parts(within: reach, of: edge)
      guard !parts.isEmpty else { continue }
      contact.parts += parts
      contact.distance = min(contact.distance, arc.distance(to: edge))
      cuts += arc.crossings(of: edge)
    }
    if isArea {
      // Between crossings of its boundary, an arc lies wholly inside or outside the area.
      cuts.sort()
      for (low, high) in zip(cuts, cuts.dropFirst())
      where contains(arc.position(at: (low + high) / 2)) {
        contact.parts.append(low...high)
        contact.distance = 0
        contact.inside = true
      }
    }
    return contact.parts.isEmpty ? nil : contact
  }

  /// Whether the area's boundary winds around `point`.
  private func contains(_ point: SphericalVector) -> Bool {
    // The boundary winds around the opposite point of the Earth too.
    guard point.angle(to: center) <= radius else { return false }
    let turned = edges.reduce(0) { sum, edge in
      sum
        + atan2(
          point.dot(edge.start.cross(edge.end)),
          edge.start.dot(edge.end) - point.dot(edge.start) * point.dot(edge.end))
    }
    return abs(turned) > .pi
  }
}
