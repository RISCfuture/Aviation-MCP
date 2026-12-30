import Fluent
import Foundation
import MCP
import SQLKit

struct AviationRecord: Codable, Sendable {
  let versionID: UUID
  let kind: String
  let id: String
  let identifier: String
  let name: String
  var airport: String?
  var sequence: Int?
  var elevationMSLFeet: Double?
  var heightAGLFeet: Double?
  var geometry: Value?
  /// Keys such as `icao:KSQL` shared by records of different sources that describe one entity.
  var identityKeys: [String]?
  /// The ISO territory of the record, which differs from the issuing country for territories.
  var country: String?
  var data: [String: Value] = [:]
}

struct AviationStore: Sendable {
  let database: any Database

  func snapshot() async throws -> SourceSnapshot {
    try await withSnapshot { _, snapshot in snapshot }
  }

  func withSnapshot<Result: Sendable>(
    _ operation: @escaping @Sendable (any SQLDatabase, SourceSnapshot) async throws -> Result
  ) async throws -> Result {
    try await database.withReadOnlySQLTransaction { database in
      let sql = try database.sqlDatabase()
      try await sql.raw("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ").run()
      try await sql.raw("SET LOCAL statement_timeout = '10s'").run()
      let instant = try await Self.instant(on: sql)
      let versions = try await Self.publishedVersions(on: sql)
      return try await operation(sql, SourceCatalog(versions: versions).snapshot(at: instant))
    }
  }

  /// Publishes versions with their records, which arrive in chunks too large to hold together.
  func publish(_ versions: [SourceVersion], records: [AviationRecord]) async throws {
    let chunks = AsyncThrowingStream<[AviationRecord], any Error> { continuation in
      continuation.yield(SpatialOrder.sorted(records))
      continuation.finish()
    }
    try await publish(versions: versions, chunks: chunks)
  }

  /// Publishes versions in one transaction, inserting each chunk as it arrives. Fails, publishing
  /// nothing, when a chunk references an unknown version, a version has no records, or `verify`
  /// throws.
  ///
  /// - Parameters:
  ///   - finalValidation: Called once every chunk is inserted; its validation entries are merged
  ///     into the version with the matching identifier.
  ///   - verify: Called with the inserted versions, whose validation holds their record counts, and
  ///     with their airspace by type.
  ///   - reclaimsSpace: Whether to vacuum afterwards. A caller publishing many times vacuums once
  ///     with ``purge()``.
  func publish(
    versions: [SourceVersion], chunks: some AsyncSequence<[AviationRecord], any Error> & Sendable,
    finalValidation: @escaping @Sendable () -> [UUID: [String: Value]] = { [:] },
    verify: (@Sendable ([SourceVersion], AirspaceTypeCounts) throws -> Void)? = nil,
    reclaimsSpace: Bool = true
  ) async throws {
    try Self.validate(versions)
    try await database.waitUntilSettled()
    try await database.withSQLTransaction { database in
      let sql = try database.sqlDatabase()
      try await sql.raw("SELECT pg_advisory_xact_lock(13799201)").run()
      let instant = try await Self.instant(on: sql)
      let existing = try await Self.publishedVersions(on: sql)
      for version in versions {
        try await Self.insert(version, on: sql)
      }
      try await Self.insert(chunks, of: versions, on: sql)
      try await Self.merge(finalValidation(), on: sql)
      try await sql.raw("ANALYZE aviation_records").run()
      for version in versions { try await Self.recordValidation(version.id, on: sql) }
      if let verify {
        let ids = versions.map(\.id)
        try verify(
          try await Self.versions(ids, on: sql), try await Self.airspaceTypeCounts(of: ids, on: sql)
        )
      }
      try await Self.activate(
        SourceCatalog(versions: existing + versions).retained(at: instant), on: sql)
      try await Self.purge(on: sql)
    }
    if reclaimsSpace { await reclaimPurgedSpace() }
  }

  func purge() async throws {
    try await database.waitUntilSettled()
    try await database.withSQLTransaction { database in
      let sql = try database.sqlDatabase()
      try await sql.raw("SELECT pg_advisory_xact_lock(13799201)").run()
      let instant = try await Self.instant(on: sql)
      let existing = try await Self.publishedVersions(on: sql)
      try await Self.activate(SourceCatalog(versions: existing).retained(at: instant), on: sql)
      try await Self.purge(on: sql)
    }
    await reclaimPurgedSpace()
  }

  /// Vacuums the tables purging deletes from in bulk while the caller still holds a connection, so
  /// the database cannot idle and stop partway through. Autovacuum retries after a failure.
  private func reclaimPurgedSpace() async {
    do {
      try await database.sqlDatabase().raw("VACUUM (ANALYZE) aviation_records, weather_cache").run()
    } catch {
      database.logger.warning("Vacuum after purge failed: \(error)")
    }
  }

