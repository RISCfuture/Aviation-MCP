import Foundation
import MCP

/// Finds the G-AIRMETs, SIGMETs and PIREPs that affect a position or route.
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
        "G-AIRMETs cover only the contiguous United States and its coastal waters; the searched "
          + "area lies outside it.")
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
      collected.missesTime = true
      return
    }
    let hours = snapshots(at: query.instant, packageStart: start, into: &collected)
    var feeds: [Int: HazardFeed] = [0: first]
    for hour in hours where feeds[hour] == nil {
      feeds[hour] = try await fetched(
        .gairmet(forecastHour: hour, packageTime: packageTime), &collected)
    }
    // Every snapshot gives at least the freezing levels, so an empty one is missing.
    for hour in hours where feeds[hour]?.entries.isEmpty != false {
      collected.warnings.append(
        "AWC returned no G-AIRMET snapshot \(hour) hours into the package.")
      collected.missesTime = true
    }
    let last = start.addingTimeInterval(Double(Self.snapshotHours.last ?? 12) * 3600)
    collected.live.append(
      LiveSourceStamp(
        provider: "awc", retrievedAt: first.retrievedAt.ISO8601Format(), product: "gairmet",
        validFrom: start.ISO8601Format(), validUntil: last.ISO8601Format()))
    for hour in hours {
      for entry in feeds[hour]?.entries ?? [] {
        collected.add(
          HazardRecords.gairmet(entry), product: "gairmet", query: query, area: area)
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
      collected.missesTime = true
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
    let isPast = query.instant < now().addingTimeInterval(-Self.currentWindow)
    let feed = try await fetched(.sigmet(at: isPast ? query.instant : nil), &collected)
    collected.live.append(
      LiveSourceStamp(
        provider: "awc", retrievedAt: feed.retrievedAt.ISO8601Format(), product: "sigmet"))
    if query.instant > now().addingTimeInterval(Self.currentWindow) {
      collected.warnings.append(
        "SIGMETs cover only a few hours; those issued so far that extend to the requested time are "
          + "listed, and others may be issued before it.")
      collected.missesTime = true
    }
    for entry in feed.entries {
      collected.add(HazardRecords.sigmet(entry), product: "sigmet", query: query, area: area)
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
      match.annotate(&record)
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

  /// Whether any searched point lies within the contiguous United States and its coastal waters,
  /// the area G-AIRMETs cover.
  private static func inCoverage(_ path: [GeoPoint]) -> Bool {
    path.contains { (20...55).contains($0.latitude) && (-130...(-60)).contains($0.longitude) }
  }
}
