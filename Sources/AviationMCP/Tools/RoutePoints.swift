import Foundation
import MCP

extension RouteAssembly {
  mutating func point(_ position: Int) throws {
    let index = significant[position]
    guard let name = name(at: position) else { return }
    let endpoint = position == 0 || position == significant.count - 1
    let (candidates, selected) = try choose(
      pointCandidates(name, endpoint: endpoint), at: index)
    guard let record = candidates.first else {
      unresolve(index, reason: missingReason(name, position: position))
      return
    }
    guard candidates.count == 1 else {
      unresolve(
        index,
        reason: "\(name) matches \(candidates.count) records; choose one with selections.",
        candidates: candidates)
      return
    }
    guard let location = record.position else {
      unresolve(index, reason: "\(name) has no published position.")
      return
    }
    elements[index] = element(
      index, kind: record.kind,
      [
        "identifier": .string(record.identifier), "name": .string(record.name),
        "record_id": .string(record.id), "resolution": selected ? "selected" : "unique",
        "position": Self.geoJSON(location)
      ])
    emit(RoutePoint(identifier: name, kind: record.kind, position: location, element: index))
  }

  private func missingReason(_ name: String, position: Int) -> String {
    if navigation.contains(where: { $0.kind == "airport" && $0.airportCodes.contains(name) }) {
      return "\(name) is an airport; airports are accepted only as the first or last element."
    }
    if !airways(name).isEmpty {
      return "\(name) is an airway; an airway must lie between two points."
    }
    let besideAirport =
      (position == departurePosition && origin != nil)
      || (position == arrivalPosition && destination != nil)
    if besideAirport, let procedureUnavailability {
      return "\(name) is not a fix, navaid or airway in the effective NASR cycle, and "
        + "departures and arrivals cannot be matched: \(procedureUnavailability)"
    }
    return "\(name) is not in the effective FAA data, which covers the United States only."
  }

  mutating func placeBearingDistance(
    _ index: Int, place: String, bearing: Double, distance: Double
  ) throws {
    let (navaids, selected) = try choose(
      navigation.filter {
        $0.kind == "navaid" && $0.identifier.uppercased() == place && !$0.isTestFacility
      }, at: index)
    guard let navaid = navaids.first else {
      let isFix = navigation.contains { $0.kind == "fix" && $0.identifier.uppercased() == place }
      unresolve(
        index,
        reason: isFix
          ? "\(place) is a fix. A place, bearing and distance needs a navaid, because NASR "
            + "publishes the magnetic variation that converts the bearing to true only for navaids."
          : "\(place) is not a navaid in the effective FAA data, which covers the United "
            + "States only.")
      return
    }
    guard navaids.count == 1 else {
      unresolve(
        index,
        reason: "\(place) matches \(navaids.count) navaids; choose one with selections.",
        candidates: navaids)
      return
    }
    guard let origin = navaid.position,
      let variation = navaid.data["magnetic_variation_deg"]?.number
    else {
      unresolve(
        index,
        reason: "\(place) publishes no magnetic variation or position, so its magnetic bearing "
          + "cannot be converted to a true course.")
      return
    }
    let course = Geodesy.normalizedCourse(bearing + variation)
    let location = Geodesy.destination(from: origin, courseDeg: course, distanceNM: distance)
    elements[index] = element(
      index, kind: "place_bearing_distance",
      [
        "identifier": .string(navaid.identifier), "name": .string(navaid.name),
        "record_id": .string(navaid.id), "resolution": selected ? "selected" : "unique",
        "bearing_magnetic_deg": .double(bearing), "magnetic_variation_deg": .double(variation),
        "course_true_deg": .double(course), "distance_nm": .double(distance),
        "position": Self.geoJSON(location)
      ])
    emit(
      RoutePoint(
        identifier: label(index), kind: "place_bearing_distance", position: location,
        element: index))
  }
}
