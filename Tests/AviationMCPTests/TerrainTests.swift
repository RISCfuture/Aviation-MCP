import Foundation
import MCP
import SQLKit
import Testing

@testable import AviationMCP

@Suite
struct `Bounded terrain requests` {
  @Test
  func `requires complete climb assumptions in the terrain vertical datum`() throws {
    let route: Value = .array([.array([-122.4, 37.6]), .array([-122.15, 37.15])])
    let base: [String: Value] = ["route": route, "half_width_nm": 1]
    #expect(try TerrainQuery(ToolArguments(base)).climb == nil)
    var narrow = base
    narrow["half_width_nm"] = 0.01
    #expect(throws: MCPError.invalidParams("half_width_nm must be between 0.05 and 2; got 0.01")) {
      try TerrainQuery(ToolArguments(narrow))
    }
    var values = base
    values["starting_altitude_ft"] = 1000
    #expect(throws: MCPError.self) { try TerrainQuery(ToolArguments(values)) }
    values["gradient_ft_per_nm"] = 200
    values["clearance_ft"] = 100
    values["vertical_datum"] = "NAVD88"
    #expect(throws: MCPError.self) { try TerrainQuery(ToolArguments(values)) }
    values["vertical_datum"] = "EGM2008"
    #expect(
      try TerrainQuery(ToolArguments(values)).climb?["gradient_ft_per_nm"]?.doubleValue == 200)
  }

  @Test
  func `gives the worker only the time its call has left`() {
    let now = ContinuousClock.now
    func seconds(_ left: Int) -> Int? {
      TerrainWorker.readingSeconds(before: now + .seconds(left), now: now)
    }
    #expect(TerrainWorker.readingSeconds(before: nil) == 25)
    #expect(seconds(60) == 25)
    #expect(seconds(28) == 25)
    #expect(seconds(18) == 15)
    #expect(seconds(3) == nil)
    #expect(seconds(-1) == nil)
  }

  @Test
  func `limits each client to its share of terrain worker time`() throws {
    var allowance = WorkerTimeAllowance()
    let start = ContinuousClock.now
    let client = try #require(IPNetwork(cidr: "192.0.2.1/32"))
    let neighbor = try #require(IPNetwork(cidr: "192.0.2.2/32"))
    #expect(allowance.wait(for: client, at: start) == nil)
    allowance.charge(client, for: .seconds(70), at: start)
    #expect(allowance.wait(for: client, at: start) == .seconds(40))
    #expect(allowance.wait(for: neighbor, at: start) == nil)
    #expect(allowance.wait(for: client, at: start + .seconds(41)) == nil)
  }

  @Test
  func `forwards only worker messages marked for clients`() {
    let worker = TerrainWorker(python: "", script: "", cacheDirectory: "", cacheBytes: 0)
    let marked =
      "RuntimeWarning: overflow\n\(TerrainWorker.clientMessagePrefix)Terrain tile limit reached\n"
    #expect(worker.failure(stderr: marked, status: 1).reason == "Terrain tile limit reached")
    let traceback = """
      Traceback (most recent call last):
        File "/app/terrain/worker.py", line 359, in <module>
      KeyError: 'tiles'
      """
    #expect(
      worker.failure(stderr: traceback, status: 1).reason == "Terrain worker failed unexpectedly.")
  }

  @Test
  func `parses catalog coordinates strictly and rejects duplicate or invalid cells`() throws {
    let name = "Copernicus_DSM_COG_10_S01_00_W123_00_DEM"
    let cells = try TerrainCatalog.parse(name + "\n", product: "glo30")
    #expect(cells.first?.latitude == -1)
    #expect(cells.first?.longitude == -123)
    #expect(throws: StorageError.self) {
      try TerrainCatalog.parse(name + "\n" + name, product: "glo30")
    }
    #expect(throws: StorageError.self) {
      try TerrainCatalog.parse("Copernicus_DSM_COG_10_N90_00_W123_00_DEM", product: "glo30")
    }
    #expect(throws: StorageError.self) {
      try TerrainCatalog.parse(name + "\nmalformed", product: "glo30")
    }
  }
}

