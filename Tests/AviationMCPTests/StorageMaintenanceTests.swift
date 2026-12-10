import Foundation
import SQLKit
import Testing

@testable import AviationMCP

extension `Transactional publication` {
  @Test
  func `re-runs schema migrations over a deployed schema and publishes into it`() async throws {
    try await withDatabase { store in
      let sql = try store.database.sqlDatabase()
      try await sql.raw(
        "ALTER TABLE aviation_records ADD COLUMN supplemental JSONB NOT NULL DEFAULT '{}'"
      ).run()
      for _ in 0..<2 {
        try await AviationSchema().prepare(on: store.database)
        try await TerrainSchema().prepare(on: store.database)
        try await SearchIndexes().prepare(on: store.database)
        try await SourcePartitions().prepare(on: store.database)
      }
      try await Self.publishObstacles(store)
      #expect(try await store.snapshot().versions[.dof] != nil)
    }
  }

  @Test
  func `drops lapsed versions without records and admits the new sources when migrating`()
    async throws
  {
    try await withDatabase { store in
      let sql = try store.database.sqlDatabase()
      let hollow = Self.version(.dof)
      try await sql.raw(
        """
        INSERT INTO source_versions
          (id, source, cycle, effective_from, effective_until, checksum, parser_revision, validated)
        VALUES (\(bind: hollow.id), 'dof', 'old', now() - INTERVAL '2 days',
          now() - INTERVAL '1 day', 'x', 'x', TRUE)
        """
      ).run()
      try await SourcePartitions().prepare(on: store.database)
      #expect(
        try await sql.raw(
          "SELECT count(*) AS total FROM source_versions WHERE id = \(bind: hollow.id)"
        )
        .first(decodingColumn: "total", as: Int.self) == 0)
      let community = Self.version(.openaip, dataset: "CH")
      var record = AviationRecord.fixture(community)
      record.identityKeys = ["icao:LSZH"]
      record.country = "CH"
      try await store.publish([community], records: [record])
      let stored = try await sql.raw(
        "SELECT identity_keys, country FROM aviation_records WHERE version_id = \(bind: community.id)"
      ).first()
      #expect(try stored?.decode(column: "identity_keys", as: [String].self) == ["icao:LSZH"])
      #expect(try stored?.decode(column: "country", as: String.self) == "CH")
      #expect(try await store.snapshot().best(.openaip, dataset: "CH")?.version.id == community.id)
    }
  }

  @Test
  func `purges expired and never-fetched weather and vacuums afterwards`() async throws {
    try await withDatabase { store in
      let sql = try store.database.sqlDatabase()
      try await sql.raw(
        """
        INSERT INTO weather_cache(key, provider, fresh_until, lease_until, retry_at) VALUES
          ('expired', 'awc', now() - INTERVAL '1 day', NULL, NULL),
          ('never-fetched', 'awc', NULL, NULL, now() - INTERVAL '1 day'),
          ('backing-off', 'awc', NULL, NULL, now() + INTERVAL '1 hour'),
          ('fetching', 'awc', NULL, now() + INTERVAL '1 minute', NULL)
        """
      ).run()
      try await store.purge()
      let keys = try await sql.raw("SELECT key FROM weather_cache ORDER BY key")
        .all(decodingColumn: "key", as: String.self)
      #expect(keys == ["backing-off", "fetching"])
      let vacuumed = try await sql.raw(
        """
        SELECT count(*) AS total FROM pg_stat_user_tables
        WHERE relname IN ('aviation_records', 'weather_cache') AND last_vacuum IS NOT NULL
        """
      ).first(decodingColumn: "total", as: Int.self)
      #expect(vacuumed == 2)
    }
  }

  @Test
  func `publishes chunked datasets of a partitioned source independently`() async throws {
    try await withDatabase { store in
      let swiss = Self.version(.openaip, dataset: "CH")
      let german = Self.version(.openaip, dataset: "DE")
      let chunks = AsyncThrowingStream<[AviationRecord], any Error> { continuation in
        continuation.yield([.fixture(swiss)])
        continuation.yield([.fixture(german)])
        continuation.finish()
      }
      try await store.publish(versions: [swiss, german], chunks: chunks)
      let published = try await store.snapshot()
      #expect(published.best(.openaip, dataset: "CH")?.version.id == swiss.id)
      #expect(published.best(.openaip, dataset: "DE")?.version.id == german.id)
      let newerSwiss = Self.version(.openaip, dataset: "CH")
      try await store.publish([newerSwiss], records: [.fixture(newerSwiss)])
      let replaced = try await store.snapshot()
      #expect(replaced.best(.openaip, dataset: "CH")?.version.id == newerSwiss.id)
      #expect(replaced.best(.openaip, dataset: "DE")?.version.id == german.id)
      await #expect(throws: StorageError.self) {
        try await store.publish([Self.version(.openaip)], records: [])
      }
      let empty = Self.version(.openaip, dataset: "FR")
      await #expect(throws: StorageError.self) {
        try await store.publish(
          versions: [empty],
          chunks: AsyncThrowingStream<[AviationRecord], any Error> { $0.finish() })
      }
    }
  }
}
