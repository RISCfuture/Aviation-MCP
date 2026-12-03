import Foundation
import MCP

/// How a procedure leg relates to its fix. As in the published procedure geometry, only an
/// initial fix and a track to a fix are drawn; every other leg splits the path.
private enum LegShape {
  /// `IF` and `TF`: the path runs straight to the fix.
  case track
  /// The leg ends at its fix but reaches it along an arc, a course or a holding pattern.
  case endsAtFix
  /// The leg starts at its fix and ends somewhere unpublished, such as `FM`.
  case leavesFix
  case undetermined

  init(terminator: String?) {
    switch terminator {
    case "IF", "TF": self = .track
    case "AF", "CF", "DF", "RF", "HA", "HF": self = .endsAtFix
    case "FA", "FC", "FD", "FM", "HM", "PI": self = .leavesFix
    default: self = .undetermined
    }
  }
}

extension RouteAssembly {
  mutating func departure(_ position: Int, _ name: String) {
    let index = significant[position]
    let common = departures.filter { $0.transition == nil }
    let enroute = departures.filter { $0.transition != nil && !$0.isRunwayTransition }
    let next = self.name(at: position + 1)
    let exits = enroute.filter { $0.transition?.uppercased() == next }
    if let reason = Self.unflownReason(name, departures, common: common, transitions: exits) {
      unresolve(index, reason: reason)
      return
    }
    let runway = runwayTransition(
      departures.filter(\.isRunwayTransition), requested: flownDepartureRunway,
      argument: "departure_runway", procedure: name)
    // A departure with no common route is flown on its runway transition alone.
    let parts = [runway.record, common.first, exits.first].compactMap(\.self)
    guard !parts.isEmpty else {
      unresolve(index, reason: Self.transitionReason(name, enroute, placement: "follow"))
      return
    }
    usedProcedures = true
    if runway.skipped { interrupt() }
    emit(parts, procedure: name, kind: "departure", element: index)
    elements[index] = procedureElement(index, kind: "departure", parts: parts, enroute: exits.first)
    guard let next else { return }
    let following = significant[position + 1]
    let last = parts.last?.legs.last
    if exits.first != nil || last?["fix"]?.stringValue?.uppercased() == next {
      anchor(following, toProcedure: name, leg: last)
      handled.insert(following)
    } else if !enroute.isEmpty {
      warnings.append(
        "\(name) is left by a direct leg: \(next) is not one "
          + "of its transitions (\(Self.names(enroute))).")
    }
  }

  mutating func arrival(_ position: Int, _ name: String) throws {
    let index = significant[position]
    let previousIndex = significant[position - 1]
    let previous = self.name(at: position - 1)
    let common = arrivals.filter { $0.transition == nil }
    let enroute = arrivals.filter { $0.transition != nil && !$0.isRunwayTransition }
    let entries = enroute.filter { $0.transition?.uppercased() == previous }
    if let reason = Self.unflownReason(name, arrivals, common: common, transitions: entries) {
      try rejectArrival(at: position, reason: reason)
      return
    }
    let runway = runwayTransition(
      arrivals.filter(\.isRunwayTransition), requested: flownArrivalRunway,
      argument: "arrival_runway", procedure: name)
    // An arrival with no common route is flown on its runway transition alone.
    let parts = [entries.first, common.first, runway.record].compactMap(\.self)
    guard !parts.isEmpty else {
      try rejectArrival(
        at: position, reason: Self.transitionReason(name, enroute, placement: "precede"))
      return
    }
    let first = parts.first?.legs.first
    if let previous, entersElsewhere(first, than: previous, at: previousIndex) {
      unresolve(
        index,
        reason: "\(previous) on \(name) is a different point from the \(previous) the route "
          + "reaches before it; they share only the identifier.")
      return
    }
    usedProcedures = true
    emit(parts, procedure: name, kind: "arrival", element: index, joinedDirect: true)
    if runway.skipped { interrupt() }
    elements[index] = procedureElement(index, kind: "arrival", parts: parts, enroute: entries.first)
    if elements[previousIndex].isEmpty {
      anchor(previousIndex, toProcedure: name, leg: first)
    } else if entries.isEmpty, !enroute.isEmpty, let previous,
      first?["fix"]?.stringValue?.uppercased() != previous
    {
      warnings.append(
        "\(name) is joined by a direct leg: \(previous) is "
          + "not one of its transitions (\(Self.names(enroute))).")
    }
  }

  /// Whether an arrival's first leg names the element before it but places that fix away from
  /// where the route has already resolved it.
  private func entersElsewhere(
    _ leg: [String: Value]?, than previous: String, at previousIndex: Int
  ) -> Bool {
    guard leg?["fix"]?.stringValue?.uppercased() == previous else { return false }
    return Self.isDifferentPoint(
      reachedPosition(previousIndex), leg?["position"].flatMap(GeoPoint.init(geoJSON:)))
  }

  /// Leaves an arrival unresolved, resolving on its own the element before it that the
  /// arrival would have anchored.
  private mutating func rejectArrival(at position: Int, reason: String) throws {
    if elements[significant[position - 1]].isEmpty { try point(position - 1) }
    unresolve(significant[position], reason: reason)
  }

