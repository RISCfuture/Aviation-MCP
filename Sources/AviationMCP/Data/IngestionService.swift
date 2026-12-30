import Fluent
import Foundation
import SQLKit

struct IngestionService: Sendable {
  /// Longer than any ingestion machine runs, so an older run that is still staging was abandoned.
  private static let abandonedAfter = "1 hour"

  let store: AviationStore

  /// Stages a release with `operation` and publishes it, returning false when its content is
  /// already published.
  @discardableResult
  func ingest(
    source: String, checksum: String, parserRevision: String,
    operation: @Sendable () async throws -> StagedImport
  ) async throws -> Bool {
    let result = try await recorded(
      source: source, checksum: checksum, parserRevision: parserRevision
    ) {
      var staged = try await operation()
      let snapshot = try await store.snapshot()
      if let repeated = staged.repeated(in: snapshot.published) {
        try await store.confirmCurrent(repeated.map(\.id))
        return .unchanged(versions: staged.versions.map(\.cycle))
      }
      staged = try await store.completeness(replacing: staged.versions).verified(staged)
      try await store.publish(staged.versions, records: staged.records)
      return .published(
        parseErrors: staged.versions.reduce(0) { $0 + $1.parseErrorCount },
        details: [
          "records": String(staged.records.count),
          "versions": staged.versions.map { $0.id.uuidString }.joined(separator: ",")
        ])
    }
    return result.outcome != "unchanged"
  }

  /// Runs `operation` under an `ingestion_runs` row that records how it ended.
  func recorded(
    source: String, checksum: String, parserRevision: String,
    operation: @Sendable () async throws -> RunResult
  ) async throws -> RunResult {
    try await failAbandonedRuns()
    let run = IngestionRun(source: source, checksum: checksum, parserRevision: parserRevision)
    try await run.create(on: store.database)
    do {
      let result = try await operation()
      run.outcome = result.outcome
      run.details = result.details
    } catch {
      run.outcome = error is IncompleteReleaseError ? "withheld" : "failed"
      run.details = [
        "reason": String(
          ((error as? any LocalizedError)?.failureReason ?? String(describing: error)).prefix(2048))
      ]
      run.finishedAt = .now
      try await run.update(on: store.database)
      throw error
    }
    run.finishedAt = .now
    try await run.update(on: store.database)
    return RunResult(outcome: run.outcome, details: run.details)
  }

  /// How an ingestion run ended.
  struct RunResult: Sendable {
    let outcome: String
    let details: [String: String]

    static func unchanged(versions: [String]) -> Self {
      Self(outcome: "unchanged", details: ["versions": versions.joined(separator: ",")])
    }

    static func published(parseErrors: Int, details: [String: String]) -> Self {
      Self(
        outcome: parseErrors == 0 ? "published" : "published_partial",
        details: details.merging(["parse_errors": String(parseErrors)]) { first, _ in first })
    }
  }

  private func failAbandonedRuns() async throws {
    try await store.database.sqlDatabase().raw(
      """
      UPDATE ingestion_runs SET outcome = 'failed', finished_at = now(),
        details = details || '{"reason": "The ingestion process stopped before finishing."}'
      WHERE outcome = 'staging' AND started_at < now() - \(bind: Self.abandonedAfter)::interval
      """
    ).run()
  }
}

// Each mutable Fluent model instance belongs to one ingestion operation.
final class IngestionRun: Model, @unchecked Sendable {
  static let schema = "ingestion_runs"

  @ID(key: .id) var id: UUID?
  @Field(key: "source") var source: String
  @Field(key: "checksum") var checksum: String
  @Field(key: "parser_revision") var parserRevision: String
  @Timestamp(key: "started_at", on: .create) var startedAt: Date?
  @OptionalField(key: "finished_at") var finishedAt: Date?
  @Field(key: "outcome") var outcome: String
  @Field(key: "details") var details: [String: String]

  init() {}

  init(source: String, checksum: String, parserRevision: String) {
    id = UUID()
    self.source = source
    self.checksum = checksum
    self.parserRevision = parserRevision
    outcome = "staging"
    details = [:]
  }
}
