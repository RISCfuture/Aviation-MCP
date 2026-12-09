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
  /// The partition of a source that is published in parts, such as an open flightmaps region.
  var dataset: String?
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

  static func aircraft(lastModified: String) throws -> SourceDownload {
    let modified = try date(lastModified, format: "EEE, dd MMM yyyy HH:mm:ss zzz")
    return SourceDownload(
      source: "aircraft", cycle: "FAA-ACD-" + String(modified.ISO8601Format().prefix(10)),
      url: aircraftWorkbook, effectiveFrom: modified.ISO8601Format(), effectiveUntil: nil,
      dateBasis: "HTTP Last-Modified snapshot timestamp; publication time not supplied",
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

  static func captures(_ pattern: String, in text: String) throws -> [String] {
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

/// A 28-day AIRAC cycle, which takes effect at 00:00Z and is identified by the last two digits
/// of its year and its number within that year, such as `2612`.
struct AIRACCycle: Equatable, Sendable {
  /// Cycle 2001 took effect on 2 January 2020.
  private static let datum = Date(timeIntervalSince1970: 1_577_923_200)
  private static let duration: TimeInterval = 28 * 86400
  private static let baseYear = 2000
  private static let yearModulus = 100

  private static let calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    return calendar
  }()

  /// Cycles since cycle 2001.
  private let index: Int

  var effectiveFrom: Date { Self.datum.addingTimeInterval(Double(index) * Self.duration) }
  var effectiveUntil: Date { effectiveFrom.addingTimeInterval(Self.duration) }
  var next: Self { Self(index: index + 1) }

  /// The four-digit identifier, such as `2612`.
  var identifier: String {
    let year = Self.calendar.component(.year, from: effectiveFrom)
    let number = index - Self.firstIndex(ofYear: year) + 1
    return Self.twoDigits(year % Self.yearModulus) + Self.twoDigits(number)
  }

  /// The effective date as `yyyyMMdd`, as NATS writes it in file names.
  var compactEffectiveDate: String {
    effectiveFrom.formatted(.iso8601.year().month().day().dateSeparator(.omitted))
  }

  init(containing instant: Date) {
    index = Int((instant.timeIntervalSince(Self.datum) / Self.duration).rounded(.down))
  }

  private init(index: Int) { self.index = index }

  private static func firstIndex(ofYear year: Int) -> Int {
    guard let newYear = calendar.date(from: DateComponents(year: year, month: 1, day: 1)) else {
      preconditionFailure("Every year has a first of January")
    }
    let containing = Self(containing: newYear)
    return containing.effectiveFrom < newYear ? containing.index + 1 : containing.index
  }

  private static func twoDigits(_ value: Int) -> String {
    value < 10 ? "0\(value)" : String(value)
  }
}

extension SourceDiscovery {
  static let natsDataSetsPage =
    "https://nats-uk.ead-it.com/cms-nats/opencms/en/Publications/digital-datasets/"
  /// The snapshot folder of each open flightmaps region.
  static let openFlightmapsRegions = [
    "ebbu", "ed", "efin", "ehaa", "ekdk", "epww", "esaa", "fa", "fywh", "lbsr", "ldzo", "lf",
    "lggg", "lhcc", "li", "ljla", "lkaa", "lmmm", "lovv", "lrbb", "lsas", "lzbb"
  ]
  static let openFlightmapsSnapshots = "https://snapshots.openflightmaps.org/live/"
  /// The length of the prefix open flightmaps names a region's snapshot file with.
  private static let openFlightmapsFilePrefixLength = 2
  private static let airacBasis = "AIRAC 28-day effective cycle, 00:00Z"

  /// The current and next cycles' download of one open flightmaps region.
  static func openFlightmaps(region: String, at instant: Date) throws -> [SourceDownload] {
    guard openFlightmapsRegions.contains(region) else {
      throw SourceDiscoveryError("Unknown open flightmaps region: \(region).")
    }
    return airacCycles(at: instant).map { cycle in
      var download = airacDownload(
        source: "ofm", cycle: cycle,
        url:
          "\(openFlightmapsSnapshots)\(cycle.identifier)/ofmx/\(region)/latest/isolated/"
          + "ofmx_\(region.prefix(openFlightmapsFilePrefixLength)).ofmx")
      download.dataset = region
      return download
    }
  }

  /// The NATS archives the data sets page links for the current and next cycles. A cycle that is
  /// not linked yet is omitted, but the page must link the current one.
  static func nats(
    _ source: String, page html: String, at instant: Date
  ) throws -> [SourceDownload] {
    let links = try captures(#"href="([^"]+)""#, in: html).compactMap { link in
      URL(string: link, relativeTo: URL(string: natsDataSetsPage))?.absoluteURL
    }
    let downloads = airacCycles(at: instant).compactMap { cycle -> SourceDownload? in
      let name = try? natsArchiveName(source, cycle: cycle)
      guard let link = links.first(where: { $0.lastPathComponent == name && $0.host() == natsHost })
      else { return nil }
      return airacDownload(source: source, cycle: cycle, url: link.absoluteString)
    }
    guard downloads.first?.cycle == AIRACCycle(containing: instant).identifier else {
      throw SourceDiscoveryError("The NATS data sets page does not link the current \(source) set.")
    }
    return downloads
  }

  private static var natsHost: String? { URL(string: natsDataSetsPage)?.host() }

  private static func natsArchiveName(_ source: String, cycle: AIRACCycle) throws -> String {
    switch source {
    case "uk_aip": "EG_AIP_DS_\(cycle.compactEffectiveDate)_XML.zip"
    case "uk_obstacles": "EG_OBS_DS_AREA1_FULL_\(cycle.compactEffectiveDate)_XML.zip"
    default: throw SourceDiscoveryError("Unknown NATS source: \(source).")
    }
  }

  private static func airacCycles(at instant: Date) -> [AIRACCycle] {
    let current = AIRACCycle(containing: instant)
    return [current, current.next]
  }

  private static func airacDownload(
    source: String, cycle: AIRACCycle, url: String
  ) -> SourceDownload {
    SourceDownload(
      source: source, cycle: cycle.identifier, url: url,
      effectiveFrom: cycle.effectiveFrom.ISO8601Format(),
      effectiveUntil: cycle.effectiveUntil.ISO8601Format(), dateBasis: airacBasis)
  }
}
