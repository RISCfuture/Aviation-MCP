import AircraftPerformance
import Foundation
import Testing

@testable import AviationMCP

/// Holds the aircraft list the website and the documentation show to the packages the server is
/// built with.
///
/// Run with `UPDATE_AIRCRAFT_LIST=1` to write the list instead of checking it.
@Suite
struct `Published aircraft list` {
  private static let repository = URL(filePath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  private static let siteData = repository.appending(path: "site/src/aircraft.json")
  private static let document = repository.appending(path: "docs/aircraft.md")
  private static let isUpdating =
    ProcessInfo.processInfo.environment["UPDATE_AIRCRAFT_LIST"] != nil

  @Test
  func `matches the catalogue`() throws {
    let aircraft = try AircraftCatalog.bundled.aircraftTypes.map { type in
      try ListedAircraft(AircraftCatalog.bundled.package(type))
    }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    if Self.isUpdating {
      try (encoder.encode(aircraft) + Data("\n".utf8)).write(to: Self.siteData)
      try ListedAircraft.markdown(aircraft).write(
        to: Self.document, atomically: true, encoding: .utf8)
    }
    let published = try JSONDecoder().decode(
      [ListedAircraft].self, from: Data(contentsOf: Self.siteData))
    #expect(published == aircraft, "Rewrite the list with UPDATE_AIRCRAFT_LIST=1.")
    #expect(
      try String(contentsOf: Self.document, encoding: .utf8) == ListedAircraft.markdown(aircraft),
      "Rewrite the list with UPDATE_AIRCRAFT_LIST=1.")
  }
}

/// An aircraft type with the kinds of figures some configuration of it has.
private struct ListedAircraft: Codable, Equatable {
  /// The kinds of figures, by what the list calls them, with the identities that show each.
  private static let kinds: KeyValuePairs<String, Set<Identity>> = [
    "takeoff": [.takeoffGroundRoll, .takeoffDistanceOverObstacle, .takeoffFieldLength],
    "takeoff climb": [.takeoffClimbGradient, .takeoffClimbRate],
    "enroute climb": [.climbClimbGradient, .climbClimbRate],
    "time, fuel and distance to climb": [
      .climbClimbTime, .climbClimbFuel, .climbClimbDistance
    ],
    "landing": [.landingGroundRoll, .landingDistanceOverObstacle, .landingFieldLength],
    "approach speed": [.landingSpeedVref, .landingSpeedApproach],
    "go-around climb": [.goAroundClimbGradient, .goAroundClimbRate]
  ]
  private static let contaminatedRunways = "wet or contaminated runways"

  let type: String
  let title: String
  /// The airframe models the type covers, as its manuals name them.
  let models: [String]
  let configurations: Int
  let manuals: [Manual]
  let figures: [String]

  init(_ package: PerformancePackage) throws {
    type = package.id.rawValue
    title = package.title
    models = package.models
    configurations = package.configurations.count
    let aircraft = try package.configurations.map {
      try Aircraft(package: package, configuration: $0.id)
    }
    manuals = aircraft.flatMap(\.documents).reduce(into: []) { manuals, document in
      let manual = Manual(document)
      if !manuals.contains(manual) { manuals.append(manual) }
    }
    let identities = aircraft.reduce(into: Set<Identity>()) { $0.formUnion($1.identities) }
    figures =
      Self.kinds.filter { !$0.value.isDisjoint(with: identities) }.map(\.key)
      + (aircraft.contains { PerformanceCapability.capabilities(of: $0).contains(.contamination) }
        ? [Self.contaminatedRunways] : [])
  }

  static func markdown(_ aircraft: [Self]) -> String {
    let rows = aircraft.map {
      "| \($0.title) | `\($0.type)` | \($0.configurations) | \($0.figures.joined(separator: "; ")) |"
    }
    return """
      # Aircraft with performance data

      The \(aircraft.count) aircraft types of the takeoff, landing, climb and takeoff-limit tools.
      Pass a type as `aircraft.type`. The manuals column counts the combinations of a manual and its
      supplements; `aircraft_catalog` describes each one. Figures are listed where at least one of
      them has any.

      <!-- Written by the "Published aircraft list" test from the aircraft packages. -->
      <!-- markdownlint-disable MD013 -->

      | Aircraft | Type | Manuals | Figures |
      | --- | --- | --- | --- |
      \(rows.joined(separator: "\n"))

      """
  }

  /// A manual or supplement some configuration of the type reads.
  struct Manual: Codable, Equatable {
    let title: String
    let partNumber: String
    let revision: String
    let isSupplement: Bool

    init(_ document: DocumentInfo) {
      title = document.title
      partNumber = document.partNumber
      revision = document.revision
      isSupplement = document.kind == .supplement
    }
  }
}
