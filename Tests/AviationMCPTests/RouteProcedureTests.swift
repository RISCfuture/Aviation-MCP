import Foundation
import MCP
import Testing

@testable import AviationMCP

extension `Route assembly` {
  static let departureNavigation = [
    point("KTST", 37, -122, kind: "airport", data: ["faa_lid": "TST"]), point("ZZZ", 36, -120)
  ]

  static let departures = [
    procedure("left", "departure", transition: "RW28L", [.fix("RW28L", 37.0, -122.01)]),
    procedure("right", "departure", transition: "RW28R", [.fix("RW28R", 37.01, -122.01)]),
    procedure("common", "departure", transition: nil, [nil, .fix("JOIN", 36.9, -121.8)]),
    procedure(
      "exit", "departure", transition: "AVE", [.fix("JOIN", 36.9, -121.8), .fix("AVE", 36.5, -121)])
  ]

  @Test
  func `orders a departure runway, common, en route and omits an unchosen runway transition`()
    throws
  {
    let navigation = Self.departureNavigation
    let departures = Self.departures
    var request = try RouteAssembly(
      words: try RouteGrammar.parse("TST TEST1 AVE ZZZ"), navigation: navigation)
    #expect(request.procedureRequests.map(\.type) == ["departure"])
    #expect(request.procedureRequests.first?.identifier == "TEST1")
    #expect(request.procedureRequests.first?.airportCodes.sorted() == ["KTST", "TST"])
    request.procedureUnavailability = "CIFP release 2026-11-05 expired."
    try request.assemble()
    #expect(request.elements[1]["kind"] == "unresolved")
    #expect(request.elements[1]["reason"]?.stringValue?.contains("expired") == true)

    let chosen = try Self.assemble(
      "KTST TEST1 AVE ZZZ", navigation, departures: departures, departureRunway: "28R")
    // The common route's first leg has no fix, so the path breaks after the runway transition.
    #expect(
      chosen.runs.map { $0.map(\.identifier) } == [["KTST", "RW28R"], ["JOIN", "AVE", "ZZZ"]])
    #expect(chosen.gaps.count == 1)
    #expect(chosen.gaps.first?.objectValue?["path_terminator"] == "VA")
    #expect(chosen.elements[1]["runway_transition"] == "RW28R")
    #expect(chosen.elements[1]["enroute_transition"] == "AVE")
    #expect(chosen.elements[2]["resolution"] == "anchored")
    #expect(chosen.elements[2]["kind"] == "procedure_fix")
    #expect(chosen.usedProcedures)
    #expect(chosen.warnings.isEmpty)

