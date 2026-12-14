import AstronomyKit
import Foundation

/// The sun's daily events at one place: sunrise, sunset, twilight and the periods U.S.
/// regulations count as night.
struct Daylight: Sendable {
  /// The altitude of the sun's center at sunrise and sunset under standard refraction, with
  /// its upper limb on a sea-level horizon.
  static let sunriseAltitudeDeg = -0.833
  private static let secondsPerDay = 86_400.0
  private static let longestPolarNightDays = 366.0

  /// The observer on the ground.
  private let ground: Observer
  /// The observer at its height above the ground.
  private let observer: Observer
  private let metersAboveGround: Double

  /// - Parameters:
  ///   - point: Where the observer is.
  ///   - groundElevationMeters: The ground's height above sea level, which thins the
  ///     refraction near the horizon.
  ///   - metersAboveGround: The observer's height above the ground, which lowers the horizon.
  init(at point: GeoPoint, groundElevationMeters: Double, metersAboveGround: Double) {
    ground = Observer(
      latitude: point.latitude, longitude: point.longitude, height: groundElevationMeters)
    observer = Observer(
      latitude: point.latitude, longitude: point.longitude,
      height: groundElevationMeters + metersAboveGround)
    self.metersAboveGround = metersAboveGround
  }

  /// The events of the local day from `start` (local midnight) to `end` (the next local
  /// midnight), and the nights that begin after its solar noon.
  func day(from start: Date, to end: Date) throws -> DaylightDay {
    let span = end.timeIntervalSince(start) / Self.secondsPerDay
    let noon = try CelestialBody.sun.searchHourAngle(0, after: AstroTime(start), from: ground)
    let midnight = try CelestialBody.sun.searchHourAngle(
      12, after: AstroTime(start), from: ground)
    let range = midnight.horizon.altitude...noon.horizon.altitude
    func crossings(_ threshold: SunThreshold) throws -> SunCrossings {
      let morning = try crossing(.rise, threshold, after: start, limitDays: span)
      let evening = try crossing(.set, threshold, after: start, limitDays: span)
      return SunCrossings(
        morning: morning.flatMap { $0 < end ? $0 : nil },
        evening: evening.flatMap { $0 < end ? $0 : nil },
        altitudes: range, threshold: threshold)
    }
    return DaylightDay(
      start: start, end: end, solarNoon: noon.time.date < end ? noon.time.date : nil,
      sun: try crossings(.horizon),
      twilight: try Twilight.allCases.reduce(into: [:]) {
        $0[$1] = try crossings(.twilight($1))
      },
      nights: try RegulatoryNight.allCases.reduce(into: [:]) {
        $0[$1] = try night($1, after: noon.time.date, noonAltitude: noon.horizon.altitude)
      })
  }

  /// The night of `kind` that begins after `noon`: from its evening event to the next morning
  /// event, however many days later that is, both as seen from the ground.
  private func night(
    _ kind: RegulatoryNight, after noon: Date, noonAltitude: Double
  ) throws -> NightWindow {
    guard
      let evening = try crossing(.set, kind.threshold, after: noon, limitDays: 1, aloft: false)
    else {
      return noonAltitude < kind.threshold.altitudeDeg ? .allDay : .none
    }
    let morning = try crossing(
      .rise, kind.threshold, after: evening, limitDays: Self.longestPolarNightDays, aloft: false)
    let begins = evening.addingTimeInterval(kind.offset)
    let ends = morning?.addingTimeInterval(-kind.offset)
    if let ends, ends <= begins { return .none }
    return .window(begins: begins, ends: ends)
  }

  /// When the sun next crosses `threshold` in `direction`, with the horizon lowered by the
  /// observer's height when `aloft`.
  private func crossing(
    _ direction: RiseSetDirection, _ threshold: SunThreshold, after date: Date,
    limitDays: Double, aloft: Bool = true
  ) throws -> Date? {
    switch threshold {
    case .horizon:
      try CelestialBody.sun.searchRiseSet(
        direction: direction, after: AstroTime(date), from: aloft ? observer : ground,
        limitDays: limitDays, metersAboveGround: aloft ? metersAboveGround : 0)?.date
    case .twilight(let twilight):
      try CelestialBody.sun.searchAltitude(
        twilight.altitudeDeg, direction: direction, after: AstroTime(date), from: ground,
        limitDays: limitDays)?.date
    }
  }
}

