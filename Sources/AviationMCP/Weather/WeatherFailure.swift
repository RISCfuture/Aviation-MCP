import Foundation
import MCP

protocol AviationWeatherError: Error {}

struct WeatherFailure: AviationWeatherError, LocalizedError, Codable, Sendable {
  let provider: String
  let reason: String
  var retryAt: Date?
  var retrySource = "local_estimate"
  var rateLimits: BudgetReport?
  var parsingGaps: [Value]?
  /// True when the failure reflects only the requesting call, such as its client's allowance or
  /// the time it had left, so the cache must not share it with other clients.
  var clientSpecific: Bool?
  /// True when the provider answered normally and nothing it holds covers the request, so the
  /// outcome is an absence of data rather than a provider failure.
  var noCoverage: Bool?

  var errorDescription: String? { "Weather provider unavailable." }
  var failureReason: String? { reason }
}