  private static func activate(_ versions: [SourceVersion], on sql: any SQLDatabase) async throws {
    let manifestID = UUID()
    try await sql.raw("INSERT INTO manifests(id) VALUES (\(bind: manifestID))").run()
    for version in versions {
      try await sql.raw(
        """
        INSERT INTO manifest_versions(manifest_id, version_id)
        VALUES (\(bind: manifestID), \(bind: version.id))
        """
      ).run()
    }
    try await sql.raw(
      """
      INSERT INTO active_manifest(singleton, manifest_id) VALUES (TRUE, \(bind: manifestID))
      ON CONFLICT(singleton) DO UPDATE SET manifest_id = excluded.manifest_id
      """
    ).run()
  }

  /// Records that a check just found these published versions to be the newest data.
  func confirmCurrent(_ versionIDs: [UUID]) async throws {
    try await database.sqlDatabase().raw(
      "UPDATE source_versions SET checked_at = now() WHERE id = ANY(\(bind: versionIDs))"
    ).run()
  }

  private static func publishedVersions(on sql: any SQLDatabase) async throws -> [SourceVersion] {
    try await sql.raw(
      """
      SELECT v.* FROM source_versions v
      JOIN manifest_versions mv ON mv.version_id = v.id
      JOIN active_manifest m ON m.manifest_id = mv.manifest_id
      """
    ).all(decoding: SourceVersion.self, keyDecodingStrategy: .convertFromSnakeCase)
  }

  private static func instant(on sql: any SQLDatabase) async throws -> Date {
    guard
      let instant = try await sql.raw("SELECT transaction_timestamp() AS instant")
        .first(decodingColumn: "instant", as: Date.self)
    else {
      throw StorageError.requiresPostgreSQL
    }
    return instant
  }

  private static func insert(_ version: SourceVersion, on sql: any SQLDatabase) async throws {
    try await sql.raw(
      """
      INSERT INTO source_versions
        (id, source, dataset, cycle, effective_from, effective_until, checksum, parser_revision,
         validated, imported_at, validation)
      VALUES (\(bind: version.id), \(bind: version.source.rawValue), \(bind: version.dataset),
        \(bind: version.cycle),
        \(bind: version.effectiveFrom), \(bind: version.effectiveUntil), \(bind: version.checksum),
        \(bind: version.parserRevision), TRUE, \(bind: version.importedAt),
        \(bind: try Normalization.jsonText(.object(version.validation ?? [:])))::jsonb)
      """
    ).run()
  }

  private static let insertBatchSize = 1000

  private static func insert(
    _ chunks: some AsyncSequence<[AviationRecord], any Error>, of versions: [SourceVersion],
    on sql: any SQLDatabase
  ) async throws {
    let identifiers = Set(versions.map(\.id))
    var populated = Set<UUID>()
    for try await chunk in chunks {
      guard chunk.allSatisfy({ identifiers.contains($0.versionID) }) else {
        throw StorageError.invalidImport("Records reference an unknown source version.")
      }
      populated.formUnion(chunk.map(\.versionID))
      for offset in stride(from: 0, to: chunk.count, by: insertBatchSize) {
        try await insert(Array(chunk[offset..<min(offset + insertBatchSize, chunk.count)]), on: sql)
      }
    }
    guard populated == identifiers else {
      throw StorageError.invalidImport(
        "Publication requires validated, nonempty data and source metadata.")
    }
  }

  private static func insert(_ records: [AviationRecord], on sql: any SQLDatabase) async throws {
    guard let json = String(data: try JSONEncoder().encode(records), encoding: .utf8) else {
      throw StorageError.invalidImport("Import records are not UTF-8.")
    }
    try await sql.raw(
      """
      INSERT INTO aviation_records
        (version_id, kind, id, identifier, name, airport, sequence,
         elevation_msl_ft, height_agl_ft, geometry, identity_keys, country, data)
      SELECT "versionID", kind, id, identifier, name, airport, sequence,
        "elevationMSLFeet", "heightAGLFeet",
        ST_SetSRID(ST_GeomFromGeoJSON(geometry::text), 4326)::geography,
        "identityKeys", country, data
      FROM jsonb_to_recordset(\(bind: json)::jsonb) AS r(
        "versionID" uuid, kind text, id text, identifier text, name text,
        airport text, sequence integer, "elevationMSLFeet" double precision,
        "heightAGLFeet" double precision, geometry jsonb, "identityKeys" text[],
        country text, data jsonb)
      """
    ).run()
  }

