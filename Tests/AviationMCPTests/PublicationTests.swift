import Fluent
import FluentPostgresDriver
import Foundation
import MCP
import PostgresKit
import SQLKit
import Testing
import Vapor
import VaporTesting

@testable import AviationMCP

@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["TEST_DATABASE_URL"] != nil))
struct `Transactional publication` {
  @Test
  func `repairs an invalid identifier index and preserves a valid one`() async throws {
    try await withDatabase { store in
      let sql = try await Self.makeInvalidIdentifierIndex(store)
      #expect(try await Self.identifierIndexState(sql).valid == false)
      try await IdentifierLookupIndex().prepare(on: store.database)
      let repaired = try await Self.identifierIndexState(sql)
      #expect(repaired.valid)
      try await IdentifierLookupIndex().prepare(on: store.database)
      #expect(try await Self.identifierIndexState(sql).oid == repaired.oid)
    }
  }

  @Test
  func `keeps the service ready while individual datasets are unavailable`() async throws {
    try await withDatabase { store in
      try await withApp { app in
        registerOperations(
          app, store: store, groups: [.airports], metrics: ServerMetrics(),
          readinessLifetime: .zero)
        try await app.testing().test(.GET, "/ready") { response in
          #expect(response.status == .ok)
          let body = try response.content.decode([String: String].self)
          #expect(body["status"] == "ready")
          #expect(body["data_status"] == "degraded")
          #expect(body["unavailable_sources"] == "nasr")
        }
        let nasr = Self.version(.nasr)
        let cifp = Self.version(.cifp)
        try await store.publish([nasr, cifp], records: [.fixture(nasr), .fixture(cifp)])
        try await app.testing().test(.GET, "/ready") { response in
          #expect(response.status == .ok)
          let body = try response.content.decode([String: String].self)
          #expect(body["data_status"] == "available")
          #expect(body["unavailable_sources"] == "")
        }
      }
    }
  }

