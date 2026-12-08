import PostgresKit
import Synchronization

/// Retries database work whose connection failed transiently, such as while a database proxy
/// restarts or an on-demand database wakes, refusing connections and then dropping the first
/// ones it accepts.
enum SQLConnectionAcquisition {
  private static let backoffRamp: [Duration] = [.milliseconds(500), .seconds(1)]
  private static let steadyRetryDelay: Duration = .seconds(2)
  private static let configuredWaitWindow = Mutex<Duration>(.seconds(15))

  /// How long retries may start after the first attempt, from `DATABASE_WAIT_SECONDS`.
  static var waitWindow: Duration {
    get { configuredWaitWindow.withLock { $0 } }
    set { configuredWaitWindow.withLock { $0 = newValue } }
  }

  /// Delays that back off to a steady interval and continue throughout ``waitWindow``.
  static var backoffDelays: [Duration] {
    let remaining = waitWindow - backoffRamp.reduce(.zero, +)
    let steadyCount = max(0, Int((remaining / steadyRetryDelay).rounded(.up)))
    return backoffRamp + Array(repeating: steadyRetryDelay, count: steadyCount)
  }

  static func run<Value: Sendable>(
    retryDelays: [Duration] = backoffDelays,
    _ acquire: @Sendable () async throws -> Result<Value, any Error>
  ) async throws -> Value {
    let deadline = ContinuousClock.now.advanced(by: waitWindow)
    var failures = 0
    while true {
      try Task.checkCancellation()
      let outcome: Result<Value, any Error>
      do {
        outcome = try await acquire()
      } catch {
        guard failures < retryDelays.count, isTransient(error),
          ContinuousClock.now.advanced(by: retryDelays[failures]) < deadline
        else { throw error }
        try await Task.sleep(for: retryDelays[failures])
        failures += 1
        continue
      }
      // A returned failure belongs to work on a leased connection and must not be replayed.
      return try outcome.get()
    }
  }

  static func isTransient(_ error: any Error) -> Bool {
    if let error = error as? ChannelError { return error == .ioOnClosedChannel }
    guard let error = error as? PSQLError else { return false }
    switch error.code {
    case .serverClosedConnection, .connectionError, .uncleanShutdown: return true
    case .server: return ["57P01", "57P03"].contains(error.serverInfo?[.sqlState] ?? "")
    default: return false
    }
  }
}
