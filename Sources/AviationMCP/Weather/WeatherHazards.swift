import Foundation
import MCP

/// A request for one AWC hazard product.
enum HazardRequest: Hashable, Sendable {
  /// The G-AIRMET snapshot `forecastHour` hours into the package in force at `packageTime`, or
  /// into the latest package when `packageTime` is nil.
  case gairmet(forecastHour: Int, packageTime: Date?)
  /// The domestic SIGMETs AWC currently lists, convective SIGMETs included.
  case sigmet
  /// PIREPs and AIREPs observed in the `hours` before `endingAt`, or before now when nil.
  case pirep(boundingBox: String, hours: Int, endingAt: Date?)

  var path: String {
    switch self {
    case .gairmet: "gairmet"
    case .sigmet: "airsigmet"
    case .pirep: "pirep"
    }
  }

  var parameters: [String: String] {
    switch self {
    case .gairmet(let hour, let packageTime):
      var parameters = ["format": "json", "fore": String(hour)]
      parameters["date"] = packageTime.map(Self.packageDate)
      return parameters
    case .sigmet:
      return ["format": "json", "types": "sigmet"]
    case .pirep(let box, let hours, let endingAt):
      var parameters = ["format": "json", "bbox": box, "age": String(hours)]
      parameters["date"] = endingAt.map(Self.minute)
      return parameters
    }
  }

  var product: String {
    switch self {
    case .gairmet: "gairmet"
    case .sigmet: "sigmet"
    case .pirep: "pirep"
    }
  }

  /// The hour at or before `date`, so requests for one package share a cached response.
  private static func packageDate(_ date: Date) -> String {
    Date(timeIntervalSince1970: (date.timeIntervalSince1970 / 3600).rounded(.down) * 3600)
      .ISO8601Format()
  }

  private static func minute(_ date: Date) -> String {
    Date(timeIntervalSince1970: (date.timeIntervalSince1970 / 60).rounded(.down) * 60)
      .ISO8601Format()
  }
}

/// The entries AWC returned for one request.
struct HazardFeed: Sendable {
  var entries: [[String: Value]]
  var retrievedAt: Date
  var rateLimit: BudgetReport?
}

/// Finds the G-AIRMETs, domestic SIGMETs and PIREPs that affect a position or route.
struct WeatherHazards: Sendable {
  typealias Fetch = @Sendable (HazardRequest) async throws -> HazardFeed

  /// The forecast hours of a G-AIRMET package's snapshots.
  static let snapshotHours = [0, 3, 6, 9, 12]
  /// Requests for times this close to now ask for the latest products, so they share the cache.
  static let currentWindow: TimeInterval = 900
  /// PIREPs within this many feet of the requested altitude match it, as AWC's level filter does.
  static let pirepAltitudeToleranceFT = 3000.0
  /// The most PIREPs AWC returns for one request; it keeps the newest.
  static let pirepResponseLimit = 400
  private static let snapshotSeconds: TimeInterval = 3 * 3600
  private static let snapshotToleranceSeconds: TimeInterval = 60

  let fetch: Fetch
  var now: @Sendable () -> Date = { .now }

  func search(_ query: HazardQuery) async throws -> ToolResult {
    let area = HazardArea(path: query.path, radiusNM: query.radiusNM)
    var collected = Collected()
    for product in query.products {
      do {
        switch product {
        case "gairmet": try await gairmets(query, area: area, into: &collected)
        case "sigmet": try await sigmets(query, area: area, into: &collected)
        default: try await pireps(query, area: area, into: &collected)
        }
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        collected.record(error, product: product)
      }
    }
    if !Self.inCoverage(query.path) {
      collected.warnings.append(
        "G-AIRMETs and domestic SIGMETs cover only the contiguous United States and its coastal "
          + "waters; the searched area lies outside it.")
    }
    return try collected.result(for: query)
  }

  // MARK: G-AIRMET