  @Test
  func `publishes complete source pairs and rolls back invalid batches`() async throws {
    try await withDatabase { store in
      var nasr = Self.version(.nasr)
      nasr.validation = ["download": .object(["dateBasis": "published release schedule"])]
      let cifp = Self.version(.cifp)
      try await store.publish([nasr, cifp], records: [.fixture(nasr), .fixture(cifp)])
      let snapshot = try await store.snapshot()
      #expect(snapshot.best(.nasr)?.version.id == nasr.id)
      #expect(snapshot.best(.cifp)?.version.id == cifp.id)
      let sql = try store.database.sqlDatabase()
      let validation = try await sql.raw(
        "SELECT validation FROM source_versions WHERE id = \(bind: nasr.id)"
      ).first(decodingColumn: "validation", as: [String: Value].self)
      #expect(validation?["record_counts"]?.objectValue?["fixture"] == 1)
      #expect(validation?["download"] == nasr.validation?["download"])
      await #expect(throws: StorageError.self) {
        try await store.publish([Self.version(.nasr)], records: [])
      }
      let failedNASR = Self.version(.nasr)
      let failedCIFP = Self.version(.cifp)
      let ingestion = IngestionService(store: store)
      await #expect(throws: (any Error).self) {
        try await ingestion.ingest(
          source: "nasr+cifp", checksum: failedNASR.checksum, parserRevision: "fixture"
        ) {
          StagedImport(
            versions: [failedNASR, failedCIFP],
            records: [.fixture(failedNASR), .fixture(failedNASR), .fixture(failedCIFP)])
        }
      }
      #expect(
        try await IngestionRun.query(on: store.database).filter(\.$outcome == "failed").count() == 1
      )
      #expect(try await store.snapshot().token == snapshot.token)
      let metrics = try await DatabaseMetrics(database: store.database).render()
      #expect(
        metrics.contains("aviation_ingestion_runs{source=\"nasr+cifp\",outcome=\"failed\"} 1"))
    }
  }

  @Test
  func `reports spatial coverage limitations even when no boundary points match`() async throws {
    try await withDatabase { store in
      var nasr = Self.version(.nasr)
      nasr.validation = [
        "parse_errors": .object([
          "count": 1,
          "samples": .array([
            .object([
              "kind": "artcc_boundary", "record_id": "ZOA/missing", "message": "Invalid position"
            ])
          ])
        ])
      ]
      let cifp = Self.version(.cifp)
      var boundary = AviationRecord(
        versionID: nasr.id, kind: "artcc_boundary", id: "ZOA/1", identifier: "ZOA", name: "Oakland")
      boundary.geometry = Normalization.point(latitude: 38, longitude: -123)
      boundary.data["geometry_limitations"] = .array([
        "Boundary points do not define coverage polygons."
      ])
      try await store.publish([nasr, cifp], records: [boundary, .fixture(cifp)])
      let result = try await PeriodicQueries(store: store).search(
        kinds: ["artcc_boundary"], sources: [.nasr],
        arguments: ToolArguments(["latitude": 37, "longitude": -122, "radius_nm": 1]))
      #expect(result.results.isEmpty)
      #expect(result.completeness == "partial")
      #expect(result.warnings.contains { $0.contains("coverage polygons") })
      let unmatched = try await PeriodicQueries(store: store).search(
        kinds: ["artcc_boundary"], sources: [.nasr],
        arguments: ToolArguments(["identifier": "missing"]))
      #expect(unmatched.results.isEmpty)
      #expect(unmatched.completeness == "partial")
      #expect(unmatched.warnings.contains { $0.contains("could not be parsed") })
      let published = try await store.snapshot().versions[.nasr]
      #expect(published?.parseErrorCount == 1)
      #expect(published?.validation?["outcome"] == "partial")
    }
  }

  @Test
  func `preserves independent publications under concurrency`() async throws {
    try await withDatabase { store in
      let dof = Self.version(.dof)
      let aircraft = Self.version(.aircraft)
      async let first: Void = store.publish([dof], records: [.fixture(dof)])
      async let second: Void = store.publish([aircraft], records: [.fixture(aircraft)])
      _ = try await (first, second)
      let snapshot = try await store.snapshot()
      #expect(snapshot.best(.dof)?.version.id == dof.id)
      #expect(snapshot.best(.aircraft)?.version.id == aircraft.id)
    }
  }

  @Test
  func `refuses query cursors a client altered or forged`() throws {
    let genuine = try QueryCursor(versionToken: "v1", query: "q", offset: 50).encode()
    #expect(try QueryCursor.decode(genuine).offset == 50)
    let signature = try #require(genuine.split(separator: ".").last)
    let forged = try JSONEncoder().encode(QueryCursor(versionToken: "v1", query: "q", offset: 60))
      .base64EncodedString()
    #expect(throws: StorageError.self) { try QueryCursor.decode(forged + "." + signature) }
    #expect(throws: StorageError.self) { try QueryCursor.decode(forged) }
  }

  @Test
  func `orders obstacles by MSL and binds pagination to source versions`() async throws {
    try await withDatabase { store in
      try await Self.publishObstacles(store)
      let queries = PeriodicQueries(store: store)
      func obstacles(_ values: [String: Value], sources: [SourceName] = [.dof]) async throws
        -> ToolResult
      {
        try await queries.search(
          kinds: ["obstacle"], sources: sources, arguments: ToolArguments(values))
      }
      func top(_ result: ToolResult) -> Value? { result.results.first?.objectValue?["identifier"] }
      for context: [String: Value] in [
        ["airport": "KOAK", "radius_nm": 5],
        ["airport": "KOAK", "latitude": 37.7, "longitude": -122.2, "radius_nm": 5]
      ] {
        await #expect(throws: MCPError.self) { try await obstacles(context) }
      }
      let search: [String: Value] = [
        "latitude": .double(37.7), "longitude": .double(-122.2),
        "radius_nm": 5, "order": "highest", "limit": 1
      ]
      var args = search
      let first = try await obstacles(args)
      #expect(top(first) == "HIGH")
      args["cursor"] = .string(try #require(first.nextCursor))
      #expect(top(try await obstacles(args)) == "LOW")
      try await Self.publishDepartureAirport(store)
      let runway: [String: Value] = ["airport": "KOAK", "runway": "29", "radius_nm": 5]
      let departure = try await obstacles(runway, sources: [.dof, .nasr])
      #expect(departure.results.compactMap { $0.objectValue?["identifier"] } == ["HIGH", "LOW"])
      let nearest = try #require(departure.results.first?.objectValue)
      #expect(nearest["bearing_true_deg"] == 270)
      #expect((0.46...0.49).contains(try #require(nearest["distance_nm"]?.doubleValue)))
      #expect(Set(departure.sources.map(\.source)) == ["dof", "nasr"])
      let circle = try await obstacles(
        runway.merging(["departure_area": "circle"]) { $1 }, sources: [.dof, .nasr])
      #expect(circle.results.count == 3)
      let replacement = Self.version(.dof)
      try await store.publish([replacement], records: [.fixture(replacement)])
      let resumed = args
      await #expect(throws: StorageError.self) { try await obstacles(resumed) }
      try await Self.publishObstacles(store)
      args["cursor"] = .string(try #require(try await obstacles(search).nextCursor))
      let unrelated = Self.version(.openaip, dataset: "CH")
      try await store.publish([unrelated], records: [Self.airportWithMixedRunways(unrelated)])
      #expect(top(try await obstacles(args)) == "LOW")
      try await Self.expire(.dof, in: store)
      let flipped = args
      await #expect(throws: StorageError.self) { try await obstacles(flipped) }
    }
  }

  @Test
  func `computes the short route across the antimeridian`() async throws {
    try await withDatabase { store in
      let geometry = GeometryTools(database: store.database)
      let result = try await geometry.compute(
        ToolArguments([
          "operation": "route", "coordinates": .array([.array([179, 0]), .array([-179, 0])])
        ]))
      let route = try #require(result.results.first?.objectValue)
      let distance = try #require(route["distance_nm"]?.doubleValue)
      #expect((120...121).contains(distance))
      #expect(route["geometry"]?.objectValue?["type"] == "MultiLineString")
      let swapped: [String: Value] = [
        "operation": "distance", "coordinates": [[37.46, -122.11], [36.58, -121.84]]
      ]
      let error = await #expect(throws: MCPError.self) {
        try await geometry.compute(ToolArguments(swapped))
      }
      #expect("\(try #require(error))".contains("looks like [latitude, longitude]"))
    }
  }

}