extension `Transactional publication` {
  @Test
  func `publishes terrain catalogs atomically and splits antimeridian corridors`() async throws {
    try await withDatabase { store in
      let fixture = try await Self.terrainFixture(store)
      let catalog = fixture.catalog
      let fine = fixture.fine
      let coarse = fixture.coarse
      let names = fine.split(whereSeparator: \.isNewline).map(String.init)
      let status = try await catalog.status()
      #expect(status.objectValue?["counts"]?.objectValue?["glo90"] == 1)
      await #expect(throws: StorageError.self) {
        try await catalog.publish(glo30: "incomplete", glo90: coarse)
      }
      let missingName = try #require(names.last)
      let truncatedFine = names.dropLast().joined(separator: "\n")
      let truncatedCoarse = coarse.split(whereSeparator: \.isNewline)
        .filter { $0 != missingName.replacingOccurrences(of: "COG_10_", with: "COG_30_") }
        .joined(separator: "\n")
      await #expect(throws: StorageError.self) {
        try await catalog.publish(glo30: truncatedFine, glo90: truncatedCoarse)
      }
      #expect(try await catalog.status() == status)

      let query = try TerrainQuery(
        ToolArguments([
          "route": .array([.array([179.98, 0.5]), .array([-179.98, 0.5])]), "half_width_nm": 1
        ]))
      let request = try await catalog.request(query)
      let tiles = try #require(request["tiles"]?.arrayValue)
      #expect(tiles.contains { $0.objectValue?["product"] == "glo90" })
      #expect(tiles.contains { $0.objectValue?["product"] == "ocean" })
      let geometry = try #require(tiles.first?.objectValue?["geometry"])
      let json = String(data: try JSONEncoder().encode(geometry), encoding: .utf8)
      let sql = try store.database.sqlDatabase()
      let crossesGreenwich = try await sql.raw(
        """
        SELECT ST_Intersects(ST_SetSRID(ST_GeomFromGeoJSON(\(bind: json)),4326),
          ST_SetSRID(ST_MakePoint(0,0.5),4326)) AS crosses
        """
      ).first(decodingColumn: "crosses", as: Bool.self)
      #expect(crossesGreenwich == false)
      let polar = try TerrainQuery(
        ToolArguments([
          "route": .array([.array([30, 85]), .array([30.1, 85.01])]), "half_width_nm": 0.05
        ]))
      let polarRequest = try await catalog.request(polar)
      #expect(!(polarRequest["tiles"]?.arrayValue?.isEmpty ?? true))
      let tooLong = try TerrainQuery(
        ToolArguments([
          "route": .array([.array([0, 0]), .array([80, 0])]), "half_width_nm": 1
        ]))
      await #expect(throws: MCPError.self) { try await catalog.request(tooLong) }
    }
  }

  @Test
  func `runs different simultaneous terrain queries one after another`() async throws {
    try await withDatabase { store in
      let catalog = try await Self.terrainFixture(store).catalog
      let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        "terrain-queue-\(UUID())")
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: directory) }
      let script = directory.appendingPathComponent("worker.sh")
      // The worker's arguments are its request, response and cache paths; a second worker running
      // at the same time cannot create the directory, and fails.
      try """
      mkdir "$3/running" || exit 1
      sleep 0.5
      echo '{"maximum":{"elevation_m":1},"coverage":{"complete":true}}' > "$2"
      rmdir "$3/running"
      """.write(to: script, atomically: true, encoding: .utf8)
      let service = TerrainService(
        catalog: catalog,
        worker: TerrainWorker(
          python: "/bin/sh", script: script.path, cacheDirectory: directory.path, cacheBytes: 0))
      let results = try await withThrowingTaskGroup(of: String.self) { group in
        for width in [0.5, 1, 1.5] {
          group.addTask {
            try await service.query(
              ToolArguments([
                "route": .array([.array([-122.4, 37.6]), .array([-122.15, 37.15])]),
                "half_width_nm": .double(width)
              ])
            ).completeness
          }
        }
        return try await group.reduce(into: []) { $0.append($1) }
      }
      #expect(results == ["complete", "complete", "complete"])
    }
  }

  @Test
  func `refuses a client without worker time before it waits`() async throws {
    try await withDatabase { store in
      let client = try #require(IPNetwork(cidr: "192.0.2.1/32"))
      var allowance = WorkerTimeAllowance()
      allowance.charge(client, for: .seconds(600), at: .now)
      let service = TerrainService(
        catalog: try await Self.terrainFixture(store).catalog,
        worker: TerrainWorker(
          python: "/bin/sleep", script: "20", cacheDirectory: "", cacheBytes: 0),
        allowance: allowance)
      @Sendable func query(_ width: Double) async throws -> ToolResult {
        try await service.query(
          ToolArguments([
            "route": .array([.array([-122.4, 37.6]), .array([-122.15, 37.15])]),
            "half_width_nm": .double(width)
          ]))
      }
      let running = Task { try await query(1) }
      defer { running.cancel() }
      try await Task.sleep(for: .milliseconds(500))
      let start = ContinuousClock.now
      let failure = await RequestClient.$key.withValue(client) {
        await #expect(throws: TerrainFailure.self) { try await query(0.5) }
      }
      #expect(failure?.reason.contains("used its share") == true)
      #expect(start.duration(to: .now) < .seconds(5))
    }
  }

  private static func terrainFixture(_ store: AviationStore) async throws
    -> TerrainFixture
  {
    try await TerrainSchema().prepare(on: store.database)
    let names = [
      "Copernicus_DSM_COG_10_N37_00_W123_00_DEM",
      "Copernicus_DSM_COG_10_S01_00_W123_00_DEM"
    ]
    let fine = names.joined(separator: "\n")
    let coarse =
      fine.replacingOccurrences(of: "COG_10_", with: "COG_30_")
      + "\nCopernicus_DSM_COG_30_N00_00_E179_00_DEM"
    let release = TerrainRelease(
      name: "fixture",
      glo30Checksum: Normalization.checksum(Data(fine.utf8)),
      glo90Checksum: Normalization.checksum(Data(coarse.utf8)))
    let catalog = TerrainCatalog(database: store.database, release: release)
    try await catalog.publish(glo30: fine, glo90: coarse)
    return TerrainFixture(catalog: catalog, fine: fine, coarse: coarse)
  }

  private struct TerrainFixture {
    let catalog: TerrainCatalog
    let fine: String
    let coarse: String
  }

}

