import MCP

/// The `holding_entry` tool: the entry to a published or described hold for an aircraft heading
/// to its fix, with the outbound course, leg and maximum speed.
struct HoldingEntryTool: Sendable {
  let store: AviationStore

  func call(_ arguments: ToolArguments) async throws -> ToolResult {
    var result = ToolResult(results: [])
    let heading = try arguments.number("heading_to_fix_deg", range: 0...360)
    guard let heading else {
      throw MCPError.invalidParams("Supply heading_to_fix_deg, the magnetic heading to the fix.")
    }
    let altitude = try arguments.number("altitude_ft", range: -1_500...60_000)
    let rules = try Self.rules(arguments)
    var value: [String: Value] = [:]
    let hold: HoldingEntry
    if let fix = try arguments.string("hold_fix") {
      let record = try await published(
        fix, recordID: try arguments.string("record_id"), into: &result)
      hold = try Self.hold(from: record)
      value["hold"] = .object(Self.summary(record))
      value["leg"] = Self.publishedLeg(record)
    } else {
      hold = try Self.described(arguments)
    }
    let (entry, alternative) = hold.entry(headingToFixDeg: heading)
    value.merge(Self.describe(hold, entry: entry, alternative: alternative)) { $1 }
    if let altitude {
      value["leg"] =
        value["leg"]
        ?? .object(["minutes": .double(HoldingLimits.legMinutes(altitudeFt: altitude))])
      value["maximum_speed"] = Self.speed(
        HoldingLimits.maximumSpeed(altitudeFt: altitude, rules: rules), rules: rules)
    } else {
      result.warnings.append(
        "Give altitude_ft for the standard leg time and maximum holding speed.")
    }
    result.results = [.object(value)]
    return result
  }

  private static func rules(_ arguments: ToolArguments) throws -> HoldingLimits.Rules {
    guard let name = try arguments.string("rules") else { return .faa }
    guard let rules = HoldingLimits.Rules(rawValue: name.lowercased()) else {
      throw MCPError.invalidParams("rules must be faa or icao.")
    }
    return rules
  }

  /// The hold at `fix`, among those NASR publishes.
  private func published(
    _ fix: String, recordID: String?, into result: inout ToolResult
  ) async throws -> [String: Value] {
    let found = try await PeriodicQueries(store: store).search(
      kinds: ["hold"], sources: [], arguments: ToolArguments(["query": .string(fix)]))
    let holds = found.results.compactMap(\.objectValue).filter { record in
      [record["fix"], record["navaid"]].contains {
        $0?.stringValue?.uppercased() == fix.uppercased()
      }
        && (recordID == nil || record["id"]?.stringValue == recordID)
    }
    guard holds.count == 1, let hold = holds.first else {
      let ids = holds.compactMap { $0["id"]?.stringValue }
      throw ToolInputError(
        reason: ids.isEmpty
          ? "No published hold at \(fix); describe it with inbound_course_deg and turn_direction."
          : "\(fix) has several published holds (\(ids.joined(separator: ", "))); call again with "
            + "one of these ids as record_id.")
    }
    result.sources = found.sources
    result.warnings = found.warnings
    return hold
  }

  private static func hold(from record: [String: Value]) throws -> HoldingEntry {
    guard let course = record["inbound_course_deg"]?.number,
      let turn = record["turn_direction"]?.stringValue
    else {
      throw ToolInputError(
        reason: "The published hold gives no inbound course or turn direction; describe it with "
          + "inbound_course_deg and turn_direction.")
    }
    return HoldingEntry(inboundCourseDeg: course, turn: turn.uppercased() == "L" ? .left : .right)
  }

  private static func described(_ arguments: ToolArguments) throws -> HoldingEntry {
    guard let course = try arguments.number("inbound_course_deg", range: 0...360),
      let turn = try arguments.string("turn_direction")
    else {
      throw MCPError.invalidParams(
        "Supply hold_fix, or inbound_course_deg and turn_direction.")
    }
    guard let direction = HoldingEntry.Turn(rawValue: turn.lowercased()) else {
      throw MCPError.invalidParams("turn_direction must be left or right.")
    }
    return HoldingEntry(inboundCourseDeg: course, turn: direction)
  }

  private static func summary(_ record: [String: Value]) -> [String: Value] {
    var summary: [String: Value] = [:]
    for key in [
      "id", "identifier", "fix", "navaid", "azimuth_type", "all_aircraft_altitude_ft",
      "speed_altitude_restrictions", "other_altitude_speed_restrictions"
    ] {
      summary[key] = record[key]
    }
    return summary
  }

  private static func publishedLeg(_ record: [String: Value]) -> Value? {
    if let distance = record["leg_distance_nm"] {
      return .object(["distance_nm": distance, "basis": "published"])
    }
    if let time = record["leg_time_minutes"] {
      return .object(["minutes": time, "basis": "published"])
    }
    return nil
  }

  private static func describe(
    _ hold: HoldingEntry, entry: HoldingEntry.Entry, alternative: HoldingEntry.Entry?
  ) -> [String: Value] {
    var value: [String: Value] = [
      "entry": .string(entry.rawValue),
      "inbound_course_deg": .double(hold.inboundCourseDeg),
      "outbound_course_deg": .double(hold.outboundCourseDeg),
      "turn_direction": .string(hold.turn.rawValue),
      "sectors": .object(
        Dictionary(
          uniqueKeysWithValues: hold.sectors.map { entry, range in
            (
              entry.rawValue,
              .object(["from_heading_deg": .double(range.from), "to_heading_deg": .double(range.to)]
              )
            )
          }))
    ]
    value["alternative_entry"] = alternative.map { .string($0.rawValue) }
    switch entry {
    case .teardrop: value["outbound_heading_deg"] = .double(hold.teardropHeadingDeg)
    case .parallel: value["outbound_heading_deg"] = .double(hold.outboundCourseDeg)
    case .direct: break
    }
    return value
  }

  private static func speed(_ speed: HoldingLimits.Speed, rules: HoldingLimits.Rules) -> Value {
    var value: [String: Value] = ["rules": .string(rules.rawValue)]
    switch speed {
    case .knots(let knots): value["kias"] = .double(knots)
    case .mach(let mach): value["mach"] = .double(mach)
    }
    return .object(value)
  }
}
