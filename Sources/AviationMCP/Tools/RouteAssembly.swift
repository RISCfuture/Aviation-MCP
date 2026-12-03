import Foundation
import MCP

/// Resolves a route's elements against the records that could match them and assembles the
/// path, without ever choosing among several matches.
struct RouteAssembly: Sendable {
  struct ProcedureRequest: Sendable {
    let type: String
    let airportCodes: [String]
    let identifier: String
  }

  private static let pointKinds: Set = ["fix", "navaid"]
  /// Points nearer than this with one identifier are the same point, in nautical miles.
  private static let coincidenceNM = 0.1

  let words: [RouteWord]
  let navigation: [RouteRecord]
  let selections: [Int: String]
  let departureRunway: String?
  let arrivalRunway: String?
  var departures: [RouteRecord] = []
  var arrivals: [RouteRecord] = []
  /// Why departures and arrivals could not be looked up, when they could not.
  var procedureUnavailability: String?

  /// What each element resolved to, in route order.
  var elements: [[String: Value]]
  /// Contiguous runs of points; a gap in the route starts a new run.
  private(set) var runs: [[RoutePoint]] = []
  private(set) var gaps: [Value] = []
  var warnings: [String] = []
  private(set) var isBroken = false
  var usedProcedures = false

  /// The indices of the words that take part in the route, omitting speed and level groups.
  let significant: [Int]
  private(set) var breakPending = false
  private var usedSelections: Set<Int> = []
  /// Words an airway or procedure has already resolved.
  var handled: Set<Int> = []
  /// The point at which the previous airway joins the next one.
  var junction: String?
  /// Where the previous airway places that point.
  var junctionPosition: GeoPoint?
  private(set) var flownDepartureRunway: String?
  private(set) var flownArrivalRunway: String?

  init(
    words: [RouteWord], navigation: [RouteRecord], selections: [Int: String] = [:],
    departureRunway: String? = nil, arrivalRunway: String? = nil
  ) throws {
    self.words = words
    self.navigation = navigation
    self.selections = selections
    self.departureRunway = departureRunway
    self.arrivalRunway = arrivalRunway
    elements = Array(repeating: [:], count: words.count)
    significant = words.indices.filter { words[$0].token != .speedLevel }
    // A direct marker joins elements without being one, so `KOAK DCT` is still a single element.
    guard significant.count(where: { words[$0].token != .direct }) >= 2 else {
      throw ToolInputError(reason: "route_string needs at least two route elements.")
    }
    for index in selections.keys where !words.indices.contains(index) {
      throw ToolInputError(
        reason: "selections index \(index) is outside the route's \(words.count) elements.")
    }
  }

  /// The departure and arrival lookups the route calls for, given its endpoint airports.
  var procedureRequests: [ProcedureRequest] {
    guard significant.count >= 3 else { return [] }
    var requests: [ProcedureRequest] = []
    if let origin, let identifier = name(at: departurePosition) {
      requests.append(
        .init(type: "departure", airportCodes: origin.airportCodes, identifier: identifier))
    }
    if let destination, let identifier = name(at: arrivalPosition) {
      requests.append(
        .init(type: "arrival", airportCodes: destination.airportCodes, identifier: identifier))
    }
    return requests
  }

  var origin: RouteRecord? { endpointAirport(0) }
  var destination: RouteRecord? { endpointAirport(significant.count - 1) }

  /// Where a departure would stand: after the origin, or after a runway that follows it.
  var departurePosition: Int {
    significant.count >= 4 && origin != nil && isRunwayWord(1) ? 2 : 1
  }

  /// Where an arrival would stand: before the destination, or before a runway that precedes it.
  var arrivalPosition: Int {
    let last = significant.count - 2
    return last >= 2 && destination != nil && isRunwayWord(last) ? last - 1 : last
  }

  mutating func assemble() throws {
    flownDepartureRunway = try runway(
      wordAt: departurePosition == 2 ? 1 : nil, argument: departureRunway,
      name: "departure_runway")
    flownArrivalRunway = try runway(
      wordAt: arrivalPosition == significant.count - 3 ? significant.count - 2 : nil,
      argument: arrivalRunway, name: "arrival_runway")
    for index in words.indices where words[index].token == .speedLevel {
      elements[index] = element(index, kind: "speed_level")
    }
    for position in significant.indices where !handled.contains(significant[position]) {
      try resolve(position)
    }
    for index in selections.keys.sorted() where !usedSelections.contains(index) {
      throw ToolInputError(
        reason: "selections names element \(index) (\(words[index].text)), which has no "
          + "candidates to choose from.")
    }
    annotateCandidates()
  }