extension `Bounded terrain requests` {
  @Test(.enabled(if: ProcessInfo.processInfo.environment["TEST_TERRAIN_PYTHON"] != nil))
  func `cancels a running raster worker and cleans up its request files`() async throws {
    let python = try #require(ProcessInfo.processInfo.environment["TEST_TERRAIN_PYTHON"])
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "terrain-test-\(UUID())")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let script = directory.appendingPathComponent("wait.py")
    let started = directory.appendingPathComponent("started")
    let program =
      "import pathlib, sys, time\n"
      + "pathlib.Path(\(String(reflecting: started.path))).write_text(sys.argv[1])\ntime.sleep(60)\n"
    try program.write(to: script, atomically: true, encoding: .utf8)
    let worker = TerrainWorker(
      python: python, script: script.path, cacheDirectory: directory.path, cacheBytes: 1_048_576)
    let task = Task { try await worker.run(Data("{}".utf8)) }
    defer { task.cancel() }
    for _ in 0..<100 where !FileManager.default.fileExists(atPath: started.path) {
      try await Task.sleep(for: .milliseconds(20))
    }
    let requestPath = try String(contentsOf: started, encoding: .utf8)
    let start = ContinuousClock.now
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(start.duration(to: .now) < .seconds(2))
    #expect(!FileManager.default.fileExists(atPath: requestPath))
  }
}