extension `Transactional publication` {
  @Test
  func `resolves station coordinates from the active cycle without guessing ambiguous airports`()
    async throws
  {
    try await withDatabase { store in
      let nasr = Self.version(.nasr)
      let cifp = Self.version(.cifp)
      var airport = AviationRecord(
        versionID: nasr.id, kind: "airport", id: "OAK", identifier: "KOAK", name: "Oakland")
      airport.geometry = Normalization.point(latitude: 37.7, longitude: -122.2)
      try await store.publish([nasr, cifp], records: [airport, .fixture(cifp)])
      let query = try WeatherQuery(arguments: ToolArguments(["station": "KOAK"]))
      let resolved = try await WeatherLocation(store: store).resolve(query)
      #expect(resolved.latitude == 37.7)
      #expect(resolved.longitude == -122.2)
      #expect(resolved.locationSource?.cycle == nasr.cycle)
      let sql = try store.database.sqlDatabase()
      try await sql.raw(
        """
        INSERT INTO aviation_records (version_id, kind, id, identifier, name, data, geometry)
        SELECT version_id, kind, 'ambiguous', identifier, name, data,
          ST_SetSRID(ST_MakePoint(-123,38),4326)::geography
        FROM aviation_records WHERE id = 'OAK'
        """
      ).run()
      let ambiguous = try await WeatherLocation(store: store).resolve(query)
      #expect(ambiguous.latitude == nil)
      #expect(ambiguous.locationProblem != nil)
    }
  }
}

