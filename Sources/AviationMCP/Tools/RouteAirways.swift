import Foundation
import MCP

/// The stretch of one airway the route flies, between two of its points.
private struct AirwaySpan {
  /// The airway as the route writes it.
  let name: String
  let record: RouteRecord
  let entry: String
  let exit: String
  /// Where the entry and exit stand in the airway's published segments.
  let start: Int
  let end: Int

  func position(at segment: Int) -> GeoPoint? {
    record.segments[segment]["position"].flatMap(GeoPoint.init(geoJSON:))
  }
}

/// Why an airway cannot be flown between the elements either side of it.
private struct AirwayRejection: Error {
  let reason: String
  var candidates: [RouteRecord] = []
}

extension RouteAssembly {
  mutating func airway(_ position: Int, _ name: String) throws {
    let entry = entry(of: position)
    junction = nil
    junctionPosition = nil
    let (records, selected) = try choose(airways(name), at: significant[position])
    do {
      let span = try span(of: name, at: position, records: records, entry: entry)
      fly(span, at: position, selected: selected)
    } catch let rejection as AirwayRejection {
      try failAirway(position, reason: rejection.reason, candidates: rejection.candidates)
    }
  }

  /// The point the route reaches just before the airway at `position`, and where the route
  /// already places it: the previous airway's junction, or the element before the airway when
  /// something else resolved it.
  private func entry(of position: Int) -> (name: String?, position: GeoPoint?) {
    isAirway(position - 1)
      ? (junction, junctionPosition)
      : (name(at: position - 1), reachedPosition(significant[position - 1]))
  }

  /// The one airway named `name` that runs between the points the route reaches before and
  /// after it.
  private func span(
    of name: String, at position: Int, records: [RouteRecord],
    entry: (name: String?, position: GeoPoint?)
  ) throws -> AirwaySpan {
    let exit = try exit(of: name, at: position, records: records)
    guard let entryName = entry.name, let exit else {
      throw AirwayRejection(
        reason: isAirway(position - 1)
          ? "The airway before \(name) is unresolved, so their junction is unknown."
          : "\(name) must lie between two fixes, navaids or airways.")
    }
    let matches = records.filter {
      !$0.segmentIndices(of: entryName).isEmpty && !$0.segmentIndices(of: exit).isEmpty
    }
    guard let record = matches.first else {
      throw AirwayRejection(reason: "\(name) does not contain both \(entryName) and \(exit).")
    }
    guard matches.count == 1 else {
      throw AirwayRejection(
        reason: "\(matches.count) airways named \(name) contain \(entryName) and \(exit); "
          + "choose one with selections.",
        candidates: matches)
    }
    let span = try Self.locate(name, record: record, entry: entryName, exit: exit)
    guard !Self.isDifferentPoint(entry.position, span.position(at: span.start)) else {
      throw AirwayRejection(
        reason: "\(entryName) on \(name) is a different point from the \(entryName) the route "
          + "reaches before it; they share only the identifier.")
    }
    return span
  }

  /// The point the route leaves the airway at `position`: the element after it, or the one
  /// point the airway shares with the airway that follows.
  private func exit(of name: String, at position: Int, records: [RouteRecord]) throws -> String? {
    guard isAirway(position + 1), let next = self.name(at: position + 1) else {
      return self.name(at: position + 1)
    }
    let shared = Self.sharedPoints(records, airways(next))
    guard shared.count == 1 else {
      throw AirwayRejection(
        reason: "\(name) and \(next) share \(shared.count) points; name the fix where they join.")
    }
    return shared[0]
  }

  /// Where the entry and exit stand on the airway, each of which must appear on it once.
  private static func locate(
    _ name: String, record: RouteRecord, entry: String, exit: String
  ) throws -> AirwaySpan {
    let starts = record.segmentIndices(of: entry)
    let ends = record.segmentIndices(of: exit)
    guard starts.count == 1, ends.count == 1, starts[0] != ends[0] else {
      throw AirwayRejection(
        reason: "\(entry) or \(exit) appears more than once on \(name); use get_airway to "
          + "inspect its sequence.")
    }
    guard !record.hasWithheldGeometry else {
      throw AirwayRejection(
        reason: "\(name) has source parsing errors, so its route geometry is unavailable.")
    }
    return AirwaySpan(
      name: name, record: record, entry: entry, exit: exit, start: starts[0], end: ends[0])
  }

