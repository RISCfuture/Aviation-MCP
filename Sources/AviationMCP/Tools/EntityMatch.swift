import Foundation

/// How records of one kind published by different sources are recognized as one entity.
enum EntityMatch {
  /// Records sharing an identity key within a distance describe one entity. Airports that share
  /// no key still describe one entity when they are the same kind of facility within
  /// ``airportNearbyMeters`` of each other.
  case identity(radiusMeters: Double)
  /// Records within a distance describe one entity. Sharing a designator key a publisher
  /// guarantees unique within a country matches within `radiusMeters`; sharing only a key
  /// derived from the name, which distinct points can share, matches within `nameRadiusMeters`.
  case designated(radiusMeters: Double, nameRadiusMeters: Double)
  /// Records within a distance describe one entity.
  case proximity(radiusMeters: Double)

  private static let metersPerNauticalMile = 1_852.0
  private static let airportRadiusNM = 5.0
  private static let airportNearbyNM = 0.1
  private static let pointRadiusNM = 10.0
  /// Reporting points keyed only by name, which distinct points a few miles apart can share.
  private static let reportingPointNameRadiusNM = 1.0
  /// Navaids without identity keys match a better one of the same family and identifier within
  /// this distance.
  private static let keylessNavaidRadiusNM = 3.0
  private static let obstacleRadiusMeters = 100.0

  /// How airport records are matched.
  static let airport = Self(kind: "airport")

  /// The distance within which airports of one facility class describe one entity without sharing a
  /// key, or nil for kinds that match by key alone.
  static func nearbyMeters(kind: String) -> Double? {
    kind == "airport" ? airportNearbyNM * metersPerNauticalMile : nil
  }

  /// The distance within which records describe one entity.
  var radiusMeters: Double {
    switch self {
    case .identity(let radius), .designated(let radius, _), .proximity(let radius): radius
    }
  }

  /// The distance within which records sharing only a name-derived key match, or nil for kinds
  /// without one.
  var nameRadiusMeters: Double? {
    if case .designated(_, let radius) = self { radius } else { nil }
  }

  /// The distance within which a navaid without identity keys matches a better one.
  static let keylessNavaidMeters = keylessNavaidRadiusNM * metersPerNauticalMile

  init(kind: String) {
    switch kind {
    case "airport":
      self = .identity(radiusMeters: Self.airportRadiusNM * Self.metersPerNauticalMile)
    case "obstacle": self = .proximity(radiusMeters: Self.obstacleRadiusMeters)
    case "reporting_point":
      self = .designated(
        radiusMeters: Self.pointRadiusNM * Self.metersPerNauticalMile,
        nameRadiusMeters: Self.reportingPointNameRadiusNM * Self.metersPerNauticalMile)
    default: self = .identity(radiusMeters: Self.pointRadiusNM * Self.metersPerNauticalMile)
    }
  }
}