extension `Transactional publication` {
  @Test
  func `omits disabled domains and returns structured source availability errors`() async throws {
    try await withDatabase { store in
      let catalog = ToolCatalog(
        store: store, groups: [.airports, .status],
        weather: WeatherService(awc: nil, openMeteo: nil), notams: nil)
      #expect(Set(catalog.tools.map(\.name)) == ["find_airports", "get_airport", "get_data_status"])
      let result = try await catalog.call(
        .init(name: "get_airport", arguments: ["identifier": "KOAK"]))
      #expect(result.isError == true)
      #expect(result.structuredContent?.objectValue?["completeness"] == "unavailable")
      await #expect(throws: MCPError.self) {
        try await catalog.call(.init(name: "get_weather", arguments: ["station": "KOAK"]))
      }
      let versions = [Self.version(.nasr), Self.version(.cifp)]
      let airport = Self.airportWithMixedRunways(versions[0])
      let procedure = AviationRecord(
        versionID: versions[1].id, kind: "procedure", id: "I29",
        identifier: "I29", name: "ILS 29")
      try await store.publish(versions, records: [airport, procedure])
      let runwayFilter: [String: Value] = [
        "public_use": true, "facility_type": "AIRPORT",
        "minimum_runway_length_ft": 5000, "paved": true
      ]
      let filtered = try await catalog.call(.init(name: "find_airports", arguments: runwayFilter))
      #expect(filtered.structuredContent?.objectValue?["results"]?.arrayValue?.isEmpty == true)
      var unpaved = runwayFilter
      unpaved["paved"] = false
      let matching = try await catalog.call(.init(name: "find_airports", arguments: unpaved))
      #expect(matching.structuredContent?.objectValue?["results"]?.arrayValue?.count == 1)
      let spatial = try await catalog.call(
        .init(name: "find_airports", arguments: ["latitude": 37, "longitude": -122]))
      #expect(spatial.isError == true)
      let mixed = try await PeriodicQueries(store: store).search(
        kinds: ["airport", "hold"], sources: [.nasr], arguments: ToolArguments([:]))
      #expect(mixed.results.count == 1)
      #expect(mixed.completeness == "partial")
      #expect(mixed.warnings.contains { $0.contains("hold") })
      await #expect(throws: StorageError.self) {
        try await PeriodicQueries(store: store).search(
          kinds: ["hold"], sources: [.nasr], arguments: ToolArguments([:]))
      }
    }
  }
}

extension `Transactional publication` {
  @Test(arguments: [
    (true, 2, 2, 3), (false, 2, 2, 1), (true, 100, 2, 3), (true, 4, 4, 5), (false, 4, 4, 1)
  ])
  func `retries acquisition within its policy without replaying queries`(
    beforeQuery: Bool, failures: Int, retries: Int, expectedAttempts: Int
  ) async throws {
    let attempts = ConnectionAttempts()
    var value: Int?
    do {
      value = try await SQLConnectionAcquisition.run(
        retryDelays: Array(repeating: .zero, count: retries)
      ) {
        let attempt = await attempts.advance()
        guard attempt <= failures else { return .success(42) }
        if beforeQuery { throw ChannelError.ioOnClosedChannel }
        return .failure(ChannelError.ioOnClosedChannel)
      }
    } catch {
      #expect(error is ChannelError)
    }
    #expect(await attempts.count == expectedAttempts)
    #expect(value == (beforeQuery && failures < expectedAttempts ? 42 : nil))
  }

  @Test
  func `retries a transaction whose idle connection died`() async throws {
    try await withDatabase { store in
      let idle = try await Self.backendID(store.database)
      let resumed = try await Self.resuming(store.database.eventLoop, afterTerminating: idle) {
        try await store.database.withSQLTransaction { try await Self.backendID($0) }
      }
      #expect(resumed != idle)
    }
  }

  @Test(arguments: [(true, 1), (false, 1), (true, 4)])
  func `replays only a read-only transaction that loses its connection midway`(
    readOnly: Bool, terminations: Int
  ) async throws {
    try await withDatabase { store in
      let attempts = ConnectionAttempts()
      let operation = Self.terminatingAttempts(terminations, counting: attempts)
      do {
        _ =
          try await
          (readOnly
          ? store.database.withReadOnlySQLTransaction(operation)
          : store.database.withSQLTransaction(operation))
        #expect(readOnly)
      } catch {
        #expect(!readOnly && SQLConnectionAcquisition.isTransient(error))
      }
      #expect(await attempts.count == (readOnly ? terminations + 1 : 1))
    }
  }

  @Test
  func `returns the original failure when rollback loses its connection`() async throws {
    try await withDatabase { store async throws in
      do {
        try await store.database.withSQLTransaction { database in
          let postgres = try #require(database as? any PostgresDatabase)
          try await postgres.withConnection { $0.close() }.get()
          let sql = try database.sqlDatabase()
          await #expect(throws: ChannelError.self) {
            try await sql.raw("SELECT 1").run()
          }
          throw CancellationError()
        }
        Issue.record("A failed transaction returned successfully")
      } catch {
        #expect(error is CancellationError)
      }
      let snapshot = try await store.snapshot()
      #expect(snapshot.ranked.isEmpty)
    }
  }
}