  private func gairmets(
    _ query: HazardQuery, area: HazardArea, into collected: inout Collected
  ) async throws {
    let packageTime =
      query.instant < now().addingTimeInterval(-Self.currentWindow)
      ? query.instant : nil
    let first = try await fetched(.gairmet(forecastHour: 0, packageTime: packageTime), &collected)
    guard
      let start = first.entries.compactMap({ HazardRecords.date($0["validTime"]) }).min()
    else {
      collected.warnings.append("AWC returned no G-AIRMET snapshot for the requested package.")
      return
    }
    let hours = snapshots(at: query.instant, packageStart: start, into: &collected)
    var feeds: [Int: HazardFeed] = [0: first]
    for hour in hours where feeds[hour] == nil {
      feeds[hour] = try await fetched(
        .gairmet(forecastHour: hour, packageTime: packageTime), &collected)
    }
    let last = start.addingTimeInterval(Double(Self.snapshotHours.last ?? 12) * 3600)
    collected.live.append(
      LiveSourceStamp(
        provider: "awc", retrievedAt: first.retrievedAt.ISO8601Format(), product: "gairmet",
        validFrom: start.ISO8601Format(), validUntil: last.ISO8601Format()))
    for hour in hours {
      for entry in feeds[hour]?.entries ?? [] {
        guard let gairmet = HazardRecords.gairmet(entry) else {
          collected.unreadable += 1
          continue
        }
        let match =
          gairmet.isArea ? area.match(polygon: gairmet.shape) : area.match(line: gairmet.shape)
        guard let match else { continue }
        if let altitude = query.altitudeFT, let span = gairmet.span, !span.contains(altitude) {
          collected.excludedByAltitude += 1
          continue
        }
        var record = gairmet.record
        Self.annotate(&record, match: match, area: area)
        if query.includeGeometry {
          record["geometry"] = HazardRecords.geometry(gairmet.shape, isArea: gairmet.isArea)
        }
        collected.gairmets.append(record)
      }
    }
  }

  /// The forecast hours of the snapshots at or bracketing `instant`, warning when it lies outside
  /// the package.
  private func snapshots(
    at instant: Date, packageStart start: Date, into collected: inout Collected
  )
    -> [Int]
  {
    let offset = instant.timeIntervalSince(start)
    let lastHour = Self.snapshotHours.last ?? 12
    let tolerance = Self.snapshotToleranceSeconds
    if offset < -tolerance {
      collected.warnings.append(
        "The requested time precedes the package's first G-AIRMET snapshot, valid at "
          + "\(start.ISO8601Format()); that snapshot is listed.")
      return [0]
    }
    if offset > Double(lastHour) * 3600 + tolerance {
      let last = start.addingTimeInterval(Double(lastHour) * 3600)
      collected.warnings.append(
        "No G-AIRMET snapshot covers the requested time: the latest package's last snapshot is "
          + "valid at \(last.ISO8601Format()). G-AIRMETs are issued every six hours, so a later "
          + "package may cover it.")
      collected.gairmetBeyondPackage = true
      return []
    }
    let steps = max(0, offset) / Self.snapshotSeconds
    let nearest = steps.rounded()
    if abs(steps - nearest) * Self.snapshotSeconds <= tolerance {
      return [Int(nearest) * 3]
    }
    let lower = Int(steps.rounded(.down)) * 3
    let upper = Int(steps.rounded(.up)) * 3
    collected.warnings.append(
      "The requested time falls between two G-AIRMET snapshots, \(lower) and \(upper) hours "
        + "into the package; both are listed. A hazard can begin or end at any time between them.")
    return [lower, upper]
  }

  // MARK: SIGMET

