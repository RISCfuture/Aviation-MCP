import Foundation
import MCP
import Testing

@testable import AviationMCP

@Suite
struct `Runway wind components` {

  @Test
  func `resolves a right crosswind as positive and a variable wind as a full tailwind`() {
    let quartering = SurfaceWind(fromTrueDeg: 330, speedKt: 20, gustKt: nil)
      .components(runwayTrueDeg: 300)
    #expect(abs(quartering.headwindKt - 17.32) < 0.01)
    #expect(abs(quartering.crosswindKt - 10) < 0.01)
    let variable = SurfaceWind(fromTrueDeg: nil, speedKt: 6, gustKt: nil)
      .components(runwayTrueDeg: 120)
    #expect(abs(variable.headwindKt + 6) < 0.01)
    #expect(abs(variable.crosswindKt) < 0.01)
  }

  @Test
  func `ranks the most headwind first, then the least crosswind`() {
    let headings = [("12", 140.0), ("30", 320.0), ("25", 260.0)].map {
      RunwayEndHeading(runway: $0, trueDeg: $1, magneticDeg: $1, basis: .published)
    }
    let ranked = RunwayWindEnd.ranked(
      headings, wind: SurfaceWind(fromTrueDeg: 290, speedKt: 10, gustKt: 18))
    #expect(ranked.map(\.heading.runway) == ["30", "25", "12"])
    #expect(abs((ranked.first?.gust?.headwindKt ?? 0) - 18 * cos(.pi / 6)) < 0.01)
  }

  @Test
  func `takes a published heading, then thresholds, then magnetic heading, then runway number`()
    throws
  {
    // San Carlos on 2025-06-01, where the variation is about 13° east.
    let variation = try MagneticVariation(
      at: GeoPoint(latitude: 37.5119, longitude: -122.2495),
      on: Date(timeIntervalSince1970: 1_748_736_000))
    let ends = RunwayEndHeading.ends(
      of: [
        "runways": [
          [
            "ends": [
              ["identifier": "12", "heading_true_deg": 138, "heading_magnetic_deg": 123],
              ["identifier": "30", "heading_magnetic_deg": 303]
            ]
          ],
          [
            "ends": [
              ["identifier": "09", "threshold": Self.point(-122.26, 37.51)],
              ["identifier": "27", "threshold": Self.point(-122.24, 37.51)]
            ]
          ],
          ["ends": [["identifier": "18L"], ["identifier": "H1"]]]
        ]
      ], variation: variation)
    let byName = Dictionary(uniqueKeysWithValues: ends.map { ($0.runway, $0) })
    #expect(byName["12"]?.basis == .published)
    #expect(byName["12"]?.magneticDeg == 123)
    #expect(byName["30"]?.basis == .magnetic)
    #expect(abs((byName["30"]?.trueDeg ?? 0) - (303 + variation.declinationDeg)) < 0.01)
    #expect(byName["09"]?.basis == .thresholds)
    #expect(abs((byName["09"]?.trueDeg ?? 0) - 90) < 0.1)
    #expect(byName["18L"]?.basis == .designator)
    #expect(byName["18L"]?.magneticDeg == 180)
    #expect(byName["H1"] == nil)
  }

  private static func point(_ longitude: Double, _ latitude: Double) -> Value {
    ["type": "Point", "coordinates": [.double(longitude), .double(latitude)]]
  }
}
