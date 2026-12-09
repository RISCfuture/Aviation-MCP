import Foundation

struct SourceDownload: Codable, Sendable {
  let source: String
  let cycle: String
  let url: String
  let effectiveFrom: String
  let effectiveUntil: String?
  let dateBasis: String
  var etag: String?
  var lastModified: String?
}

struct SourceDiscoveryError: LocalizedError {
  let errorDescription: String?

  init(_ message: String) { errorDescription = message }
}

enum SourceDiscovery {
  /// The FAA's changeover time for aeronautical information: 0901Z on the effective date.
  static let changeover: TimeInterval = 9 * 3600 + 60
  /// The FAA's interval between DOF releases.
  static let obstacleCadence: TimeInterval = 56 * 86400
  static let obstacleSchedule =
    "https://www.faa.gov/air_traffic/flight_info/aeronav/digital_products/dof/"
  static let aircraftWorkbook =
    "https://www.faa.gov/airports/engineering/aircraft_char_database/aircraft_data"

  /// The directory of the OurAirports CSV files; its `airports.csv` identifies a release.
  static let ourAirportsDirectory = "https://davidmegginson.github.io/ourairports-data/"
  static let ourAirportsAirports = ourAirportsDirectory + "airports.csv"

  /// The bucket holding OpenAIP's per-country export files.
  static let openAIPExports = "https://s3.openaip.net/openaip-system-exports/"
  private static let openAIPExportKey = #"^[a-z]{2}_(apt|asp|nav|rpp|obs)\.json$"#

  static func navigation(_ source: String, at instant: Date) throws -> [SourceDownload] {
    guard ["nasr", "cifp"].contains(source) else {
      throw SourceDiscoveryError("Unknown navigation source: \(source).")
    }
    let reference = try date("2020-12-03", format: "yyyy-MM-dd").addingTimeInterval(changeover)
    let duration: TimeInterval = 28 * 86400
    let start = reference.addingTimeInterval(
      floor(instant.timeIntervalSince(reference) / duration) * duration)
    return [start, start.addingTimeInterval(duration)].map { start in
      let cycle = String(start.ISO8601Format().prefix(10))
      let name = formatter(source == "nasr" ? "dd_MMM_yyyy" : "yyMMdd").string(from: start)
      let url =
        source == "nasr"
        ? "https://nfdc.faa.gov/webContent/28DaySub/extra/\(name)_CSV.zip"
        : "https://aeronav.faa.gov/Upload_313-d/cifp/CIFP_\(name).zip"
      return SourceDownload(
        source: source, cycle: cycle, url: url, effectiveFrom: start.ISO8601Format(),
        effectiveUntil: start.addingTimeInterval(duration).ISO8601Format(),
        dateBasis: "FAA 28-day effective cycle")
    }
  }

  static func obstacles(_ html: String, at instant: Date) throws -> [SourceDownload] {
    let schedule = try obstacleReleases(html)
    let following: [Date?] = schedule.dropFirst().map(\.release) + [nil]
    let candidates = zip(schedule, following).compactMap { current, next -> SourceDownload? in
      let until = next ?? current.release.addingTimeInterval(obstacleCadence)
      guard let url = current.url, until > instant else { return nil }
      return SourceDownload(
        source: "dof", cycle: String(current.release.ISO8601Format().prefix(10)), url: url,
        effectiveFrom: current.release.ISO8601Format(), effectiveUntil: until.ISO8601Format(),
        dateBasis: obstacleSchedule)
    }
    guard !candidates.isEmpty else {
      throw SourceDiscoveryError(missingObstacleRelease(schedule, at: instant))
    }
    return Array(candidates.prefix(2))
  }

  /// One descriptor for all of OpenAIP's exports, dated by the newest export file in the
  /// ListObjectsV2 `pages` of the bucket. The ingestion job expands it into one partition per
  /// country.
  static func openAIP(listingPages pages: [String]) throws -> SourceDownload {
    let modified = try pages.flatMap(openAIPExports).max()
    guard let modified else { throw SourceDiscoveryError("OpenAIP export listing has no exports.") }
    let timestamp = modified.ISO8601Format()
    return SourceDownload(
      source: "openaip", cycle: timestamp, url: openAIPExports, effectiveFrom: timestamp,
      effectiveUntil: nil, dateBasis: "Newest Last-Modified of OpenAIP's export files",
      lastModified: timestamp)
  }

