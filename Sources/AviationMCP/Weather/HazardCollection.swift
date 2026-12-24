import Foundation
import MCP

/// A PIREP within the searched area, with what orders it among the others.
struct PIREPMatch: Sendable {
  let record: [String: Value]
  let distance: Double
  let observed: Date
}

/// The records and caveats a hazard search gathers.
struct Collected: Sendable {
  /// The records of each product but PIREPs.
  private var advisories: [String: [[String: Value]]] = [:]
  var pireps: [[String: Value]] = []
  var live: [LiveSourceStamp] = []
  var budgets: [BudgetReport] = []
  var warnings: [String] = []
  var failures: [WeatherFailure] = []
  var unreadable = 0
  var excludedByAltitude = 0
  var truncatedPIREPs = 0
  var cappedPIREPs = false
  /// Whether a product could not fully answer for the requested time.
  var missesTime = false

  /// Adds what another product's search gathered.
  mutating func merge(_ other: Self) {
    advisories.merge(other.advisories) { $0 + $1 }
    pireps += other.pireps
    live += other.live
    budgets += other.budgets
    warnings += other.warnings
    failures += other.failures
    unreadable += other.unreadable
    excludedByAltitude += other.excludedByAltitude
    truncatedPIREPs += other.truncatedPIREPs
    cappedPIREPs = cappedPIREPs || other.cappedPIREPs
    missesTime = missesTime || other.missesTime
  }

  mutating func record(_ error: any Error, product: String) {
    let failure =
      error as? WeatherFailure
      ?? WeatherFailure(provider: "awc", reason: "The \(product) request failed.")
    failures.append(failure)
    if let budget = failure.rateLimits { budgets.append(budget) }
    warnings.append("awc \(product): \(failure.reason)")
  }

  /// Adds the advisory read from an entry of `product` when it is in effect at the requested time
  /// within the searched area and altitude.
  mutating func add(
    _ advisory: HazardAdvisory?, product: String, query: HazardQuery, area: HazardArea
  ) {
    guard let advisory else {
      unreadable += 1
      return
    }
    guard advisory.validity.map({ $0.start <= query.instant && query.instant < $0.end }) ?? true,
      let match = area.match(shapes: advisory.shapes, isArea: advisory.isArea)
    else { return }
    if let altitude = query.altitudeFT, let span = advisory.span, !span.contains(altitude) {
      excludedByAltitude += 1
      return
    }
    var record = advisory.record
    if advisory.isArea { record["inside"] = .bool(match.inside) }
    match.annotate(&record)
    if query.includeGeometry { record["geometry"] = advisory.geometry }
    advisories[product, default: []].append(record)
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
    let records =
      HazardQuery.supportedProducts.flatMap {
        advisories[$0, default: []].sorted(by: Self.precedes)
      }
      + pireps
    let complete =
      failures.isEmpty && unreadable == 0 && truncatedPIREPs == 0 && !cappedPIREPs
      && !missesTime
    return ToolResult(
      results: records.map(Value.object), sources: query.locationSource.map { [$0] } ?? [],
      completeness: complete ? "complete" : "partial", warnings: warnings,
      rateLimits: budgets.isEmpty ? nil : try .encoded(budgets), liveSources: live)
  }

  /// Orders records by valid time, for the snapshots of a forecast, and then by distance.
  private static func precedes(_ lhs: [String: Value], _ rhs: [String: Value]) -> Bool {
    let left = lhs["valid_time"]?.stringValue ?? ""
    let right = rhs["valid_time"]?.stringValue ?? ""
    guard left == right else { return left < right }
    return (lhs["distance_nm"]?.doubleValue ?? 0) < (rhs["distance_nm"]?.doubleValue ?? 0)
  }
}

extension HazardArea.Match {
  /// Adds the distance and the affected parts of a route to a record.
  func annotate(_ record: inout [String: Value]) {
    record["distance_nm"] = .double(Self.rounded(distanceNM))
    if let segments = routeSegmentsNM {
      record["route_segments_nm"] = .array(
        segments.map {
          .array([.double(Self.rounded($0.lowerBound)), .double(Self.rounded($0.upperBound))])
        })
    }
  }

  private static func rounded(_ value: Double) -> Double { (value * 10).rounded() / 10 }
}
