import Fluent
import SQLKit

/// Partitions sources into datasets, admits the sources that join the FAA's, and adds the
/// identity keys and country that tie records of different sources to one entity, and an index
/// on the IATA code, which is an alias of an airport rather than part of its identity.
struct SourcePartitions: AsyncMigration {
  private static let indexNames = ["aviation_identity_keys", "aviation_iata_identifier"]

  /// Matches the unnamed source and expiry checks of the original schema along with the named
  /// checks that replace them, since each mentions a source the other does not.
  private static let constraintLookup = """
    SELECT conname FROM pg_constraint
    WHERE conrelid = 'source_versions'::regclass AND contype = 'c'
      AND (pg_get_constraintdef(oid) LIKE '%''nasr''%'
        OR pg_get_constraintdef(oid) LIKE '%''aircraft''%')
    """

  private static let columns = [
    "ALTER TABLE source_versions ADD COLUMN IF NOT EXISTS dataset TEXT NOT NULL DEFAULT ''",
    "ALTER TABLE source_versions ADD COLUMN IF NOT EXISTS checked_at TIMESTAMPTZ",
    "ALTER TABLE aviation_records ADD COLUMN IF NOT EXISTS identity_keys TEXT[]",
    "ALTER TABLE aviation_records ADD COLUMN IF NOT EXISTS country TEXT"
  ]

  private static let indexes = [
    """
    CREATE INDEX IF NOT EXISTS aviation_identity_keys
    ON aviation_records USING gin(identity_keys) WHERE identity_keys IS NOT NULL
    """,
    """
    CREATE INDEX IF NOT EXISTS aviation_iata_identifier
    ON aviation_records(kind, upper(data->>'iata_code'), version_id) WHERE data ? 'iata_code'
    """
  ]

  private static let sourceCheck = """
    ALTER TABLE source_versions ADD CONSTRAINT source_versions_known_source CHECK (source IN
      ('nasr', 'cifp', 'dof', 'aircraft', 'ourairports', 'openaip', 'uk_aip', 'uk_obstacles', 'ofm'))
    """

  private static let expiryCheck = """
    ALTER TABLE source_versions ADD CONSTRAINT source_versions_expiry_required CHECK (
      source IN ('aircraft', 'ourairports', 'openaip') OR effective_until IS NOT NULL)
    """

  /// Alters the tables in one short transaction, then builds the indexes in another: an index
  /// build takes only a lock that lets reads continue, whereas the alterations take locks that
  /// block them.
  func prepare(on database: any Database) async throws {
    try await database.withSQLTransaction { connection in
      let sql = try connection.sqlDatabase()
      try await sql.raw("SELECT pg_advisory_xact_lock(13799201)").run()
      try await sql.raw("SET LOCAL lock_timeout = '5s'").run()
      for statement in Self.columns {
        try await sql.raw(SQLQueryString(stringLiteral: statement)).run()
      }
      try await Self.replaceChecks([Self.sourceCheck, Self.expiryCheck], on: sql)
      try await Self.deleteLapsedVersionsWithoutRecords(on: sql)
    }
    try await database.withSQLTransaction { connection in
      let sql = try connection.sqlDatabase()
      try await sql.raw("SELECT pg_advisory_xact_lock(13799201)").run()
      for statement in Self.indexes {
        try await sql.raw(SQLQueryString(stringLiteral: statement)).run()
      }
    }
  }

  func revert(on database: any Database) async throws {
    try await database.withSQLTransaction { connection in
      let sql = try connection.sqlDatabase()
      try await sql.raw("SELECT pg_advisory_xact_lock(13799201)").run()
      try await sql.raw(
        "DELETE FROM source_versions WHERE source NOT IN ('nasr', 'cifp', 'dof', 'aircraft')"
      ).run()
      for index in Self.indexNames {
        try await sql.raw("DROP INDEX IF EXISTS \(ident: index)").run()
      }
      try await sql.raw("ALTER TABLE aviation_records DROP COLUMN IF EXISTS identity_keys").run()
      try await sql.raw("ALTER TABLE aviation_records DROP COLUMN IF EXISTS country").run()
      try await sql.raw("ALTER TABLE source_versions DROP COLUMN IF EXISTS dataset").run()
      try await sql.raw("ALTER TABLE source_versions DROP COLUMN IF EXISTS checked_at").run()
      try await Self.replaceChecks(
        [
          """
          ALTER TABLE source_versions ADD CHECK (source IN ('nasr', 'cifp', 'dof', 'aircraft'))
          """,
          "ALTER TABLE source_versions ADD CHECK (source = 'aircraft' OR effective_until IS NOT NULL)"
        ], on: sql)
    }
  }

  private static func replaceChecks(_ additions: [String], on sql: any SQLDatabase) async throws {
    for name in try await sql.raw(SQLQueryString(stringLiteral: constraintLookup))
      .all(decodingColumn: "conname", as: String.self)
    {
      try await sql.raw("ALTER TABLE source_versions DROP CONSTRAINT \(ident: name)").run()
    }
    for addition in additions {
      try await sql.raw(SQLQueryString(stringLiteral: addition)).run()
    }
  }

  /// A version that expired before expired data was kept has no records left to serve.
  private static func deleteLapsedVersionsWithoutRecords(on sql: any SQLDatabase) async throws {
    try await sql.raw(
      """
      DELETE FROM source_versions v WHERE v.effective_until <= now()
        AND NOT EXISTS (SELECT 1 FROM aviation_records r WHERE r.version_id = v.id)
      """
    ).run()
  }
}