    let unchosen = try Self.assemble("KTST TEST1 AVE ZZZ", navigation, departures: departures)
    #expect(unchosen.runs.map { $0.map(\.identifier) } == [["KTST"], ["JOIN", "AVE", "ZZZ"]])
    #expect(unchosen.elements[1]["runway_transition"] == nil)
    #expect(unchosen.warnings.contains { $0.contains("departure_runway") })

  }

  @Test
  func `takes a departure runway from the route and leaves by a direct leg off its transitions`()
    throws
  {
    let navigation = Self.departureNavigation
    let departures = Self.departures
    // A runway written after the origin chooses the transition, as the argument does.
    let written = try Self.assemble("KTST 28R.TEST1.AVE ZZZ", navigation, departures: departures)
    #expect(
      written.elements.map { $0["kind"] } == [
        "airport", "runway", "departure", "procedure_fix", "fix"
      ])
    #expect(written.elements[2]["runway_transition"] == "RW28R")
    #expect(
      written.runs.map { $0.map(\.identifier) } == [["KTST", "RW28R"], ["JOIN", "AVE", "ZZZ"]])
    #expect(throws: ToolInputError.self) {
      try Self.assemble(
        "KTST 28R TEST1 AVE ZZZ", navigation, departures: departures, departureRunway: "28L")
    }
    // A runway beside anything but a departure or arrival is not a route element.
    let stray = try Self.assemble("KTST 28R AVE ZZZ", navigation + [Self.point("AVE", 36.5, -121)])
    #expect(stray.elements[1]["kind"] == "unresolved")

    let direct = try Self.assemble(
      "KTST TEST1 ZZZ", navigation, departures: departures, departureRunway: "28L")
    #expect(direct.runs.last?.map(\.identifier) == ["JOIN", "ZZZ"])
    #expect(direct.warnings.contains { $0.contains("not one of its transitions (AVE)") })
  }
  @Test
  func `orders an arrival en route, common, runway and anchors its transition fix`() throws {
    let navigation = [
      Self.point("KDST", 35, -118, kind: "airport"), Self.point("AAA", 37, -122),
      Self.point("ENTR", 36, -120, id: "one"), Self.point("ENTR", 10, 10, id: "two")
    ]
    let arrivals = [
      Self.procedure(
        "entry", "arrival", transition: "ENTR",
        [.fix("ENTR", 36.0, -120.0), .fix("MERGE", 35.5, -119)]),
      Self.procedure(
        "common", "arrival", transition: nil,
        [.fix("MERGE", 35.5, -119.0), .fix("LAST", 35.2, -118.4)]),
      Self.procedure("runway", "arrival", transition: "ALL", [.fix("LAST", 35.2, -118.4), nil])
    ]
    let arrival = try Self.assemble("AAA ENTR STAR1 KDST", navigation, arrivals: arrivals)
    #expect(
      arrival.runs.map { $0.map(\.identifier) } == [["AAA", "ENTR", "MERGE", "LAST"], ["KDST"]])
    #expect(arrival.elements[1]["resolution"] == "anchored")
    #expect(arrival.elements[2]["kind"] == "arrival")
    #expect(arrival.elements[2]["runway_transition"] == "ALL")
    #expect(arrival.runs[0].map(\.viaKind) == ["direct", "direct", "arrival", "arrival"])
    #expect(arrival.gaps.count == 1)

    // With no common route and no transition named, the runway transition is flown alone.
    let runwayOnly = try Self.assemble(
      "AAA STAR1 KDST", navigation, arrivals: [arrivals[0], arrivals[2]])
    #expect(runwayOnly.runs.map { $0.map(\.identifier) } == [["AAA", "LAST"], ["KDST"]])
    #expect(runwayOnly.elements[1]["runway_transition"] == "ALL")
    #expect(runwayOnly.warnings.contains { $0.contains("not one of its transitions (ENTR)") })
    let nothing = try Self.assemble("AAA STAR1 KDST", navigation, arrivals: [arrivals[0]])
    #expect(nothing.elements[1]["kind"] == "unresolved")

    // The fix the common route starts at is the arrival's own, however many records share its
    // name.
    let merge = [
      Self.point("MERGE", 35.5, -119, id: "near"), Self.point("MERGE", 10, 10, id: "far")
    ]
    let joined = try Self.assemble(
      "AAA MERGE STAR1 KDST", navigation + merge, arrivals: [arrivals[1], arrivals[2]])
    #expect(joined.elements[1]["resolution"] == "anchored")
    #expect(joined.elements[1]["anchor"] == "STAR1")
    #expect(joined.runs.map { $0.map(\.identifier) } == [["AAA", "MERGE", "LAST"], ["KDST"]])
    #expect(joined.runs[0].map(\.viaKind) == ["direct", "direct", "arrival"])
    #expect(joined.warnings.isEmpty)
    let unjoined = try Self.assemble("AAA MERGE KDST", navigation + merge)
    #expect(unjoined.elements[1]["kind"] == "unresolved")

    // Without the arrival to anchor it, the duplicated transition fix stays ambiguous.
    let unanchored = try Self.assemble("AAA ENTR KDST", navigation)
    #expect(unanchored.elements[1]["kind"] == "unresolved")
  }
  @Test
  func `leaves an airway or procedure with withheld geometry unresolved`() throws {
    var withheld = Self.v25
    withheld = RouteRecord(
      id: withheld.id, kind: withheld.kind, identifier: withheld.identifier, name: withheld.name,
      data: withheld.data.merging(["geometry_scope": "unavailable_due_to_parse_errors"]) { $1 },
      position: nil)
    let navigation = [
      Self.point("SNS", 36.66, -121.6, kind: "navaid"), Self.point("PRB", 35.67, -120.63),
      withheld
    ]
    let airway = try Self.assemble("SNS V25 PRB", navigation)
    #expect(airway.elements.map { $0["kind"] } == ["navaid", "unresolved", "fix"])
    #expect(airway.elements[1]["reason"]?.stringValue?.contains("parsing errors") == true)
    // Its surviving points are not joined: MID never appears and the path is split.
    #expect(airway.runs.map { $0.map(\.identifier) } == [["SNS"], ["PRB"]])
    #expect(airway.isBroken)

    let airport = Self.point("KDST", 35, -118, kind: "airport")
    var entry = Self.procedure(
      "entry", "arrival", transition: "ENTR",
      [.fix("ENTR", 36.0, -120.0), .fix("LAST", 35.2, -118.4)])
    entry = RouteRecord(
      id: entry.id, kind: entry.kind, identifier: entry.identifier, name: entry.name,
      data: entry.data.merging(["geometry_scope": "unavailable_due_to_parse_errors"]) { $1 },
      position: nil)
    let arrival = try Self.assemble(
      "AAA ENTR STAR1 KDST",
      [airport, Self.point("AAA", 37, -122), Self.point("ENTR", 36, -120)], arrivals: [entry])
    #expect(arrival.elements.map { $0["kind"] } == ["fix", "fix", "unresolved", "airport"])
    #expect(arrival.runs.map { $0.map(\.identifier) } == [["AAA", "ENTR"], ["KDST"]])
    #expect(!arrival.usedProcedures)
    let departure = try Self.assemble(
      "KDST STAR1 ENTR AAA", [airport, Self.point("AAA", 37, -122), Self.point("ENTR", 36, -120)],
      departures: [entry])
    #expect(departure.elements[1]["kind"] == "unresolved")
    #expect(departure.runs.map { $0.map(\.identifier) } == [["KDST"], ["ENTR", "AAA"]])
  }

  @Test
  func `draws only tracks to fixes and splits the path at every other leg`() throws {
    let navigation = [
      Self.point("KDST", 35, -118, kind: "airport"), Self.point("AAA", 37, -122)
    ]
    func arrival(_ terminators: [Int: String]) throws -> RouteAssembly {
      try Self.assemble(
        "AAA STAR1 KDST", navigation,
        arrivals: [
          Self.procedure(
            "common", "arrival", transition: nil,
            [.fix("ONE", 36.0, -120.0), .fix("TWO", 35.6, -119.2), .fix("LAST", 35.2, -118.4)],
            terminators: terminators)
        ])
    }
    let tracks = try arrival([0: "IF"])
    #expect(tracks.runs.map { $0.map(\.identifier) } == [["AAA", "ONE", "TWO", "LAST", "KDST"]])
    #expect(tracks.gaps.isEmpty && !tracks.isBroken)

    // FM: from LAST on a course until told otherwise, so nothing joins LAST to the airport.
    let manual = try Self.assemble(
      "AAA STAR1 KDST", navigation,
      arrivals: [
        Self.procedure(
          "common", "arrival", transition: nil,
          [.fix("ONE", 36.0, -120.0), .fix("LAST", 35.2, -118.4), .fix("LAST", 35.2, -118.4)],
          terminators: [2: "FM"])
      ])
    #expect(manual.runs.map { $0.map(\.identifier) } == [["AAA", "ONE", "LAST"], ["KDST"]])
    #expect(manual.gaps.count == 1)
    #expect(manual.gaps.first?.objectValue?["path_terminator"] == "FM")
    #expect(manual.isBroken)

    // An arc or a course to a fix ends there, but the way to it is not a straight track.
    for terminator in ["RF", "AF", "CF", "DF"] {
      let curved = try arrival([1: terminator])
      #expect(curved.runs.map { $0.map(\.identifier) } == [["AAA", "ONE"], ["TWO", "LAST", "KDST"]])
      #expect(curved.gaps.first?.objectValue?["path_terminator"] == .string(terminator))
    }
    // A leg of a kind the tool does not know is cut off on both sides.
    let unknown = try arrival([1: "ZZ"])
    #expect(
      unknown.runs.map { $0.map(\.identifier) } == [["AAA", "ONE"], ["TWO"], ["LAST", "KDST"]])
    // A hold at the fix the path has already reached changes nothing.
    let hold = try Self.assemble(
      "AAA STAR1 KDST", navigation,
      arrivals: [
        Self.procedure(
          "common", "arrival", transition: nil,
          [.fix("ONE", 36.0, -120.0), .fix("ONE", 36.0, -120.0), .fix("LAST", 35.2, -118.4)],
          terminators: [1: "HF"])
      ])
    #expect(hold.runs.map { $0.map(\.identifier) } == [["AAA", "ONE", "LAST", "KDST"]])
    #expect(hold.gaps.isEmpty)
  }
}
