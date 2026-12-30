import Fluent
import Foundation
import MCP
import SQLKit
import Testing

@testable import AviationMCP

extension `Transactional publication` {
  @Test
  func `withholds an incomplete community release and fails abandoned runs`() async throws {
    try await withDatabase { store in
      let region = Self.version(.ofm, dataset: "lbsr")
      try await store.publish(
        [region], records: [Self.airspace(region, type: "CTR"), Self.airspace(region, type: "TSA")])
      let published = try await store.snapshot().token
      try await Self.insertAbandonedRun(on: store.database.sqlDatabase())
      let truncated = Self.version(.ofm, dataset: "lbsr")
      await #expect(throws: IncompleteReleaseError.self) {
        try await Self.ingest(
          truncated, records: [Self.airspace(truncated, type: "TSA")], into: store)
      }
      #expect(try await store.snapshot().token == published)
      let outcomes = try await IngestionRun.query(on: store.database).all().map(\.outcome)
      #expect(outcomes.sorted() == ["failed", "withheld"])
      let reorganized = Self.version(.ofm, dataset: "lbsr")
      try await Self.ingest(
        reorganized, records: [Self.airspace(reorganized, type: "CTR")], into: store)
      #expect(try await store.snapshot().best(.ofm, dataset: "lbsr")?.version.id == reorganized.id)
    }
  }

  @Test
  func `publishes an incomplete official release and says what it lacks`() async throws {
    try await withDatabase { store in
      let complete = Self.version(.nasr)
      try await store.publish([complete], records: [.fixture(complete), Self.airport(complete)])
      let incomplete = Self.version(.nasr)
      try await Self.ingest(incomplete, records: [Self.airport(incomplete)], into: store)
      #expect(try await store.snapshot().best(.nasr)?.version.id == incomplete.id)
      let queries = PeriodicQueries(store: store)
      let found = try await queries.search(
        kinds: ["airport", "fixture"], sources: [.nasr], arguments: ToolArguments([:]))
      #expect(found.results.count == 1)
      #expect(found.completeness == "partial")
      #expect(found.warnings.contains { $0.contains("0 fixture records, compared with 1") })
      let missing = await #expect(throws: StorageError.self) {
        try await queries.search(
          kinds: ["fixture"], sources: [.nasr], arguments: ToolArguments([:]))
      }
      #expect(missing?.failureReason?.contains("does not mean they do not exist") == true)

      let successor = Self.version(.nasr)
      try await Self.ingest(successor, records: [Self.airport(successor)], into: store)
      let best = try await store.snapshot().best(.nasr)?.version
      #expect(best?.id == successor.id)
      #expect(best?.shortfalls.keys.sorted() == ["fixture"])
    }
  }

  @Test
  func `keeps a lapsed version's records only while its partition has no current version`()
    async throws
  {
    try await withDatabase { store in
      let sql = try store.database.sqlDatabase()
      let expired = SourceVersion(
        id: UUID(), source: .dof, cycle: "expired", effectiveFrom: .now.addingTimeInterval(-7200),
        effectiveUntil: .now.addingTimeInterval(-3600), checksum: String(repeating: "a", count: 64),
        parserRevision: "fixture", validated: true)
      try await store.publish([expired], records: [.fixture(expired)])
      #expect(try await Self.recordCount(expired, on: sql) == 1)
      let lapsed = try #require(try await store.snapshot().best(.dof))
      #expect(lapsed.status == .expired)
      #expect(lapsed.version.id == expired.id)
      #expect(try await store.snapshot().versions[.dof] == nil)
      let error = await #expect(throws: StorageError.self) {
        try await PeriodicQueries(store: store).search(
          kinds: ["obstacle"], sources: [.dof], arguments: ToolArguments([:]))
      }
      #expect(error?.failureReason?.contains("release expired expired at") == true)
      let replacement = Self.version(.dof)
      try await store.publish([replacement], records: [.fixture(replacement)])
      #expect(try await store.snapshot().best(.dof)?.version.id == replacement.id)
      #expect(try await Self.recordCount(expired, on: sql) == 0)
      #expect(try await Self.versionCount(expired, on: sql) == 0)
    }
  }

  @discardableResult
  private static func ingest(
    _ version: SourceVersion, records: [AviationRecord], into store: AviationStore
  ) async throws -> Bool {
    try await IngestionService(store: store).ingest(
      source: version.source.rawValue, checksum: version.checksum, parserRevision: "fixture"
    ) { StagedImport(versions: [version], records: records) }
  }

  private static func airspace(_ version: SourceVersion, type: String) -> AviationRecord {
    AviationRecord(
      versionID: version.id, kind: "airspace", id: type, identifier: type, name: type,
      data: ["airspace_type": .string(type)])
  }

  private static func airport(_ version: SourceVersion) -> AviationRecord {
    AviationRecord(
      versionID: version.id, kind: "airport", id: "OAK", identifier: "KOAK", name: "Oakland")
  }

  private static func insertAbandonedRun(on sql: any SQLDatabase) async throws {
    try await sql.raw(
      """
      INSERT INTO ingestion_runs (id, source, checksum, parser_revision, started_at, outcome)
      VALUES (\(bind: UUID()), 'dof', 'fixture', 'fixture', now() - INTERVAL '2 hours', 'staging')
      """
    ).run()
  }

  private static func recordCount(_ version: SourceVersion, on sql: any SQLDatabase) async throws
    -> Int?
  {
    try await sql.raw(
      "SELECT count(*) AS total FROM aviation_records WHERE version_id = \(bind: version.id)"
    ).first(decodingColumn: "total", as: Int.self)
  }

  private static func versionCount(_ version: SourceVersion, on sql: any SQLDatabase) async throws
    -> Int?
  {
    try await sql.raw(
      "SELECT count(*) AS total FROM source_versions WHERE id = \(bind: version.id)"
    ).first(decodingColumn: "total", as: Int.self)
  }
}