/// The depths of twilight, each ending when the sun's center reaches its altitude.
enum Twilight: String, CaseIterable, Sendable {
  case civil, nautical, astronomical

  var altitudeDeg: Double {
    switch self {
    case .civil: -6
    case .nautical: -12
    case .astronomical: -18
    }
  }
}

/// An altitude whose crossing by the sun marks a daily event.
enum SunThreshold: Hashable, Sendable {
  case horizon
  case twilight(Twilight)

  var altitudeDeg: Double {
    switch self {
    case .horizon: Daylight.sunriseAltitudeDeg
    case .twilight(let twilight): twilight.altitudeDeg
    }
  }
}

/// The periods U.S. regulations count as night.
enum RegulatoryNight: String, CaseIterable, Sendable {
  /// 14 CFR 1.1 night: the end of evening civil twilight to the beginning of morning civil
  /// twilight; the night for logging and night-VFR fuel and equipment.
  case night = "night_14_cfr_1_1"
  /// 14 CFR 61.57(b): one hour after sunset to one hour before sunrise, when landings to a full
  /// stop count toward night passenger-carrying currency.
  case passengerCurrency = "passenger_currency_14_cfr_61_57_b"
  /// 14 CFR 91.209(a): sunset to sunrise, when position lights are required.
  case positionLights = "position_lights_14_cfr_91_209"

  var threshold: SunThreshold {
    self == .night ? .twilight(.civil) : .horizon
  }

  /// How far inside the sunset-to-sunrise span the period begins and ends, in seconds.
  var offset: TimeInterval {
    self == .passengerCurrency ? 3_600 : 0
  }
}

/// When the sun crosses one altitude during a local day.
struct SunCrossings: Equatable, Sendable {
  enum State: String, Sendable {
    case crosses
    case staysAbove = "sun_stays_above"
    case staysBelow = "sun_stays_below"
  }

  /// When the sun rises through the altitude.
  let morning: Date?
  /// When the sun sets through it.
  let evening: Date?
  /// Whether the sun crosses the altitude, or spends the whole day above or below it.
  let state: State

  init(morning: Date?, evening: Date?, altitudes: ClosedRange<Double>, threshold: SunThreshold) {
    self.morning = morning
    self.evening = evening
    state =
      switch (morning ?? evening, threshold.altitudeDeg) {
      case (nil, let limit) where altitudes.lowerBound > limit: .staysAbove
      case (nil, let limit) where altitudes.upperBound < limit: .staysBelow
      default: .crosses
      }
  }
}

/// A regulatory night beginning on one evening.
enum NightWindow: Equatable, Sendable {
  /// The night begins at `begins` and ends at `ends`, or not within a year when `nil`.
  case window(begins: Date, ends: Date?)
  /// The sun stays below the night's threshold all day: night continues through the day.
  case allDay
  /// No night begins that evening.
  case none
}

/// The sun's events over one local day.
struct DaylightDay: Equatable, Sendable {
  /// Local midnight at the start of the day.
  let start: Date
  /// Local midnight at its end.
  let end: Date
  let solarNoon: Date?
  let sun: SunCrossings
  let twilight: [Twilight: SunCrossings]
  /// The nights that begin on this day's evening.
  let nights: [RegulatoryNight: NightWindow]

  /// Time the sun's upper limb spends above the horizon during the day.
  var daylightDuration: TimeInterval? {
    switch (sun.morning, sun.evening, sun.state) {
    case (let rise?, let set?, _) where set > rise: set.timeIntervalSince(rise)
    case (_, _, .staysAbove): end.timeIntervalSince(start)
    case (_, _, .staysBelow): 0
    default: nil
    }
  }
}
