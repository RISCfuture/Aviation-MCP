import Foundation
import MCP

/// A request for one AWC hazard product.
enum HazardRequest: Hashable, Sendable {
  /// The G-AIRMET snapshot `forecastHour` hours into the package in force at `packageTime`, or
  /// into the latest package when `packageTime` is nil.
  case gairmet(forecastHour: Int, packageTime: Date?)
  /// The SIGMETs in effect at a past time, or those currently issued when nil: U.S. domestic ones,
  /// convective SIGMETs included, and international ones.
  case sigmet(date: Date?)
  /// PIREPs and AIREPs observed in the `hours` before `endingAt`, or before now when nil.
  case pirep(boundingBox: String, hours: Int, endingAt: Date?)

  var product: String {
    switch self {
    case .gairmet: "gairmet"
    case .sigmet: "sigmet"
    case .pirep: "pirep"
    }
  }

  var parameters: [String: String] {
    var parameters = ["format": "json"]
    switch self {
    case .gairmet(let hour, let packageTime):
      parameters["fore"] = String(hour)
      parameters["date"] = packageTime.map { Self.truncated($0, toSeconds: 3600) }
    case .sigmet(let date):
      parameters["date"] = date.map { Self.truncated($0, toSeconds: 60) }
    case .pirep(let box, let hours, let endingAt):
      parameters["bbox"] = box
      parameters["age"] = String(hours)
      parameters["date"] = endingAt.map { Self.truncated($0, toSeconds: 60) }
    }
    return parameters
  }

  /// `date` rounded down, so requests for nearby times share a cached response.
  private static func truncated(_ date: Date, toSeconds seconds: TimeInterval) -> String {
    Date(timeIntervalSince1970: (date.timeIntervalSince1970 / seconds).rounded(.down) * seconds)
      .ISO8601Format()
  }
}

/// The entries AWC returned for one request.
struct HazardFeed: Sendable {
  var entries: [[String: Value]]
  var retrievedAt: Date
  var rateLimit: BudgetReport?
}

extension HazardFeed {
  /// Reads a response, which must be a list so that nothing else passes for a lack of hazards.
  init(payload: Value, retrievedAt: Date, rateLimit: BudgetReport?) throws {
    guard let list = payload.arrayValue else {
      throw WeatherFailure(
        provider: "awc", reason: "Upstream returned something other than a list of entries.",
        rateLimits: rateLimit)
    }
    // An entry that is not an object stays, empty, to be counted as unreadable.
    self.init(
      entries: list.map { $0.objectValue ?? [:] }, retrievedAt: retrievedAt, rateLimit: rateLimit)
  }
}
