import Foundation
import MCP

/// Finds the G-AIRMETs, SIGMETs and PIREPs that affect a position or route.
struct WeatherHazards: Sendable {
  typealias Fetch = @Sendable (HazardRequest) async throws -> HazardFeed

  /// The forecast hours of a G-AIRMET package's snapshots.
  static let snapshotHours = [0, 3, 6, 9, 12]
  /// Requests for times this close to now ask for the latest products, so they share the cache.
  static let currentWindow: TimeInterval = 900
  /// PIREPs match a requested altitude within this many feet of the aircraft, as in AWC's level
  /// filter, or of an icing or turbulence layer it reported.
  static let pirepAltitudeToleranceFT = 3000.0
  /// The most PIREPs AWC returns for one request; it keeps the newest.
  static let pirepResponseLimit = 400
  private static let snapshotSeconds: TimeInterval = 3 * 3600
  private static let snapshotToleranceSeconds: TimeInterval = 60
  /// A box around the contiguous United States and its coastal waters, the area G-AIRMETs cover.
  private static let gairmetCoverage = [
    GeoPoint(latitude: 20, longitude: -130), GeoPoint(latitude: 20, longitude: -95),
    GeoPoint(latitude: 20, longitude: -60), GeoPoint(latitude: 55, longitude: -60),
    GeoPoint(latitude: 55, longitude: -95), GeoPoint(latitude: 55, longitude: -130)
  ]

  let fetch: Fetch
  var now: @Sendable () -> Date = { .now }
  /// How long a product may take. A request under way when this ends can run 6 seconds more, and
  /// the gateway stops the whole call at 30.
  var productLimit = Duration.seconds(20)

  func search(_ query: HazardQuery) async throws -> ToolResult {
    let area = HazardArea(path: query.path, radiusNM: query.radiusNM)
    let answers = try await concurrently(query.products) { product in
      try await collect(product, query, area: area)
    }
    var collected = Collected()
    for answer in answers { collected.merge(answer) }
    if query.products.contains("gairmet"),
      area.match(shapes: [Self.gairmetCoverage], isArea: true) == nil
    {
      collected.warnings.append(
        "G-AIRMETs cover only the contiguous United States and its coastal waters; the searched "
          + "area lies outside it.")
    }
    return try collected.result(for: query)
  }

  /// What one product answers, or the failure it ended in.
  private func collect(
    _ product: String, _ query: HazardQuery, area: HazardArea
  ) async throws -> Collected {
    do {
      return try await limited {
        var collected = Collected()
        switch product {
        case "gairmet": try await gairmets(query, area: area, into: &collected)
        case "sigmet": try await sigmets(query, area: area, into: &collected)
        default: try await pireps(query, area: area, into: &collected)
        }
        return collected
      }
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      var failed = Collected()
      failed.record(error, product: product)
      return failed
    }
  }

  /// Runs `work`, failing it once `productLimit` has passed.
  private func limited(
    _ work: @escaping @Sendable () async throws -> Collected
  ) async throws -> Collected {
    try await withThrowingTaskGroup(of: Collected.self) { group in
      group.addTask { try await work() }
      group.addTask {
        try await Task.sleep(for: productLimit)
        throw WeatherFailure(
          provider: "awc", reason: "The product took too long to answer.",
          retryAt: .now.addingTimeInterval(10))
      }
      defer { group.cancelAll() }
      return try await group.next() ?? Collected()
    }
  }

  /// The results of `work` on every item at once, in the order of the items.
  private func concurrently<Item: Sendable, Output: Sendable>(
    _ items: [Item], _ work: @escaping @Sendable (Item) async throws -> Output
  ) async throws -> [Output] {
    try await withThrowingTaskGroup(of: (Int, Output).self) { group in
      for (index, item) in items.enumerated() {
        group.addTask { (index, try await work(item)) }
      }
      return try await group.reduce(into: [:]) { $0[$1.0] = $1.1 }
        .sorted { $0.key < $1.key }.map(\.value)
    }
  }