  private mutating func resolve(_ position: Int) throws {
    let index = significant[position]
    switch words[index].token {
    case .speedLevel: return
    case .direct: elements[index] = element(index, kind: "direct")
    case .coordinate(let point):
      elements[index] = element(
        index, kind: "coordinate", ["resolution": "literal", "position": Self.geoJSON(point)])
      emit(
        RoutePoint(identifier: label(index), kind: "coordinate", position: point, element: index))
    case .placeBearingDistance(let place, let bearing, let distance):
      try placeBearingDistance(index, place: place, bearing: bearing, distance: distance)
    case .name(let name): try resolve(position, named: name)
    }
  }

  private mutating func resolve(_ position: Int, named name: String) throws {
    if position == 1, departurePosition == 2 {
      runwayElement(significant[position], procedure: 2, kind: "departure")
    } else if position == arrivalPosition + 1, position == significant.count - 2 {
      runwayElement(significant[position], procedure: arrivalPosition, kind: "arrival")
    } else if isDeparture(position) {
      departure(position, name)
    } else if isArrival(position) {
      try arrival(position, name)
    } else if isAirway(position) {
      try airway(position, name)
    } else if !isDeferred(position, name) {
      try point(position)
    }
  }

  /// The runway to fly: the one written in the route, which must agree with the argument.
  private func runway(wordAt position: Int?, argument: String?, name: String) throws -> String? {
    guard let position, let written = self.name(at: position) else { return argument }
    if let argument, RunwayName.canonical(argument) != RunwayName.canonical(written) {
      throw ToolInputError(
        reason: "\(name) \(argument) disagrees with runway \(written) in route_string.")
    }
    return written
  }
}

// MARK: Classification

extension RouteAssembly {
  func name(at position: Int) -> String? {
    guard significant.indices.contains(position),
      case .name(let name) = words[significant[position]].token
    else { return nil }
    return name
  }

  func airways(_ name: String) -> [RouteRecord] {
    navigation.filter { $0.kind == "airway" && $0.identifier.uppercased() == name }
  }

  /// The fixes and navaids an identifier names, and at either end of the route the airports.
  func pointCandidates(_ name: String, endpoint: Bool) -> [RouteRecord] {
    navigation.filter { record in
      if Self.pointKinds.contains(record.kind) {
        return record.identifier.uppercased() == name && !record.isTestFacility
      }
      return endpoint && record.kind == "airport" && record.airportCodes.contains(name)
    }
  }

  /// The airport at one end of the route, when that end names exactly one record and it is an
  /// airport.
  private func endpointAirport(_ position: Int) -> RouteRecord? {
    guard let name = name(at: position) else { return nil }
    var candidates = pointCandidates(name, endpoint: true)
    if let selected = selections[significant[position]] {
      candidates = candidates.filter { $0.id == selected }
    }
    guard candidates.count == 1, candidates[0].kind == "airport" else { return nil }
    return candidates[0]
  }

  /// Whether a word is a runway designator, such as 20C, that names no fix, navaid or airway.
  private func isRunwayWord(_ position: Int) -> Bool {
    guard let name = name(at: position), let match = name.wholeMatch(of: /(\d{1,2})[LCR]?/),
      let number = Int(match.1), (1...36).contains(number)
    else { return false }
    return pointCandidates(name, endpoint: false).isEmpty && airways(name).isEmpty
  }

  func isDeparture(_ position: Int) -> Bool {
    position == departurePosition && significant.count >= 3 && name(at: position) != nil
      && origin != nil && !departures.isEmpty
  }

  func isArrival(_ position: Int) -> Bool {
    position >= 1 && position == arrivalPosition && name(at: position) != nil
      && destination != nil && !arrivals.isEmpty && !isDeparture(position)
  }

  /// An identifier between two elements is an airway when it names only an airway, or when it
  /// also names a point and the element before it lies on that airway.
  func isAirway(_ position: Int) -> Bool {
    guard position > 0, position < significant.count - 1, let name = name(at: position),
      !isDeparture(position), !isArrival(position)
    else { return false }
    let candidates = airways(name)
    guard !candidates.isEmpty else { return false }
    if pointCandidates(name, endpoint: false).isEmpty { return true }
    guard let previous = self.name(at: position - 1) else { return false }
    return candidates.contains { !$0.segmentIndices(of: previous).isEmpty }
      || isAirway(position - 1)
  }

  /// Whether the next element will resolve this one: an airway it lies on, or an arrival whose
  /// transition it names or whose common route starts at it.
  private func isDeferred(_ position: Int, _ name: String) -> Bool {
    let next = position + 1
    if isArrival(next) {
      return arrivals.contains { arrival in
        if arrival.isRunwayTransition { return false }
        guard arrival.transition == nil else { return arrival.transition?.uppercased() == name }
        let first = arrival.legs.first
        return first?["fix"]?.stringValue?.uppercased() == name && first?["position"] != nil
      }
    }
    guard isAirway(next), let airway = self.name(at: next) else { return false }
    return airways(airway).contains { !$0.segmentIndices(of: name).isEmpty }
  }