  /// Emits the span's points and anchors the elements either side to it.
  private mutating func fly(_ span: AirwaySpan, at position: Int, selected: Bool) {
    let index = significant[position]
    let segments = span.record.segments
    elements[index] = element(
      index, kind: "airway",
      [
        "identifier": .string(span.record.identifier), "record_id": .string(span.record.id),
        "resolution": selected ? "selected" : "unique", "entry": .string(span.entry),
        "exit": .string(span.exit), "reversed": .bool(span.start > span.end)
      ])
    if !isAirway(position - 1) {
      anchor(significant[position - 1], to: span.name, segment: segments[span.start])
    }
    traverse(segments, from: span.start, to: span.end, airway: span.name, element: index)
    if isAirway(position + 1) {
      junction = span.exit
      junctionPosition = span.position(at: span.end)
    } else {
      let following = significant[position + 1]
      anchor(following, to: span.name, segment: segments[span.end])
      handled.insert(following)
    }
  }

  /// Emits an airway's points in travel order, breaking the path at a published gap or a point
  /// without a position.
  private mutating func traverse(
    _ segments: [[String: Value]], from start: Int, to end: Int, airway: String, element: Int
  ) {
    let forward = start < end
    let order = forward ? Array(start...end) : Array((end...start).reversed())
    var unusable = false
    for (step, current) in order.enumerated() {
      let location = segments[current]["position"].flatMap(GeoPoint.init(geoJSON:))
      var published: [String: Value] = [:]
      if step > 0 {
        let previous = order[step - 1]
        // A segment's fields describe the leg to the next point in published order.
        let leg = segments[min(previous, current)]
        let origin = segments[previous]["position"].flatMap(GeoPoint.init(geoJSON:))
        if leg["airway_gap"] == true || origin == nil || location == nil {
          gap([
            "element": .int(element), "via": .string(airway), "sequence": leg["sequence"],
            "reason": leg["airway_gap"] == true
              ? "The airway publishes a gap here."
              : "An airway point here has no resolved position."
          ])
        }
        unusable = unusable || leg["mea_unusable"] == true
        published = [
          "airway_direction": forward ? "published" : "reversed"
        ]
        published["published_distance_nm"] = leg["distance_to_next_nm"]
        published["published_course_magnetic_deg"] =
          leg[forward ? "course_magnetic_deg" : "opposite_course_magnetic_deg"]
        published["altitudes"] = leg["altitudes"]
      }
      guard let location else { continue }
      var point = RoutePoint(
        identifier: segments[current]["identifier"]?.stringValue ?? airway, kind: "airway_point",
        position: location, element: element)
      if step > 0 {
        point.via = airway
        point.viaKind = "airway"
        point.published = published
      }
      emit(point)
    }
    if unusable {
      warnings.append("\(airway) includes a segment whose MEA is unusable on this portion.")
    }
  }

  /// Records a word as resolved by the airway it lies on, unless it already resolved.
  private mutating func anchor(_ index: Int, to airway: String, segment: [String: Value]) {
    guard elements[index].isEmpty else { return }
    elements[index] = element(
      index, kind: "airway_point",
      [
        "identifier": segment["identifier"], "point_type": segment["point_type"],
        "resolution": "anchored", "anchor": .string(airway), "position": segment["position"]
      ])
  }

  private mutating func failAirway(
    _ position: Int, reason: String, candidates: [RouteRecord] = []
  ) throws {
    if elements[significant[position - 1]].isEmpty, !isAirway(position - 1) {
      try point(position - 1)
    }
    unresolve(significant[position], reason: reason, candidates: candidates)
  }

  private static func sharedPoints(_ first: [RouteRecord], _ second: [RouteRecord]) -> [String] {
    func identifiers(_ records: [RouteRecord]) -> Set<String> {
      Set(
        records.flatMap { $0.segments.compactMap { $0["identifier"]?.stringValue?.uppercased() } })
    }
    return identifiers(first).intersection(identifiers(second)).sorted()
  }
}
