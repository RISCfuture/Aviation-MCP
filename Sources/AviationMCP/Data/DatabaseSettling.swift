import Fluent
import SQLKit
import Vapor

/// Waits for a database that just started to stop dropping connections before writing begins.
///
/// An on-demand database refuses connections while it wakes and then drops the first ones it
/// accepts when its proxy restarts shortly after the server reports ready. Writing work is never
/// replayed, so it waits here instead.
enum DatabaseSettling {
  /// How long the server must have been up. The proxy restarted about 3.5 s after the server
  /// became ready; this leaves a wide margin.
  static let settlePeriod: Duration = .seconds(15)
  /// The longest the database may take to settle.
  static let limit: Duration = .seconds(120)

  /// How much longer to wait for a server that has been up for `uptime`.
  static func remaining(afterUptime uptime: Duration) -> Duration {
    max(.zero, settlePeriod - uptime)
  }

  /// Probes until the server's uptime reaches ``settlePeriod``, sleeping for the remainder
  /// between probes, and throws if that takes longer than ``limit``.
  static func wait(
    probe: () async throws -> Duration,
    sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
  ) async throws {
    var waited = Duration.zero
    while true {
      let remaining = remaining(afterUptime: try await probe())
      guard remaining > .zero else { return }
      guard waited + remaining <= limit else { throw StorageError.databaseUnsettled }
      try await sleep(remaining)
      waited += remaining
    }
  }
}

extension Database {
  /// Returns once the database has been up long enough to be past its startup connection drops.
  /// Call immediately before writing work, which is never replayed.
  func waitUntilSettled() async throws {
    let sql = try sqlDatabase()
    try await DatabaseSettling.wait {
      try await SQLConnectionAcquisition.run {
        let seconds = try await sql.raw(
          "SELECT EXTRACT(EPOCH FROM now() - pg_postmaster_start_time())::float8 AS uptime"
        ).first(decodingColumn: "uptime", as: Double.self)
        return .success(.seconds(seconds ?? 0))
      }
    }
  }
}

/// Runs `command` after the database has settled, for commands that write.
struct SettledDatabaseCommand: AnyAsyncCommand {
  let command: any AnyAsyncCommand

  var help: String { command.help }

  func run(using context: inout CommandContext) async throws {
    try await context.application.db.waitUntilSettled()
    try await command.run(using: &context)
  }

  func outputAutoComplete(using context: inout CommandContext) throws {
    try command.outputAutoComplete(using: &context)
  }

  func outputHelp(using context: inout CommandContext) throws {
    try command.outputHelp(using: &context)
  }

  func renderCompletionFunctions(using context: CommandContext, shell: Shell) -> String {
    command.renderCompletionFunctions(using: context, shell: shell)
  }
}
