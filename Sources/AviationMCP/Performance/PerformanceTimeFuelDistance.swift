import AircraftPerformance
import Foundation
import MCP
import MeasurementKit

extension PerformanceTools {
  private static let timeFuelDistanceNote =
    "What the manual gives between the two pressure altitudes in still air. Its allowance for air "
    + "warmer than standard is included where it prints one; the fuel it adds for start, taxi and "
    + "takeoff is not."
  private static let leanOfPeak: AxisValue = "lean-of-peak"
  private static let climbTotals: Set<Identity> = [
    .climbClimbTime, .climbClimbFuel, .climbClimbDistance
  ]

  /// The time, fuel and distance to climb between two levels, and the same lean of peak where the
  /// aircraft has figures for it.
  static func timeFuelDistance(
    _ aircraft: PerformanceAircraft, loadout: Loadout, from bottom: ClimbLevel, to top: ClimbLevel,
    figures: inout FigureEncoder
  ) throws -> [String: MCP.Value] {
    let published = climbTotals.intersection(aircraft.aircraft.identities)
    guard !published.isEmpty else { return [:] }
    var fields = [
      "time_fuel_distance_to_climb": climbTotals(
        "time_fuel_distance_to_climb", aircraft, .init(loadout: loadout, from: bottom, to: top),
        figures: &figures)
    ]
    let technique = try aircraft.aircraft.options(for: published, given: loadout.choices)
      .first { $0.variation.axis == .climbTechnique }
    guard technique?.availableValues.contains(leanOfPeak) == true,
      loadout.choices[.climbTechnique] == nil
    else { return fields }
    var lean = loadout
    lean.choices = lean.choices.merging([.climbTechnique: ChosenValues(leanOfPeak)])
    fields["time_fuel_distance_to_climb_lean_of_peak"] = climbTotals(
      "time_fuel_distance_to_climb_lean_of_peak", aircraft,
      .init(loadout: lean, from: bottom, to: top), figures: &figures)
    return fields
  }

  private static func climbTotals(
    _ name: String, _ aircraft: PerformanceAircraft, _ request: ClimbSegmentRequest,
    figures: inout FigureEncoder
  ) -> MCP.Value {
    let climb = aircraft.calculator.timeFuelDistanceToClimb(request)
    let identities = aircraft.aircraft.identities
    var fields: [String: MCP.Value] = [
      "from_pressure_altitude_ft": pressureAltitudeFt(request.bottom),
      "to_pressure_altitude_ft": pressureAltitudeFt(request.top),
      "notes": PerformanceJSON.notes(climb.notes), "note": .string(timeFuelDistanceNote)
    ]
    fields["questions"] = PerformanceJSON.questions(climb.questions)
    if identities.contains(.climbClimbTime) {
      fields["time_min"] = figures.encode(
        climb.time, "\(name) time_min", in: .minutes, notes: climb.notes)
    }
    if identities.contains(.climbClimbFuel) {
      if climb.fuelMass.figure != nil {
        fields["fuel_lb"] = figures.encode(
          climb.fuelMass, "\(name) fuel_lb", in: .pounds, notes: climb.notes)
      } else {
        fields["fuel_gal"] = figures.encode(
          climb.fuelVolume, "\(name) fuel_gal", in: .gallons, notes: climb.notes)
      }
    }
    if identities.contains(.climbClimbDistance) {
      fields["distance_nm"] = figures.encode(
        climb.distance, "\(name) distance_nm", in: .nauticalMiles, notes: climb.notes)
    }
    return .object(fields)
  }

  private static func pressureAltitudeFt(_ level: ClimbLevel) -> MCP.Value {
    let altitude =
      level.conditions.hasAltimeterSetting
      ? level.conditions.pressureAltitude(elevation: level.altitude) : level.altitude
    return .double(altitude.converted(to: .feet).value.rounded())
  }
}
