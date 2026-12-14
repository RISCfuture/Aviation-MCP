import Foundation
import SwiftTimeZoneLookup
import Synchronization

/// The IANA time zone in force at a position, from timezone-boundary-builder's polygons.
enum TimeZoneLookup {
  private static let database = Mutex(try? SwiftTimeZoneLookup())

  /// The zone at `point`, or `nil` when the polygons give none there.
  static func zone(at point: GeoPoint) -> TimeZone? {
    database.withLock {
      $0?.simple(latitude: Float(point.latitude), longitude: Float(point.longitude))
    }.flatMap(TimeZone.init(identifier:))
  }

  /// The nautical time zone of `longitude`: whole hours from UTC, one per 15° band.
  static func nauticalZone(longitude: Double) -> TimeZone {
    TimeZone(secondsFromGMT: Int((longitude / 15).rounded()) * 3_600) ?? .gmt
  }
}
