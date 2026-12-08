import Foundation
import MCP
import Vapor

/// A token-bucket refill rate and capacity.
struct AdmissionRate: Sendable {
  let requestsPerMinute: Double
  let burst: Double

  var perSecond: Double { requestsPerMinute / 60 }
}

/// The budget one key receives: a token bucket for tool calls plus a cap on in-flight requests.
struct AdmissionPolicy: Sendable {
  let rate: AdmissionRate
  let concurrency: Int
}

/// Budgets for individual clients, for hosted connectors' shared egress ranges, and for the
/// whole server.
struct AdmissionSettings: Sendable {
  var client = AdmissionPolicy(
    rate: AdmissionRate(requestsPerMinute: 60, burst: 20), concurrency: 2)
  var connector = AdmissionPolicy(
    rate: AdmissionRate(requestsPerMinute: 600, burst: 120), concurrency: 24)
  var connectorNetworks: [IPNetwork] = []
  var global = AdmissionRate(requestsPerMinute: 1200, burst: 200)
}

/// Proof of an admitted request, returned to the limiter when the request finishes.
struct AdmissionTicket: Sendable {
  fileprivate let key: IPNetwork?
}

/// The budget that refused a request.
enum AdmissionBudget: String, Sendable {
  /// An individual client's own budget.
  case `public`
  /// A hosted connector's shared egress-range budget.
  case connector
  /// The whole server's budget.
  case global
}

private struct AdmissionBudgetKey: StorageKey {
  typealias Value = AdmissionBudget
}

extension Vapor.Request {
  /// The budget that refused this request, recorded for logging and never sent to the client.
  var admissionBudget: AdmissionBudget? {
    get { storage[AdmissionBudgetKey.self] }
    set { storage[AdmissionBudgetKey.self] = newValue }
  }
}

enum AdmissionDecision: Sendable {
  case admitted(AdmissionTicket)
  case rateLimited(retryAfterSeconds: Int, budget: AdmissionBudget)
  case concurrencyLimited(budget: AdmissionBudget)
  /// The request costs more than a full bucket holds, so no wait admits it.
  case exceedsCapacity(maximumCost: Int, budget: AdmissionBudget)
}

/**
 Meters `/mcp` requests in memory on the single serving machine.

 Every request holds one of its key's concurrency slots while it runs, and each `tools/call` in it
 draws a token. Each client network (an IPv4 address or IPv6 /64) has its own bucket. Requests from
 a configured connector egress range share that range's larger budget, and every admitted request
 also draws from one global bucket.
 */
actor AdmissionLimiter {
  private static let pruneInterval = Duration.seconds(60)

  private let settings: AdmissionSettings
  private var buckets: [IPNetwork?: TokenBucket] = [:]
  private var inFlight: [IPNetwork?: Int] = [:]
  private var global: TokenBucket
  private var lastPrune: ContinuousClock.Instant

  init(settings: AdmissionSettings, now: ContinuousClock.Instant = .now) {
    self.settings = settings
    global = TokenBucket(rate: settings.global, now: now)
    lastPrune = now
  }

  func admit(_ address: IPAddress?, cost: Int, now: ContinuousClock.Instant = .now)
    -> AdmissionDecision
  {
    let key = budgetKey(for: address)
    let policy = policy(for: key)
    var bucket = buckets[key] ?? TokenBucket(rate: policy.rate, now: now)
    bucket.refill(policy.rate, at: now)
    global.refill(settings.global, at: now)
    buckets[key] = bucket
    defer { prune(at: now) }
    let demand = Double(cost)
    let ownBudget = ownBudget(for: key)
    let capacity = min(policy.rate.burst, settings.global.burst)
    guard demand <= capacity else {
      let limiting = policy.rate.burst <= settings.global.burst ? ownBudget : .global
      return .exceedsCapacity(maximumCost: Int(capacity), budget: limiting)
    }
    guard inFlight[key, default: 0] < policy.concurrency else {
      return .concurrencyLimited(budget: ownBudget)
    }
    guard bucket.tokens >= demand else {
      return .rateLimited(
        retryAfterSeconds: bucket.secondsUntil(demand, rate: policy.rate), budget: ownBudget)
    }
    guard global.tokens >= demand else {
      return .rateLimited(
        retryAfterSeconds: global.secondsUntil(demand, rate: settings.global), budget: .global)
    }
    buckets[key]?.tokens -= demand
    global.tokens -= demand
    inFlight[key, default: 0] += 1
    return .admitted(AdmissionTicket(key: key))
  }

  func release(_ ticket: AdmissionTicket) {
    inFlight[ticket.key, default: 1] -= 1
    if inFlight[ticket.key] == 0 { inFlight.removeValue(forKey: ticket.key) }
  }

  private func budgetKey(for address: IPAddress?) -> IPNetwork? {
    guard let address else { return nil }
    return settings.connectorNetworks.first { $0.contains(address) } ?? IPNetwork(client: address)
  }

  private func ownBudget(for key: IPNetwork?) -> AdmissionBudget {
    guard let key, settings.connectorNetworks.contains(key) else { return .public }
    return .connector
  }

  private func policy(for key: IPNetwork?) -> AdmissionPolicy {
    guard let key, settings.connectorNetworks.contains(key) else { return settings.client }
    return settings.connector
  }

  private func prune(at now: ContinuousClock.Instant) {
    guard lastPrune.duration(to: now) >= Self.pruneInterval else { return }
    lastPrune = now
    buckets = buckets.filter { key, bucket in
      var refilled = bucket
      refilled.refill(policy(for: key).rate, at: now)
      return inFlight[key] != nil || refilled.tokens < policy(for: key).rate.burst
    }
  }
}