  /// The URL of a ListObjectsV2 page of the export bucket.
  static func openAIPListing(continuationToken: String?) -> String {
    let token = continuationToken.flatMap {
      $0.addingPercentEncoding(withAllowedCharacters: .alphanumerics)
    }
    return openAIPExports + "?list-type=2" + (token.map { "&continuation-token=\($0)" } ?? "")
  }

  /// The continuation token of a ListObjectsV2 page, or `nil` on the last page.
  static func openAIPContinuation(_ page: String) throws -> String? {
    try captures("<NextContinuationToken>(.*?)</NextContinuationToken>", in: page).first
  }

  private static func openAIPExports(_ page: String) throws -> [Date] {
    try captures(#"(?s)<Contents>(.*?)</Contents>"#, in: page).compactMap { entry in
      guard let key = try captures("<Key>(.*?)</Key>", in: entry).first,
        key.range(of: openAIPExportKey, options: .regularExpression) != nil,
        let text = try captures("<LastModified>(.*?)</LastModified>", in: entry).first
      else { return nil }
      return try openAIPDate(text)
    }
  }

  private static func openAIPDate(_ text: String) throws -> Date {
    let formatter = ISO8601DateFormatter()
    for options: ISO8601DateFormatter.Options in [
      [.withInternetDateTime, .withFractionalSeconds], [.withInternetDateTime]
    ] {
      formatter.formatOptions = options
      if let date = formatter.date(from: text) { return date }
    }
    throw SourceDiscoveryError("Unrecognized source date: \(text).")
  }

  static func aircraft(lastModified: String) throws -> SourceDownload {
    let modified = try date(lastModified, format: "EEE, dd MMM yyyy HH:mm:ss zzz")
    return SourceDownload(
      source: "aircraft", cycle: "FAA-ACD-" + String(modified.ISO8601Format().prefix(10)),
      url: aircraftWorkbook, effectiveFrom: modified.ISO8601Format(), effectiveUntil: nil,
      dateBasis: "HTTP Last-Modified snapshot timestamp; publication time not supplied",
      lastModified: lastModified)
  }

  /// The OurAirports data, which is republished nightly with no effective period.
  static func ourAirports(lastModified: String) throws -> SourceDownload {
    let modified = try date(lastModified, format: "EEE, dd MMM yyyy HH:mm:ss zzz")
    return SourceDownload(
      source: "ourairports", cycle: "OURAIRPORTS-" + String(modified.ISO8601Format().prefix(10)),
      url: ourAirportsAirports, effectiveFrom: modified.ISO8601Format(), effectiveUntil: nil,
      dateBasis: "HTTP Last-Modified of airports.csv; the files are republished together",
      lastModified: lastModified)
  }

  private static func obstacleReleases(_ html: String) throws -> [(release: Date, url: String?)] {
    var schedule: [(release: Date, url: String?)] = []
    for row in try captures(#"(?is)<tr\b[^>]*>(.*?)</tr>"#, in: html) {
      let cells = try captures(#"(?is)<td\b[^>]*>(.*?)</td>"#, in: row)
      guard cells.count == 4, cells[0].contains("DOF") else { continue }
      let release = try date(
        cells[3].replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
          .trimmingCharacters(in: .whitespacesAndNewlines), format: "MMMM dd, yyyy")
      let url = try captures(
        #"href="(https://aeronav\.faa\.gov/Obst_Data/DOF_[0-9]{6}\.zip)""#, in: cells[0]
      ).first
      schedule.append((release, url))
    }
    return schedule.sorted { $0.release < $1.release }
  }

  private static func missingObstacleRelease(
    _ schedule: [(release: Date, url: String?)], at instant: Date
  ) -> String {
    guard let overdue = schedule.last(where: { $0.url == nil && $0.release <= instant }) else {
      return "FAA DOF schedule has no current download with published bounds."
    }
    return "The FAA has not yet posted the DOF release scheduled for "
      + "\(overdue.release.ISO8601Format()); the previous release expired at that time."
  }

  private static func captures(_ pattern: String, in text: String) throws -> [String] {
    try NSRegularExpression(pattern: pattern).matches(
      in: text, range: NSRange(text.startIndex..., in: text)
    ).compactMap { match in Range(match.range(at: 1), in: text).map { String(text[$0]) } }
  }

  private static func formatter(_ format: String) -> DateFormatter {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = format
    formatter.isLenient = false
    return formatter
  }

  private static func date(_ text: String, format: String) throws -> Date {
    guard let date = formatter(format).date(from: text) else {
      throw SourceDiscoveryError("Unrecognized source date: \(text).")
    }
    return date
  }
}