  private func sigmets(
    _ query: HazardQuery, area: HazardArea, into collected: inout Collected
  ) async throws {
    let feed = try await fetched(.sigmet, &collected)
    collected.live.append(
      LiveSourceStamp(
        provider: "awc", retrievedAt: feed.retrievedAt.ISO8601Format(), product: "sigmet"))
    if query.instant < now().addingTimeInterval(-Self.currentWindow) {
      collected.warnings.append(
        "AWC lists only the SIGMETs currently issued, so SIGMETs that have since expired are "
          + "not included for the requested past time.")
    }
    for entry in feed.entries {
      guard let sigmet = HazardRecords.sigmet(entry) else {
        collected.unreadable += 1
        continue
      }
      guard sigmet.validity.map({ $0.start <= query.instant && query.instant < $0.end }) ?? true
      else { continue }
      guard let match = area.match(polygon: sigmet.ring) else { continue }
      if let altitude = query.altitudeFT, !sigmet.span.contains(altitude) {
        collected.excludedByAltitude += 1
        continue
      }
      var record = sigmet.record
      Self.annotate(&record, match: match, area: area)
      if query.includeGeometry {
        record["geometry"] = HazardRecords.geometry(sigmet.ring, isArea: true)
      }
      collected.sigmets.append(record)
    }
  }

  // MARK: PIREP

  private func pireps(
    _ query: HazardQuery, area: HazardArea, into collected: inout Collected
  ) async throws {
    let current = now()
    var end = query.instant
    if query.instant > current.addingTimeInterval(Self.currentWindow) {
      collected.warnings.append(
        "PIREPs are observations, so those from the \(Int(query.pirepHours)) hours before now "
          + "are listed for the requested future time.")
      end = current
    }
    let historical = end < current.addingTimeInterval(-Self.currentWindow)
    let feed = try await fetched(
      .pirep(
        boundingBox: area.boundingBox, hours: Int(query.pirepHours),
        endingAt: historical ? end : nil), &collected)
    let start = (historical ? end : current).addingTimeInterval(-query.pirepHours * 3600)
    collected.live.append(
      LiveSourceStamp(
        provider: "awc", retrievedAt: feed.retrievedAt.ISO8601Format(), product: "pirep",
        validFrom: start.ISO8601Format(),
        validUntil: (historical ? end : feed.retrievedAt).ISO8601Format()))
    collected.cappedPIREPs = feed.entries.count >= Self.pirepResponseLimit
    var matches: [PIREPMatch] = []
    for entry in feed.entries {
      guard let pirep = HazardRecords.pirep(entry) else {
        collected.unreadable += 1
        continue
      }
      guard let match = area.match(point: pirep.position) else { continue }
      if let altitude = query.altitudeFT {
        guard let reported = pirep.altitudeFT,
          abs(reported - altitude) <= Self.pirepAltitudeToleranceFT
        else {
          collected.excludedByAltitude += 1
          continue
        }
      }
      var record = pirep.record
      Self.annotate(&record, match: match, area: area)
      matches.append(
        PIREPMatch(
          record: record, distance: match.distanceNM, observed: pirep.observed ?? .distantPast))
    }
    matches.sort {
      $0.distance == $1.distance ? $0.observed > $1.observed : $0.distance < $1.distance
    }
    collected.pireps = matches.prefix(query.pirepLimit).map(\.record)
    if matches.count > query.pirepLimit {
      collected.truncatedPIREPs = matches.count - query.pirepLimit
    }
  }

  // MARK: Support

  private func fetched(_ request: HazardRequest, _ collected: inout Collected) async throws
    -> HazardFeed
  {
    let feed = try await fetch(request)
    if let budget = feed.rateLimit { collected.budgets.append(budget) }
    return feed
  }

  private static func annotate(
    _ record: inout [String: Value], match: HazardArea.Match, area: HazardArea
  ) {
    record["distance_nm"] = .double(rounded(match.distanceNM))
    if record["record_kind"] != "pirep", record["geometry_type"] != "line" {
      record["inside"] = .bool(match.inside)
    }
    if let segments = match.routeSegmentsNM {
      record["route_segments_nm"] = .array(
        segments.map { .array([.double(rounded($0.lowerBound)), .double(rounded($0.upperBound))]) })
    }
  }