  private static func recordValidation(_ versionID: UUID, on sql: any SQLDatabase) async throws {
    try await sql.raw(
      """
      UPDATE source_versions SET validation = COALESCE(validation, '{}'::jsonb) || (
        SELECT jsonb_build_object('record_counts', jsonb_object_agg(kind, total),
          'spatial_counts', jsonb_object_agg(kind, spatial),
          'records_with_warnings', sum(warnings), 'outcome',
          CASE WHEN COALESCE((validation->'parse_errors'->>'count')::int, 0) > 0
            THEN 'partial' ELSE 'validated' END)
        FROM (SELECT kind, count(*) AS total, count(geometry) AS spatial,
          count(*) FILTER (WHERE data ? 'source_warnings') AS warnings
          FROM aviation_records WHERE version_id = \(bind: versionID) GROUP BY kind) counts
      ) WHERE id = \(bind: versionID)
      """
    ).run()
    try await sql.raw(
      """
      UPDATE source_versions SET validation = validation || jsonb_build_object(
        'spatial_limitations', COALESCE((
          SELECT jsonb_object_agg(kind, warnings) FROM (
            SELECT kind, jsonb_agg(DISTINCT warning) AS warnings
            FROM aviation_records
            CROSS JOIN LATERAL jsonb_array_elements_text(
              COALESCE(data->'geometry_limitations', '[]'::jsonb)) AS warning
            WHERE version_id = \(bind: versionID) GROUP BY kind
          ) limitations
        ), '{}'::jsonb)) WHERE id = \(bind: versionID)
      """
    ).run()
  }

  private static func purge(on sql: any SQLDatabase) async throws {
    try await sql.raw(
      """
      DELETE FROM manifests WHERE id NOT IN (SELECT manifest_id FROM active_manifest)
      """
    ).run()
    try await sql.raw(
      "DELETE FROM source_versions WHERE id NOT IN (SELECT version_id FROM manifest_versions)"
    ).run()
    try await sql.raw("DELETE FROM provider_budgets WHERE window_end <= now()").run()
    try await sql.raw("DELETE FROM provider_cooldowns WHERE retry_at <= now()").run()
    try await sql.raw("DELETE FROM admission_buckets WHERE updated_at < now() - INTERVAL '1 hour'")
      .run()
    try await sql.raw(
      """
      DELETE FROM weather_cache WHERE COALESCE(fresh_until, '-infinity') < now() AND
        COALESCE(lease_until, '-infinity') < now() AND COALESCE(retry_at, '-infinity') < now()
      """
    ).run()
  }

  private static func validate(_ versions: [SourceVersion]) throws {
    guard !versions.isEmpty, Set(versions.map(\.partition)).count == versions.count else {
      throw StorageError.invalidImport("Each publication requires distinct sources.")
    }
    for version in versions {
      guard version.validated, !version.cycle.isEmpty, !version.parserRevision.isEmpty,
        version.checksum.count == 64, version.checksum.allSatisfy(\.isHexDigit),
        version.effectiveUntil.map({ $0 > version.effectiveFrom }) != false,
        !version.source.requiresExpiry || version.effectiveUntil != nil,
        version.source.partitioned != version.dataset.isEmpty
      else {
        throw StorageError.invalidImport(
          "Publication requires validated, nonempty data and source metadata.")
      }
    }
    let navigation = versions.filter { [.nasr, .cifp].contains($0.source) }
    guard let first = navigation.first else { return }
    guard
      navigation.allSatisfy({
        $0.cycle == first.cycle && $0.effectiveFrom == first.effectiveFrom
          && $0.effectiveUntil == first.effectiveUntil
      })
    else {
      throw StorageError.invalidImport(
        "NASR and CIFP published together must share the same effective cycle.")
    }
  }
}

extension AviationStore {
  private static func versions(_ identifiers: [UUID], on sql: any SQLDatabase) async throws
    -> [SourceVersion]
  {
    try await sql.raw("SELECT * FROM source_versions WHERE id = ANY(\(bind: identifiers))")
      .all(decoding: SourceVersion.self, keyDecodingStrategy: .convertFromSnakeCase)
  }

  private static func merge(_ validation: [UUID: [String: Value]], on sql: any SQLDatabase)
    async throws
  {
    for (identifier, entries) in validation where !entries.isEmpty {
      try await sql.raw(
        """
        UPDATE source_versions SET validation = COALESCE(validation, '{}'::jsonb)
          || \(bind: try Normalization.jsonText(.object(entries)))::jsonb
        WHERE id = \(bind: identifier)
        """
      ).run()
    }
  }
}
