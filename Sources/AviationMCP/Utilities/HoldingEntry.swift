/// The entry to a holding pattern for an aircraft heading to its fix, by the sectors the 70° line
/// and the inbound course divide the approaches to the fix into.
struct HoldingEntry: Sendable {
  enum Entry: String, Sendable {
    case direct, teardrop, parallel
  }

  enum Turn: String, Sendable {
    case left, right
  }

  /// Within this many degrees of a sector boundary, the entry on either side may be flown.
  static let boundaryFlexibilityDeg = 5.0
  /// How far the teardrop's outbound track is offset into the holding side.
  static let teardropOffsetDeg = 30.0

  let inboundCourseDeg: Double
  let turn: Turn

  var outboundCourseDeg: Double { Self.normalized(inboundCourseDeg + 180) }

  /// The teardrop's outbound heading, offset from the outbound course into the holding side.
  var teardropHeadingDeg: Double {
    Self.normalized(outboundCourseDeg + (turn == .right ? -1 : 1) * Self.teardropOffsetDeg)
  }

  /// The entry for `headingDeg`, and the one across a sector boundary within
  /// ``boundaryFlexibilityDeg`` of it.
  func entry(headingToFixDeg headingDeg: Double) -> (entry: Entry, alternative: Entry?) {
    let angle = relativeAngle(headingDeg)
    let nearby = Self.boundaries.first { abs(angle - $0) <= Self.boundaryFlexibilityDeg }
    let alternative = nearby.map { boundary in
      Self.entry(at: angle < boundary ? boundary + 1 : boundary - 1)
    }
    let entry = Self.entry(at: angle)
    return (entry, alternative == entry ? nil : alternative)
  }

  /// The headings to the fix each entry covers, clockwise from `from` to `to`.
  var sectors: [Entry: (from: Double, to: Double)] {
    let edges = Self.boundaries.map { offset in
      Self.normalized(inboundCourseDeg + (turn == .right ? offset : -offset))
    }
    return turn == .right
      ? [
        .teardrop: (edges[0], edges[1]), .parallel: (edges[1], edges[2]),
        .direct: (edges[2], edges[0])
      ]
      : [
        .teardrop: (edges[1], edges[0]), .parallel: (edges[2], edges[1]),
        .direct: (edges[0], edges[2])
      ]
  }

  /// The sector boundaries, in degrees from the inbound course toward the holding side.
  private static let boundaries = [110.0, 180, 290]

  /// The heading's angle from the inbound course, measured toward the holding side.
  private func relativeAngle(_ headingDeg: Double) -> Double {
    Self.normalized(turn == .right ? headingDeg - inboundCourseDeg : inboundCourseDeg - headingDeg)
  }

  private static func entry(at angle: Double) -> Entry {
    if angle > boundaries[0], angle < boundaries[1] { return .teardrop }
    if angle >= boundaries[1], angle < boundaries[2] { return .parallel }
    return .direct
  }

  static func normalized(_ degrees: Double) -> Double {
    let value = degrees.truncatingRemainder(dividingBy: 360)
    return value < 0 ? value + 360 : value
  }
}
