import Crypto
import Foundation
import MCP
import NIOCore
import Vapor

struct WeatherHTTP: Sendable {
  let cache: WeatherCache
  let budgets: ProviderBudgets
  var allowance = ClientAllowance()
  /// Pauses before each retry of a transient failure. Three attempts of `attemptTimeout` plus
  /// these pauses stay under the cache's 25-second waiter limit and 30-second lease.
  var retryDelays: [Duration] = [.seconds(1), .seconds(2)]
  let send: @Sendable (ClientRequest) async throws -> ClientResponse

  private static let attemptTimeout: Duration = .seconds(6)
  /// The least time an attempt is worth starting with.
  private static let shortestAttempt: Duration = .seconds(1)
  private static let transientRetryInterval: TimeInterval = 10
  private static let defaultRetryInterval: TimeInterval = 30

  func get(provider: String, url: String, units: Double, limits: [BudgetLimit]) async throws
    -> CachedWeather
  {
    let key = "\(provider):\(SHA256.hash(data: Data(url.utf8)))"
    return try await cache.value(key: key, provider: provider) {
      guard Self.timeForAttempt() != nil else { throw Self.outOfTime(provider: provider) }
      let client = RequestClient.key
      if let client {
        try await reserveShare(provider: provider, client: client, units: units, limits: limits)
      }
      let report = try await budgets.reserve(provider: provider, units: units, limits: limits)
      guard report.allowed else {
        if let client {
          try await allowance.refund(
            provider: provider, client: client, units: units, limits: limits)
        }
        throw WeatherFailure(
          provider: provider, reason: "Provider budget or retry window is exhausted.",
          retryAt: report.retryAt.flatMap { ISO8601DateFormatter().date(from: $0) },
          retrySource: report.retrySource ?? "local_estimate", rateLimits: report)
      }
      do {
        return try await fetch(provider: provider, url: url, report: report)
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        var failure =
          error as? WeatherFailure
          ?? WeatherFailure(
            provider: provider, reason: "Upstream request failed or returned invalid data.")
        failure.rateLimits = failure.rateLimits ?? report
        failure.retryAt = failure.retryAt ?? .now.addingTimeInterval(30)
        throw failure
      }
    }
  }

  private func reserveShare(
    provider: String, client: IPNetwork, units: Double, limits: [BudgetLimit]
  ) async throws {
    guard
      let retry = try await allowance.reserve(
        provider: provider, client: client, units: units, limits: limits)
    else { return }
    throw WeatherFailure(
      provider: provider,
      reason: "This client has used its share of the provider budget; retry after the reset time.",
      retryAt: retry, clientSpecific: true)
  }

  /// The timeout for an attempt starting after `delay`: ``attemptTimeout``, or what the tool call
  /// has left when that is less; `nil` when too little is left to be worth starting.
  private static func timeForAttempt(after delay: Duration = .zero) -> Duration? {
    guard let deadline = ToolCallContext.fetchDeadline else { return attemptTimeout }
    let remaining = ContinuousClock.now.advanced(by: delay).duration(to: deadline)
    return remaining < shortestAttempt ? nil : min(attemptTimeout, remaining)
  }

  private static func outOfTime(provider: String, report: BudgetReport? = nil) -> WeatherFailure {
    WeatherFailure(
      provider: provider, reason: "The provider did not answer in the time this request had left.",
      retryAt: .now, rateLimits: report, clientSpecific: true)
  }

  /// Fetches once and retries transient failures after each of `retryDelays` that leaves time for
  /// another attempt.
  private func fetch(provider: String, url: String, report: BudgetReport) async throws -> Value {
    for delay in retryDelays {
      do {
        return try await attempt(provider: provider, url: url, report: report)
      } catch let error as TransientFailure {
        guard Self.timeForAttempt(after: delay) != nil else { throw error.failure }
        try await Task.sleep(for: delay)
      }
    }
    do {
      return try await attempt(provider: provider, url: url, report: report)
    } catch let error as TransientFailure {
      throw error.failure
    }
  }

  private func attempt(provider: String, url: String, report: BudgetReport) async throws -> Value {
    guard let timeout = Self.timeForAttempt() else {
      throw Self.outOfTime(provider: provider, report: report)
    }
    let request = ClientRequest(
      method: .GET, url: URI(string: url),
      headers: ["User-Agent": "aviation-mcp.org/0.1", "Accept": "application/json"],
      timeout: TimeAmount(timeout))
    let response = try await transmit(
      request, timeout: timeout, provider: provider, report: report)
    guard (200..<300).contains(response.status.code) else {
      throw try await upstreamFailure(response, provider: provider, report: report)
    }
    if response.status == .noContent { return .array([]) }
    guard let body = response.body, body.readableBytes <= 2_097_152 else {
      throw WeatherFailure(
        provider: provider, reason: "Upstream response is empty or exceeds the size limit.")
    }
    return try JSONDecoder().decode(Value.self, from: Data(body.readableBytesView))
  }

  private func transmit(
    _ request: ClientRequest, timeout: Duration, provider: String, report: BudgetReport
  ) async throws -> ClientResponse {
    do {
      return try await send(request)
    } catch {
      try Task.checkCancellation()
      guard timeout == Self.attemptTimeout else {
        throw Self.outOfTime(provider: provider, report: report)
      }
      throw TransientFailure(
        failure: WeatherFailure(
          provider: provider, reason: "Upstream request failed or timed out.",
          retryAt: .now.addingTimeInterval(Self.transientRetryInterval), rateLimits: report))
    }
  }

  private func upstreamFailure(_ response: ClientResponse, provider: String, report: BudgetReport)
    async throws -> any Error
  {
    let supplied = Self.retryDate(response.headers.first(name: "Retry-After"), now: .now)
    let isTransient = supplied == nil && response.status.code >= 500
    let retry =
      supplied
      ?? .now.addingTimeInterval(
        isTransient ? Self.transientRetryInterval : Self.defaultRetryInterval)
    let source = supplied == nil ? "local_estimate" : "upstream"
    if response.status == .tooManyRequests || supplied != nil {
      try await budgets.coolDown(provider: provider, until: retry, source: source)
    }
    let failure = WeatherFailure(
      provider: provider, reason: "Upstream returned HTTP \(response.status.code).", retryAt: retry,
      retrySource: source, rateLimits: report)
    return isTransient ? TransientFailure(failure: failure) : failure
  }

  static func retryDate(_ text: String?, now: Date) -> Date? {
    guard let text else { return nil }
    if let seconds = TimeInterval(text), seconds.isFinite, seconds >= 0 {
      return now.addingTimeInterval(seconds)
    }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = .gmt
    formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
    return formatter.date(from: text).map { max(now, $0) }
  }

  /// A failure worth retrying: a 5xx without `Retry-After`, a timeout, or a connection error.
  private struct TransientFailure: Error {
    let failure: WeatherFailure
  }
}