  // MARK: G-AIRMET

  private func gairmets(
    _ query: HazardQuery, area: HazardArea, into collected: inout Collected
  ) async throws {
    let packageTime =
      query.instant < now().addingTimeInterval(-Self.currentWindow)
      ? query.instant : nil
    // AWC can lack a package's first snapshot, as after an amendment, so a later one may date it.
    var feeds: [Int: HazardFeed] = [:]
    var dated: Date?
    for hour in Self.snapshotHours where dated == nil {
      let feed = try await fetched(
        .gairmet(forecastHour: hour, packageTime: packageTime), &collected)
      feeds[hour] = feed
      dated = feed.entries.compactMap { HazardRecords.date($0["validTime"]) }.min()?
        .addingTimeInterval(Double(-hour) * 3600)
    }
    guard let start = dated, let retrieved = feeds.values.map(\.retrievedAt).min() else {
      collected.warnings.append("AWC returned no G-AIRMET snapshot for the requested package.")
      collected.missesTime = true
      return
    }
    let hours = snapshots(at: query.instant, packageStart: start, into: &collected)
    let later = hours.filter { feeds[$0] == nil }
    let answers = try await fetched(
      later.map { .gairmet(forecastHour: $0, packageTime: packageTime) }, &collected)
    for (hour, feed) in zip(later, answers) { feeds[hour] = feed }
    // Every snapshot gives at least the freezing levels, so an empty one is missing.
    for hour in hours where feeds[hour]?.entries.isEmpty != false {
      let valid = start.addingTimeInterval(Double(hour) * 3600)
      collected.warnings.append(
        "AWC returned no G-AIRMET snapshot valid at \(valid.ISO8601Format()), \(hour) hours into "
          + "the package.")
      collected.missesTime = true
    }
    let last = start.addingTimeInterval(Double(Self.snapshotHours.last ?? 12) * 3600)
    collected.live.append(
      LiveSourceStamp(
        provider: "awc", retrievedAt: retrieved.ISO8601Format(), product: "gairmet",
        validFrom: start.ISO8601Format(), validUntil: last.ISO8601Format()))
    for hour in hours {
      for entry in feeds[hour]?.entries ?? [] {
        try Task.checkCancellation()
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
      collected.missesTime = true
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
    let feed = try await fetched(.sigmet(date: isPast ? query.instant : nil), &collected)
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
      try Task.checkCancellation()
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
    let feeds = try await fetched(
      area.boundingBoxes.map {
        .pirep(
          boundingBox: $0, hours: Int(query.pirepHours), endingAt: historical ? end : nil)
      }, &collected)
    let retrieved = feeds.map(\.retrievedAt).min() ?? current
    let start = (historical ? end : current).addingTimeInterval(-query.pirepHours * 3600)
    collected.live.append(
      LiveSourceStamp(
        provider: "awc", retrievedAt: retrieved.ISO8601Format(), product: "pirep",
        validFrom: start.ISO8601Format(),
        validUntil: (historical ? end : retrieved).ISO8601Format()))
    collected.cappedPIREPs = feeds.contains { $0.entries.count >= Self.pirepResponseLimit }
    var matches: [PIREPMatch] = []
    for entry in feeds.flatMap(\.entries) {
      try Task.checkCancellation()
      guard let pirep = HazardRecords.pirep(entry) else {
        collected.unreadable += 1
        continue
      }
      guard let match = area.match(point: pirep.position) else { continue }
      if let altitude = query.altitudeFT,
        !pirep.isNear(altitude, toleranceFT: Self.pirepAltitudeToleranceFT)
      {
        collected.excludedByAltitude += 1
        continue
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

  /// The answers to several requests made at once, in the order of the requests.
  private func fetched(_ requests: [HazardRequest], _ collected: inout Collected) async throws
    -> [HazardFeed]
  {
    let feeds = try await concurrently(requests, fetch)
    collected.budgets += feeds.compactMap(\.rateLimit)
    return feeds
  }
}