  /// Records a runway written beside a departure or arrival, which only that procedure uses.
  private mutating func runwayElement(_ index: Int, procedure position: Int, kind: String) {
    guard
      elements[significant[position]]["kind"]?.stringValue == kind
        || (kind == "departure" && isDeparture(position))
    else {
      unresolve(
        index,
        reason: "Runway \(words[index].text) must stand beside a \(kind) of the airport; "
          + "\(name(at: position) ?? "the element beside it") is not one.")
      return
    }
    elements[index] = element(index, kind: "runway", ["resolution": "literal"])
  }

  /// Where the route places an element it has already resolved.
  func reachedPosition(_ index: Int) -> GeoPoint? {
    elements[index]["position"].flatMap(GeoPoint.init(geoJSON:))
  }

  /// Whether two positions published for one identifier are different points.
  static func isDifferentPoint(_ first: GeoPoint?, _ second: GeoPoint?) -> Bool {
    guard let first, let second else { return false }
    return Geodesy.sphericalDistanceNM(from: first, to: second) >= coincidenceNM
  }

  /// Whether two route points are one point named twice.
  static func coincide(_ first: RoutePoint, _ second: RoutePoint) -> Bool {
    first.identifier == second.identifier
      && Geodesy.sphericalDistanceNM(from: first.position, to: second.position) < coincidenceNM
  }
}

// MARK: Assembly

extension RouteAssembly {
  /// Applies the caller's selection for an element, which must be one of its candidates.
  mutating func choose(
    _ candidates: [RouteRecord], at index: Int
  ) throws -> (records: [RouteRecord], selected: Bool) {
    guard let id = selections[index] else { return (candidates, false) }
    guard let record = candidates.first(where: { $0.id == id }) else {
      throw ToolInputError(
        reason: "selections record_id \(id) is not a candidate for element \(index) "
          + "(\(words[index].text)).")
    }
    usedSelections.insert(index)
    return ([record], true)
  }

  mutating func emit(_ point: RoutePoint) {
    if breakPending || runs.isEmpty {
      runs.append([])
      breakPending = false
    } else if let last = runs[runs.count - 1].last, Self.coincide(last, point) {
      return
    }
    runs[runs.count - 1].append(point)
  }

  /// Ends the current run, so nothing is drawn across what could not be resolved.
  mutating func interrupt() {
    breakPending = true
    isBroken = true
  }

  mutating func gap(_ fields: [String: Value?]) {
    gaps.append(Normalization.object(fields))
    interrupt()
  }

  mutating func unresolve(_ index: Int, reason: String, candidates: [RouteRecord] = []) {
    elements[index] = element(
      index, kind: "unresolved",
      [
        "resolution": "unresolved", "reason": .string(reason),
        "candidates": candidates.isEmpty
          ? nil : .array(candidates.map { .object($0.candidate) })
      ])
    warnings.append("Element \(index) (\(words[index].text)) is unresolved: \(reason)")
    interrupt()
  }

  /// The element's text without any speed and level suffix.
  func label(_ index: Int) -> String {
    String(words[index].text.prefix { $0 != "/" })
  }

  func element(_ index: Int, kind: String, _ fields: [String: Value?] = [:]) -> [String: Value] {
    var value: [String: Value] = [
      "index": .int(index), "text": .string(words[index].text), "kind": .string(kind)
    ]
    value["speed_level"] = words[index].speedLevel.map(Value.string)
    return value.merging(fields.compactMapValues(\.self)) { $1 }
  }

  /// Adds to each candidate its distance from the resolved elements either side, so a caller
  /// can choose without another lookup. Distances are spherical.
  private mutating func annotateCandidates() {
    let positions = elements.indices.map { reachedPosition($0) }
    for index in elements.indices {
      guard let candidates = elements[index]["candidates"]?.arrayValue else { continue }
      let previous = positions[..<index].last { $0 != nil } ?? nil
      let next = positions[(index + 1)...].first { $0 != nil } ?? nil
      elements[index]["candidates"] = .array(
        candidates.map { candidate in
          guard var fields = candidate.objectValue,
            let location = fields["position"].flatMap(GeoPoint.init(geoJSON:))
          else { return candidate }
          fields["distance_from_previous_nm"] = previous.map {
            Self.rounded(Geodesy.sphericalDistanceNM(from: $0, to: location))
          }
          fields["distance_to_next_nm"] = next.map {
            Self.rounded(Geodesy.sphericalDistanceNM(from: location, to: $0))
          }
          return .object(fields)
        })
    }
  }

  private static func rounded(_ distance: Double) -> Value {
    .double((distance * 10).rounded() / 10)
  }

  static func geoJSON(_ point: GeoPoint) -> Value {
    Normalization.point(latitude: point.latitude, longitude: point.longitude)
  }
}