  /// Why a departure or arrival cannot be flown at all: geometry withheld for parse errors, or
  /// several published variants of its common route or of the transition the route names.
  private static func unflownReason(
    _ name: String, _ procedures: [RouteRecord], common: [RouteRecord], transitions: [RouteRecord]
  ) -> String? {
    if procedures.contains(where: \.hasWithheldGeometry) { return withheldReason(name) }
    if common.count > 1 || transitions.count > 1 { return variantsReason(name) }
    return nil
  }

  /// The runway transition to fly, or none when the runway is needed to choose one and was not
  /// supplied or matches no single transition.
  private mutating func runwayTransition(
    _ transitions: [RouteRecord], requested: String?, argument: String, procedure: String
  ) -> (record: RouteRecord?, skipped: Bool) {
    guard !transitions.isEmpty else { return (nil, false) }
    guard let requested else {
      if transitions.count == 1 { return (transitions[0], false) }
      warnings.append(
        "\(procedure) has runway transitions (\(Self.names(transitions))); supply \(argument) "
          + "to include one. The path omits the runway transition.")
      return (nil, true)
    }
    let matching = transitions.filter {
      RunwayName.matches($0.transition ?? "", requested: requested)
    }
    if matching.count == 1 { return (matching[0], false) }
    warnings.append(
      "\(procedure) has \(matching.count) runway transitions for runway \(requested) "
        + "(published: \(Self.names(transitions))). The path omits the runway transition.")
    return (nil, true)
  }

  /// Emits the fixes of a procedure's parts in order, breaking the path at each leg that has no
  /// published fix position. An arrival is joined by a direct leg, so the leg into its first
  /// fix is not the procedure's.
  private mutating func emit(
    _ parts: [RouteRecord], procedure: String, kind: String, element: Int,
    joinedDirect: Bool = false
  ) {
    var isFirst = joinedDirect
    for part in parts {
      for leg in part.legs {
        func gap(_ reason: String) {
          self.gap([
            "element": .int(element), "via": .string(procedure),
            "transition": part.transition.map(Value.string), "sequence": leg["sequence"],
            "path_terminator": leg["path_terminator"], "reason": .string(reason)
          ])
        }
        guard let location = leg["position"].flatMap(GeoPoint.init(geoJSON:)) else {
          gap("The leg has no published fix position.")
          continue
        }
        var point = RoutePoint(
          identifier: leg["fix"]?.stringValue ?? procedure, kind: "procedure_fix",
          position: location, element: element)
        if !isFirst {
          point.via = procedure
          point.viaKind = kind
        }
        isFirst = false
        let shape = LegShape(terminator: leg["path_terminator"]?.stringValue)
        // A leg that only passes over the point the path has already reached adds nothing.
        let repeatsLast = !breakPending && runs.last?.last.map { Self.coincide($0, point) } == true
        if shape != .track, shape != .leavesFix, !repeatsLast {
          gap(
            shape == .endsAtFix
              ? "The leg reaches its fix along an arc or a course, not a straight track."
              : "The leg's path cannot be determined from its fix.")
        }
        emit(point)
        if shape == .leavesFix || shape == .undetermined {
          gap("The leg leaves its fix on a course or heading with no published end point.")
        }
      }
    }
  }

  private func procedureElement(
    _ index: Int, kind: String, parts: [RouteRecord], enroute: RouteRecord?
  ) -> [String: Value] {
    element(
      index, kind: kind,
      [
        "identifier": parts.first.map { .string($0.identifier) },
        "airport": parts.first?.data["airport"], "resolution": "unique",
        "record_ids": .array(parts.map { .string($0.id) }),
        "runway_transition": parts.first(where: \.isRunwayTransition)?.transition.map(Value.string),
        "enroute_transition": enroute?.transition.map(Value.string)
      ])
  }

  /// Records a word as resolved by the procedure whose transition or end fix it names.
  private mutating func anchor(_ index: Int, toProcedure procedure: String, leg: [String: Value]?) {
    guard elements[index].isEmpty else { return }
    elements[index] = element(
      index, kind: "procedure_fix",
      [
        "identifier": leg?["fix"], "resolution": "anchored", "anchor": .string(procedure),
        "position": leg?["position"]
      ])
  }

  private static func names(_ transitions: [RouteRecord]) -> String {
    transitions.compactMap(\.transition).sorted().joined(separator: ", ")
  }

  private static func withheldReason(_ name: String) -> String {
    "\(name) has source parsing errors, so its legs may be incomplete and its path is "
      + "unavailable."
  }

  private static func variantsReason(_ name: String) -> String {
    "Several published variants of \(name) match; use get_procedure to inspect them."
  }

  private static func transitionReason(
    _ name: String, _ enroute: [RouteRecord], placement: String
  ) -> String {
    enroute.isEmpty
      ? "\(name) publishes no route that can be joined here."
      : "\(name) publishes no common route; \(placement) it with one of its transitions "
        + "(\(names(enroute)))."
  }

}