  private static func rounded(_ value: Double) -> Double { (value * 10).rounded() / 10 }

  /// Whether any searched point lies within the contiguous United States and its coastal waters,
  /// the area G-AIRMETs and domestic SIGMETs cover.
  private static func inCoverage(_ path: [GeoPoint]) -> Bool {
    path.contains { (20...55).contains($0.latitude) && (-130...(-60)).contains($0.longitude) }
  }
}

/// A PIREP within the searched area, with what orders it among the others.
private struct PIREPMatch {
  let record: [String: Value]
  let distance: Double
  let observed: Date
}

/// The records and caveats a hazard search gathers.
private struct Collected {
  var gairmets: [[String: Value]] = []
  var sigmets: [[String: Value]] = []
  var pireps: [[String: Value]] = []
  var live: [LiveSourceStamp] = []
  var budgets: [BudgetReport] = []
  var warnings: [String] = []
  var failures: [WeatherFailure] = []
  var unreadable = 0
  var excludedByAltitude = 0
  var truncatedPIREPs = 0
  var cappedPIREPs = false
  var gairmetBeyondPackage = false

  mutating func record(_ error: any Error, product: String) {
    let failure =
      error as? WeatherFailure
      ?? WeatherFailure(provider: "awc", reason: "The \(product) request failed.")
    failures.append(failure)
    if let budget = failure.rateLimits { budgets.append(budget) }
    warnings.append("awc \(product): \(failure.reason)")
  }

  func result(for query: HazardQuery) throws -> ToolResult {
    var warnings = warnings
    if failures.count == query.products.count {
      return ToolResult(
        results: [], completeness: "unavailable", warnings: warnings,
        rateLimits: try .encoded(budgets),
        error: .object([
          "code": "weather_unavailable",
          "reason": "No requested hazard product could be retrieved.",
          "providers": try .encoded(failures)
        ]))
    }
    if unreadable > 0 {
      warnings.append("\(unreadable) AWC entries could not be read and are not listed.")
    }
    if excludedByAltitude > 0 {
      warnings.append(
        "\(excludedByAltitude) entries in the searched area whose altitudes are not reported or do "
          + "not match altitude_ft were excluded; G-AIRMETs without a vertical extent (IFR, "
          + "mountain obscuration, low-level wind shear, surface wind and freezing levels) are "
          + "always listed.")
    }
    if cappedPIREPs {
      warnings.append(
        "AWC returned its limit of \(WeatherHazards.pirepResponseLimit) PIREPs, the newest, so "
          + "earlier ones in the period may be missing. Lower pirep_hours or search a smaller area "
          + "to see them.")
    }
    if truncatedPIREPs > 0 {
      warnings.append(
        "\(truncatedPIREPs) more PIREPs match; the nearest are listed. Raise pirep_limit or "
          + "narrow radius_nm to see others.")
    }
    let byDistance = { (lhs: [String: Value], rhs: [String: Value]) in
      let left = lhs["valid_time"]?.stringValue ?? ""
      let right = rhs["valid_time"]?.stringValue ?? ""
      guard left == right else { return left < right }
      return (lhs["distance_nm"]?.doubleValue ?? 0) < (rhs["distance_nm"]?.doubleValue ?? 0)
    }
    let records = gairmets.sorted(by: byDistance) + sigmets.sorted(by: byDistance) + pireps
    let complete =
      failures.isEmpty && unreadable == 0 && truncatedPIREPs == 0 && !cappedPIREPs
      && !gairmetBeyondPackage
    return ToolResult(
      results: records.map(Value.object), sources: query.locationSource.map { [$0] } ?? [],
      completeness: complete ? "complete" : "partial", warnings: warnings,
      rateLimits: budgets.isEmpty ? nil : try .encoded(budgets), liveSources: live)
  }
}
