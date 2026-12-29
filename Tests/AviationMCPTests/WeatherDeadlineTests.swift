import Foundation
import MCP
import Testing
import Vapor

@testable import AviationMCP

extension `Transactional publication` {
  @Test(arguments: [(secondsLeft: 4.0, attempts: 1), (secondsLeft: 2.5, attempts: 0)])
  func `gives up on a slow provider in time to answer without sharing the failure`(
    secondsLeft: Double, attempts: Int
  ) async throws {
    try await withDatabase { store in
      let slow = FetchCounter()
      let limits = [BudgetLimit(period: .day, units: 5)]
      let deadline = ContinuousClock.now + .seconds(secondsLeft)
      let context = ToolCallContext(
        flyRequestID: nil, deadline: deadline, logger: Logger(label: "test"))
      let failure = await #expect(throws: WeatherFailure.self) {
        try await ToolCallContext.$current.withValue(context) {
          try await Self.http(store) { request in
            await slow.increment()
            try await Task.sleep(for: Duration(try #require(request.timeout)))
            throw URLError(.timedOut)
          }.get(provider: "awc", url: "https://example.invalid/slow", units: 1, limits: limits)
        }
      }
      #expect(failure != nil)
      #expect(ContinuousClock.now < deadline)
      #expect(await slow.count == attempts)
      let retried = try await Self.http(store) { _ in
        ClientResponse(status: .ok, body: ByteBuffer(string: "[]"))
      }.get(provider: "awc", url: "https://example.invalid/slow", units: 1, limits: limits)
      #expect(!retried.cacheHit)
    }
  }

  private static func http(
    _ store: AviationStore, send: @escaping @Sendable (ClientRequest) async throws -> ClientResponse
  ) -> WeatherHTTP {
    WeatherHTTP(
      cache: WeatherCache(database: store.database),
      budgets: ProviderBudgets(database: store.database), send: send)
  }
}
