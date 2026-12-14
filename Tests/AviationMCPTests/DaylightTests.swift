import Foundation
import Testing

@testable import AviationMCP

@Suite
struct `Daylight and regulatory night` {
  private static let sanCarlos = GeoPoint(latitude: 37.5119, longitude: -122.2495)
  private static let utqiagvik = GeoPoint(latitude: 71.2854, longitude: -156.766)

  @Test
  func `matches USNO's sunrise, sunset, solar noon and civil twilight to the minute`() throws {
    let day = try Self.day("2026-12-13", at: Self.sanCarlos, zone: "America/Los_Angeles")
    let expected: [(Date?, String)] = [
      (day.twilight[.civil]?.morning, "2026-12-13T06:46:00-08:00"),
      (day.sun.morning, "2026-12-13T07:15:00-08:00"),
      (day.solarNoon, "2026-12-13T12:03:00-08:00"),
      (day.sun.evening, "2026-12-13T16:51:00-08:00"),
      (day.twilight[.civil]?.evening, "2026-12-13T17:21:00-08:00")
    ]
    for (computed, usno) in expected {
      let reference = try #require(ISO8601Timestamp.parse(usno))
      #expect(abs(try #require(computed).timeIntervalSince(reference)) <= 60, "\(usno)")
    }
  }

  @Test
  func `bounds each night by its own events, an hour inside sunset and sunrise for currency`()
    throws
  {
    let day = try Self.day("2026-12-13", at: Self.sanCarlos, zone: "America/Los_Angeles")
    let next = try Self.day("2026-12-14", at: Self.sanCarlos, zone: "America/Los_Angeles")
    let sunset = try #require(day.sun.evening)
    let sunrise = try #require(next.sun.morning)
    #expect(Self.window(day.nights[.positionLights], spans: sunset, sunrise))
    #expect(
      Self.window(
        day.nights[.passengerCurrency], spans: sunset.addingTimeInterval(3_600),
        sunrise.addingTimeInterval(-3_600)))
    #expect(
      Self.window(
        day.nights[.night], spans: try #require(day.twilight[.civil]?.evening),
        try #require(next.twilight[.civil]?.morning)))
  }

  /// Whether `night` runs from `begins` to `ends`, to within the searches' precision.
  private static func window(_ night: NightWindow?, spans begins: Date, _ ends: Date) -> Bool {
    guard case .window(let start, let end?) = night else { return false }
    return abs(start.timeIntervalSince(begins)) < 1 && abs(end.timeIntervalSince(ends)) < 1
  }

  @Test
  func `states polar night and midnight sun instead of leaving events blank`() throws {
    let winter = try Self.day("2026-12-13", at: Self.utqiagvik, zone: "America/Anchorage")
    #expect(winter.sun.state == .staysBelow)
    #expect(winter.daylightDuration == 0)
    #expect(winter.twilight[.civil]?.state == .crosses)
    #expect(winter.nights[.positionLights] == .allDay)
    #expect(winter.nights[.passengerCurrency] == .allDay)
    guard case .window(_, let ends?) = winter.nights[.night] else {
      Issue.record("Civil twilight still bounds 14 CFR 1.1 night in polar night")
      return
    }
    #expect(ends.timeIntervalSince(winter.end) < 86_400)

    let summer = try Self.day("2026-06-21", at: Self.utqiagvik, zone: "America/Anchorage")
    #expect(summer.sun.state == .staysAbove)
    #expect(summer.twilight[.civil]?.state == .staysAbove)
    #expect(summer.nights.values.allSatisfy { $0 == .none })
  }

  @Test
  func `gives local calendar days across the date line and a daylight-saving change`() throws {
    var fiji = Calendar(identifier: .gregorian)
    fiji.timeZone = try #require(TimeZone(identifier: "Pacific/Fiji"))
    let days = try DaylightTool.localDays(starting: "2026-12-13", count: 2, calendar: fiji)
    #expect(
      days.map(\.start) == [
        Self.instant("2026-12-12T12:00:00Z"), Self.instant("2026-12-13T12:00:00Z")
      ])

    var pacific = Calendar(identifier: .gregorian)
    pacific.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
    let fallBack = try DaylightTool.localDays(starting: "2026-11-01", count: 1, calendar: pacific)
    #expect(fallBack.first?.duration == TimeInterval(25 * 3_600))
    #expect(throws: (any Error).self) {
      try DaylightTool.localDays(starting: "2026-02-30", count: 1, calendar: pacific)
    }
  }

  private static func day(_ date: String, at point: GeoPoint, zone: String) throws -> DaylightDay {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: zone))
    let interval = try #require(
      try DaylightTool.localDays(starting: date, count: 1, calendar: calendar).first)
    return try Daylight(at: point, groundElevationMeters: 0, metersAboveGround: 0)
      .day(from: interval.start, to: interval.end)
  }

  private static func instant(_ text: String) -> Date? { ISO8601Timestamp.parse(text) }
}