private struct TokenBucket {
  var tokens: Double
  var updated: ContinuousClock.Instant

  init(rate: AdmissionRate, now: ContinuousClock.Instant) {
    tokens = rate.burst
    updated = now
  }

  mutating func refill(_ rate: AdmissionRate, at now: ContinuousClock.Instant) {
    let elapsed = max(.zero, updated.duration(to: now))
    tokens = min(rate.burst, tokens + elapsed / .seconds(1) * rate.perSecond)
    updated = max(updated, now)
  }

  func secondsUntil(_ demand: Double, rate: AdmissionRate) -> Int {
    max(1, Int(((demand - tokens) / rate.perSecond).rounded(.up)))
  }
}

/// Admits each `/mcp` POST through the admission limiter, charging its `tools/call` messages;
/// every other request passes free.
struct AdmissionMiddleware: AsyncMiddleware {
  let limiter: AdmissionLimiter
  let clients: ClientAddressResolver

  func respond(to request: Vapor.Request, chainingTo next: any AsyncResponder) async throws
    -> Vapor.Response
  {
    guard request.url.path == "/mcp", request.method == .POST else {
      return try await next.respond(to: request)
    }
    let body = try await request.body.collect(max: MCPGateway.maximumBodyBytes).get()
    let address = clients.address(of: request)
    switch await limiter.admit(address, cost: JSONRPCPayload(body).admissionCost) {
    case .admitted(let ticket):
      do {
        let client = address.map(IPNetwork.init(client:))
        let response = try await RequestClient.$key.withValue(client) {
          try await next.respond(to: request)
        }
        await limiter.release(ticket)
        return response
      } catch {
        await limiter.release(ticket)
        throw error
      }
    case .rateLimited(let seconds, let budget):
      request.admissionBudget = budget
      return Self.tooManyRequests(error: "server_rate_limit", retryAfterSeconds: seconds)
    case .concurrencyLimited(let budget):
      request.admissionBudget = budget
      return Self.tooManyRequests(error: "client_concurrency_limit", retryAfterSeconds: 1)
    case .exceedsCapacity(let maximumCost, let budget):
      request.admissionBudget = budget
      return Self.json(
        status: .badRequest,
        body: "{\"error\":\"too_many_tool_calls\",\"maximum_tool_calls\":\(maximumCost)}")
    }
  }

  private static func tooManyRequests(error: String, retryAfterSeconds: Int) -> Vapor.Response {
    let response = json(
      status: .tooManyRequests,
      body: "{\"error\":\"\(error)\",\"retry_after_seconds\":\(retryAfterSeconds)}")
    response.headers.replaceOrAdd(name: "Retry-After", value: String(retryAfterSeconds))
    return response
  }

  private static func json(status: HTTPStatus, body: String) -> Vapor.Response {
    Vapor.Response(
      status: status, headers: ["Content-Type": "application/json"], body: .init(string: body))
  }
}

/// A JSON-RPC request body, classified only as far as admission needs.
struct JSONRPCPayload {
  let messages: [Value]

  init(_ body: ByteBuffer?) {
    let value = body.flatMap {
      try? JSONDecoder().decode(Value.self, from: Data($0.readableBytesView))
    }
    messages = value?.arrayValue ?? value.map { [$0] } ?? []
  }

  /// The tokens the request draws: one per `tools/call`, or none for a batch the gateway rejects
  /// for its length before running anything.
  var admissionCost: Int {
    guard messages.count <= MCPGateway.maximumBatchMessages else { return 0 }
    return messages.count { $0.objectValue?["method"]?.stringValue == "tools/call" }
  }
}
