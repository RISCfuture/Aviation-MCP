/// The standard leg time and maximum holding speed at an altitude, under FAA or ICAO rules.
enum HoldingLimits {
  enum Rules: String, Sendable {
    case faa, icao
  }

  enum Speed: Sendable, Equatable {
    case knots(Double)
    case mach(Double)
  }

  /// The altitude above which legs are timed at a minute and a half rather than a minute.
  private static let longLegAboveFt = 14_000.0

  /// The minutes of the first outbound leg, or of the inbound leg under ICAO rules.
  static func legMinutes(altitudeFt: Double) -> Double {
    altitudeFt > longLegAboveFt ? 1.5 : 1
  }

  /// The highest indicated airspeed, or Mach number, at which to hold at `altitudeFt`.
  static func maximumSpeed(altitudeFt: Double, rules: Rules) -> Speed {
    let bands: [(ceilingFt: Double, speed: Speed)] =
      switch rules {
      case .faa: [(6_000, .knots(200)), (14_000, .knots(230)), (.infinity, .knots(265))]
      case .icao:
        [
          (14_000, .knots(230)), (20_000, .knots(240)), (34_000, .knots(265)),
          (.infinity, .mach(0.83))
        ]
      }
    return bands.first { altitudeFt <= $0.ceilingFt }?.speed ?? .knots(0)
  }
}
