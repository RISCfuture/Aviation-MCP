import Foundation
import MCP

/// A surface wind, from the direction it blows (degrees true).
struct SurfaceWind: Equatable, Sendable {
  /// Where the wind blows from, or `nil` for a wind with no prevailing direction.
  let fromTrueDeg: Double?
  let speedKt: Double
  let gustKt: Double?

  /// The components along and across a runway with true heading `runwayTrueDeg`.
  ///
  /// A wind with speed but no direction blows straight down the runway from behind, the worst
  /// case for every end.
  func components(runwayTrueDeg: Double, speedKt: Double? = nil) -> WindComponents {
    let speed = speedKt ?? self.speedKt
    let angle = ((fromTrueDeg ?? runwayTrueDeg + 180) - runwayTrueDeg) * .pi / 180
    return WindComponents(headwindKt: speed * cos(angle), crosswindKt: speed * sin(angle))
  }
}

/// A wind resolved along and across a runway.
struct WindComponents: Equatable, Sendable {
  /// Along the runway against the direction of travel; negative is a tailwind.
  let headwindKt: Double
  /// Across the runway; positive blows from the right of the direction of travel.
  let crosswindKt: Double
}

/// A runway end's direction of travel, true and magnetic, and how its true heading was found.
struct RunwayEndHeading: Equatable, Sendable {
  enum Basis: String, Sendable {
    case published
    case thresholds = "course between the runway thresholds"
    case magnetic = "published magnetic heading and the World Magnetic Model variation"
    case designator = "runway number and the World Magnetic Model variation"
  }

  let runway: String
  let trueDeg: Double
  let magneticDeg: Double
  let basis: Basis

  /// The heading of every runway end an airport record publishes, each from the best basis it
  /// has: a published true heading, the course between its thresholds, a published magnetic
  /// heading, or its runway number, the last two converted with `variation`. Ends with none are
  /// omitted.
  static func ends(of airport: [String: Value], variation: MagneticVariation) -> [Self] {
    let runways = airport["runways"]?.arrayValue?.compactMap(\.objectValue) ?? []
    return runways.flatMap { runway in
      let ends = runway["ends"]?.arrayValue?.compactMap(\.objectValue) ?? []
      return ends.enumerated().compactMap { index, end in
        heading(of: end, opposite: ends.count == 2 ? ends[1 - index] : nil, variation: variation)
      }
    }
  }

  private static func heading(
    of end: [String: Value], opposite: [String: Value]?, variation: MagneticVariation
  ) -> Self? {
    guard let name = end["identifier"]?.stringValue else { return nil }
    let publishedMagnetic = end["heading_magnetic_deg"].flatMap(\.number)
    func heading(true trueDeg: Double, _ basis: Basis) -> Self {
      Self(
        runway: name, trueDeg: trueDeg,
        magneticDeg: publishedMagnetic ?? variation.magnetic(fromTrue: trueDeg), basis: basis)
    }
    if let published = end["heading_true_deg"].flatMap(\.number) {
      return heading(true: published, .published)
    }
    if let course = course(from: end, to: opposite) { return heading(true: course, .thresholds) }
    if let publishedMagnetic {
      return Self(
        runway: name, trueDeg: variation.trueBearing(fromMagnetic: publishedMagnetic),
        magneticDeg: publishedMagnetic, basis: .magnetic)
    }
    guard let number = designatorHeading(name) else { return nil }
    return Self(
      runway: name, trueDeg: variation.trueBearing(fromMagnetic: number), magneticDeg: number,
      basis: .designator)
  }

  private static func course(from end: [String: Value], to opposite: [String: Value]?)
    -> Double?
  {
    guard let start = end["threshold"].flatMap(GeoPoint.init(geoJSON:)),
      let finish = opposite?["threshold"].flatMap(GeoPoint.init(geoJSON:)), start != finish
    else { return nil }
    return (Geodesy.initialCourse(from: start, to: finish) + 360).truncatingRemainder(
      dividingBy: 360)
  }

  /// The magnetic heading a runway number stands for, such as 280 for 28R.
  private static func designatorHeading(_ name: String) -> Double? {
    guard let number = Int(name.prefix { $0.isNumber }), (1...36).contains(number) else {
      return nil
    }
    return Double(number * 10)
  }
}

/// One runway end with the wind resolved against it.
struct RunwayWindEnd: Equatable, Sendable {
  let heading: RunwayEndHeading
  let steady: WindComponents
  let gust: WindComponents?

  init(_ heading: RunwayEndHeading, wind: SurfaceWind) {
    self.heading = heading
    steady = wind.components(runwayTrueDeg: heading.trueDeg)
    gust = wind.gustKt.map { wind.components(runwayTrueDeg: heading.trueDeg, speedKt: $0) }
  }

  /// The ends ordered best first: the most headwind, then the least crosswind.
  static func ranked(_ headings: [RunwayEndHeading], wind: SurfaceWind) -> [Self] {
    headings.map { Self($0, wind: wind) }.sorted {
      let (first, second) = ($0.steady, $1.steady)
      let headwind = (first.headwindKt * 10).rounded() - (second.headwindKt * 10).rounded()
      return headwind == 0
        ? abs(first.crosswindKt) < abs(second.crosswindKt) : headwind > 0
    }
  }
}
