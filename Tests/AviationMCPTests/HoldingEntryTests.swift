import Testing

@testable import AviationMCP

@Suite
struct `Holding entry` {
  private typealias Entry = HoldingEntry.Entry

  @Test
  func `divides a right-turn hold's approaches at the 70° line and the inbound course`() {
    let hold = HoldingEntry(inboundCourseDeg: 360, turn: .right)
    let expected: [Double: (entry: Entry, alternative: Entry?)] = [
      90: (.direct, nil), 150: (.teardrop, nil), 200: (.parallel, nil), 300: (.direct, nil),
      112: (.teardrop, .direct), 178: (.teardrop, .parallel), 288: (.parallel, .direct)
    ]
    for (heading, entries) in expected {
      let found = hold.entry(headingToFixDeg: heading)
      #expect(found.entry == entries.entry, "\(heading)°")
      #expect(found.alternative == entries.alternative, "\(heading)°")
    }
    #expect(hold.teardropHeadingDeg == 150)
    #expect(hold.sectors[.teardrop]?.from == 110)
    #expect(hold.sectors[.parallel]?.to == 290)
  }

  @Test
  func `mirrors the sectors for a left-turn hold`() {
    let hold = HoldingEntry(inboundCourseDeg: 90, turn: .left)
    #expect(hold.entry(headingToFixDeg: 0).entry == .direct)
    #expect(hold.entry(headingToFixDeg: 320).entry == .teardrop)
    #expect(hold.entry(headingToFixDeg: 250).entry == .parallel)
    #expect(hold.teardropHeadingDeg == 300)
    #expect(hold.sectors[.teardrop]?.from == 270)
  }

  @Test
  func `bands holding speeds by altitude under each set of rules`() {
    #expect(HoldingLimits.maximumSpeed(altitudeFt: 6_000, rules: .faa) == .knots(200))
    #expect(HoldingLimits.maximumSpeed(altitudeFt: 6_001, rules: .faa) == .knots(230))
    #expect(HoldingLimits.maximumSpeed(altitudeFt: 14_001, rules: .faa) == .knots(265))
    #expect(HoldingLimits.maximumSpeed(altitudeFt: 14_000, rules: .icao) == .knots(230))
    #expect(HoldingLimits.maximumSpeed(altitudeFt: 34_001, rules: .icao) == .mach(0.83))
    #expect(HoldingLimits.legMinutes(altitudeFt: 14_000) == 1)
    #expect(HoldingLimits.legMinutes(altitudeFt: 14_001) == 1.5)
  }
}
