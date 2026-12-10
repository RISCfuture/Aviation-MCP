import Foundation
import MCP
import Testing

@testable import AviationMCP

extension `Transactional publication` {
  @Test
  func `finds an airport by a displaced record's code and merges keyless duplicates`()
    async throws
  {
    try await withDatabase { store in
      let (official, community) = (Self.version(.ukAIP), Self.freshVersion(.openaip, dataset: "GB"))
      let field = GeoPoint(latitude: 51.47, longitude: -0.4543)
      func airport(
        _ version: SourceVersion, _ id: String, keys: [String], facility: String,
        metersEast: Double, data: [String: Value] = [:]
      ) -> AviationRecord {
        let point = Geodesy.destination(from: field, courseDeg: 90, distanceNM: metersEast / 1852)
        var record = Self.airport(version, icao: id, lid: id, name: id, at: point)
        (record.country, record.identityKeys) = ("GB", keys)
        record.data = ["facility_type": .string(facility)].merging(data) { first, _ in first }
        return record
      }
      try await store.publish(
        [official, community],
        records: [
          airport(official, "EGLL", keys: ["icao:EGLL"], facility: "AD", metersEast: 0),
          airport(official, "FIELD", keys: ["lid:GB:FIELD"], facility: "AD", metersEast: 5000),
          airport(
            community, "COMMUNITY-EGLL", keys: ["icao:EGLL"], facility: "civilAirfield",
            metersEast: 0, data: ["iata_code": "LHR"]),
          airport(
            community, "COMMUNITY-FIELD", keys: [], facility: "civilAirfield", metersEast: 5030),
          airport(
            community, "COMMUNITY-HELIPORT", keys: [], facility: "civilHeliport", metersEast: 5040)
        ])
      let queries = PeriodicQueries(store: store)
      func ids(_ values: [String: Value]) async throws -> [String] {
        try await queries.search(
          kinds: ["airport"], sources: [.ukAIP], arguments: ToolArguments(values)
        ).results.compactMap { $0.objectValue?["id"]?.stringValue }
      }
      #expect(try await ids(["identifier": "LHR"]) == ["EGLL"])
      #expect(try await ids([:]) == ["COMMUNITY-HELIPORT", "EGLL", "FIELD"])
    }
  }

  /// A rectangle of longitudes and latitudes.
  private struct Rectangle {
    static let sanFrancisco = Self(west: -122.6, south: 37.4, east: -122.2, north: 37.8)

    let west: Double, south: Double, east: Double, north: Double

    var ring: Value {
      .array(
        [(west, south), (east, south), (east, north), (west, north), (west, south)].map {
          .array([.double($0.0), .double($0.1)])
        })
    }
  }

  /// A vertical band of an airspace record.
  private struct Band {
    static let low = Self(floor: ground, ceiling: feet(10_000))
    static let ground: Value = .object(["reference": "ground"])

    let floor: Value, ceiling: Value

    static func feet(_ value: Int) -> Value {
      .object(["unit": "ft", "datum": "MSL", "value": .int(value)])
    }

    static func flightLevel(_ value: Int) -> Value {
      .object(["unit": "flight_level", "datum": "standard_pressure", "value": .int(value)])
    }
  }

  /// An airspace record over `area`, less `hole`, in `band`; a nil band publishes no limits.
  private static func airspace(
    _ version: SourceVersion, _ id: String, country: String, data: [String: Value],
    over area: Rectangle = .sanFrancisco, hole: Rectangle? = nil, band: Band? = .low
  ) -> AviationRecord {
    var record = AviationRecord(
      versionID: version.id, kind: "airspace", id: id, identifier: id, name: id)
    record.geometry = .object([
      "type": "Polygon", "coordinates": .array([area.ring] + (hole.map { [$0.ring] } ?? []))
    ])
    record.country = country
    record.data = data
    if let band {
      (record.data["lower_limit"], record.data["upper_limit"]) = (band.floor, band.ceiling)
    }
    return record
  }

  private static func communityAirspace(
    _ version: SourceVersion, _ id: String, country: String, type: String, icaoClass: String,
    over area: Rectangle = .sanFrancisco, hole: Rectangle? = nil, band: Band? = .low
  ) -> AviationRecord {
    airspace(
      version, id, country: country,
      data: ["airspace_type": .string(type), "icao_class": .string(icaoClass)], over: area,
      hole: hole, band: band)
  }

  private static func faaAirspace(_ version: SourceVersion) -> [AviationRecord] {
    [
      airspace(
        version, "faa-b", country: "US", data: ["airspace_type": "controlled", "class": "B"]),
      airspace(
        version, "faa-e", country: "US", data: ["airspace_type": "controlled", "class": "E"]),
      airspace(
        version, "faa-restricted", country: "US",
        data: ["airspace_type": "special_use", "restrictive_type": "R"]),
      airspace(
        version, "faa-moa", country: "US",
        data: ["airspace_type": "special_use", "restrictive_type": "M"])
    ]
  }

  private static func communityUSAirspace(_ version: SourceVersion) -> [AviationRecord] {
    [
      communityAirspace(version, "oa-b", country: "US", type: "CTR", icaoClass: "B"),
      communityAirspace(
        version, "oa-restricted", country: "US", type: "restricted", icaoClass: "none"),
      communityAirspace(version, "oa-e", country: "US", type: "CTA", icaoClass: "E")
    ]
  }

  private func airspaceIDs(
    in store: AviationStore, source: SourceName = .cifp, arguments: [String: Value] = [:]
  ) async throws -> Set<String> {
    let result = try await PeriodicQueries(store: store).search(
      kinds: ["airspace"], sources: [source], arguments: ToolArguments(arguments))
    return Set(result.results.compactMap { $0.objectValue?["id"]?.stringValue })
  }

  @Test
  func `finds airspace over an airport that records no airport`() async throws {
    try await withDatabase { store in
      let swiss = Self.freshVersion(.openaip, dataset: "CH")
      var zurich = Self.airport(
        swiss, icao: "LSZH", lid: "LSZH", name: "ZURICH",
        at: GeoPoint(latitude: 47.4581, longitude: 8.5481))
      zurich.country = "CH"
      try await store.publish(
        [swiss],
        records: [
          zurich,
          Self.communityAirspace(
            swiss, "CTR ZUERICH", country: "CH", type: "CTR", icaoClass: "D",
            over: Rectangle(west: 8.45, south: 47.38, east: 8.65, north: 47.53)),
          Self.communityAirspace(
            swiss, "CTR BERN", country: "CH", type: "CTR", icaoClass: "D",
            over: Rectangle(west: 7.42, south: 46.88, east: 7.56, north: 46.95))
        ])
      #expect(
        try await airspaceIDs(in: store, source: .openaip, arguments: ["airport": "LSZH"])
          == ["CTR ZUERICH"])
    }
  }

  @Test
  func `drops community copies of FAA airspace and keeps another country's`() async throws {
    try await withDatabase { store in
      let (cifp, openAIP) = (Self.version(.cifp), Self.freshVersion(.openaip, dataset: "US"))
      let swiss = Self.freshVersion(.openaip, dataset: "CH")
      try await store.publish(
        [cifp, openAIP, swiss],
        records: Self.faaAirspace(cifp) + Self.communityUSAirspace(openAIP) + [
          Self.communityAirspace(swiss, "oa-ch-b", country: "CH", type: "CTR", icaoClass: "B")
        ])
      #expect(
        try await airspaceIDs(in: store)
          == ["faa-b", "faa-e", "faa-restricted", "faa-moa", "oa-ch-b"])
    }
  }

  private func expectCommunityWarning(
    _ expected: Bool, dataset: String, kept communityID: String = "oa-b",
    errors: [[String: Value]], resultCountry: String = "US",
    community: (@Sendable (SourceVersion) -> AviationRecord)? = nil,
    arguments: [String: Value] = [:]
  ) async throws {
    try await withDatabase { store in
      let cifp = Self.version(.cifp)
      var openAIP = Self.freshVersion(.openaip, dataset: dataset)
      openAIP.validation = [
        "parse_errors": ["count": 1, "samples": .array(errors.map(Value.object))]
      ]
      let communityRecords =
        community.map { [$0(openAIP)] }
        ?? Self.communityUSAirspace(openAIP).filter { $0.id == communityID }
      let official = Self.faaAirspace(cifp).map { record in
        var record = record
        record.country = resultCountry
        return record
      }
      try await store.publish([cifp, openAIP], records: official + communityRecords)
      let warnings = try await PeriodicQueries(store: store).search(
        kinds: ["airspace"], sources: [.cifp], arguments: ToolArguments(arguments)
      ).warnings
      #expect(warnings.contains { $0.contains("openaip") } == expected)
    }
  }

  private static let lostAirspace: [[String: Value]] = [
    ["kind": "airspace", "record_id": "lost"]
  ]

  @Test
  func `warns of parse errors of sources in the result's countries only`() async throws {
    let unattributed: [[String: Value]] = [["record_id": "lost"]]
    let lost = Self.lostAirspace
    try await expectCommunityWarning(true, dataset: "US", kept: "oa-b", errors: lost)
    try await expectCommunityWarning(true, dataset: "US", kept: "oa-e", errors: lost)
    try await expectCommunityWarning(true, dataset: "US", kept: "oa-b", errors: unattributed)
    try await expectCommunityWarning(false, dataset: "AT", kept: "oa-b", errors: lost)
    try await expectCommunityWarning(
      false, dataset: "US", kept: "oa-b", errors: [["kind": "obstacle", "record_id": "lost"]])
    try await expectCommunityWarning(true, dataset: "US", errors: lost, resultCountry: "PR")
  }

  @Test
  func `warns of parse errors of a border source only when it holds records in the query area`()
    async throws
  {
    let nearSanFrancisco: [String: Value] = [
      "latitude": 37.6, "longitude": -122.4, "radius_nm": 5
    ]
    func canadianRecord(over area: Rectangle) -> @Sendable (SourceVersion) -> AviationRecord {
      {
        Self.communityAirspace($0, "oa-ca", country: "CA", type: "CTR", icaoClass: "B", over: area)
      }
    }
    let farAway = Rectangle(west: -80, south: 44, east: -79.8, north: 44.2)
    try await expectCommunityWarning(
      true, dataset: "CA", errors: Self.lostAirspace,
      community: canadianRecord(over: .sanFrancisco), arguments: nearSanFrancisco)
    try await expectCommunityWarning(
      false, dataset: "CA", errors: Self.lostAirspace, community: canadianRecord(over: farAway),
      arguments: nearSanFrancisco)
  }

  @Test
  func `drops expired FAA airspace that current community airspace duplicates`() async throws {
    try await withDatabase { store in
      let cifp = Self.version(
        .cifp, from: .now.addingTimeInterval(-172_800), until: .now.addingTimeInterval(-86_400))
      let openAIP = Self.freshVersion(.openaip, dataset: "US")
      let campDavid = Self.airspace(
        cifp, "faa-prohibited", country: "US",
        data: ["airspace_type": "special_use", "restrictive_type": "P"],
        over: Rectangle(west: -77.5, south: 39.6, east: -77.4, north: 39.7))
      let surrounding = Self.airspace(
        cifp, "faa-e-surrounding", country: "US",
        data: ["airspace_type": "controlled", "class": "E"],
        over: Rectangle(west: -123, south: 37, east: -121.8, north: 38.2))
      try await store.publish(
        [cifp, openAIP],
        records: Self.faaAirspace(cifp) + [campDavid, surrounding]
          + Self.communityUSAirspace(openAIP))
      #expect(
        try await airspaceIDs(in: store)
          == ["faa-moa", "faa-prohibited", "faa-e-surrounding", "oa-b", "oa-restricted", "oa-e"])
    }
  }

  private static let aerodromeZone = Rectangle(west: -0.5, south: 51.4, east: -0.4, north: 51.5)

  @Test
  func `drops community copies of official restricted and danger areas and keeps neighbors`()
    async throws
  {
    try await withDatabase { store in
      let (official, openAIP) = (Self.version(.ukAIP), Self.freshVersion(.openaip, dataset: "GB"))
      let hydePark = Rectangle(west: -0.19, south: 51.5, east: -0.15, north: 51.515)
      let corridor = Rectangle(west: -1, south: 51.2, east: -0.6, north: 51.3)
      let parkBand = Band(floor: Band.ground, ceiling: Band.feet(2500))
      func officialArea(_ id: String, type: String, over area: Rectangle, band: Band)
        -> AviationRecord
      {
        Self.airspace(
          official, id, country: "GB", data: ["airspace_type": .string(type)], over: area,
          band: band)
      }
      func communityArea(_ id: String, type: String, over area: Rectangle, band: Band)
        -> AviationRecord
      {
        Self.communityAirspace(
          openAIP, id, country: "GB", type: type, icaoClass: "unclassified", over: area,
          band: band)
      }
      try await store.publish(
        [official, openAIP],
        records: [
          officialArea("EGR157", type: "R", over: hydePark, band: parkBand),
          officialArea("EGRAS", type: "RAS", over: Self.aerodromeZone, band: .low),
          communityArea("oa-atz", type: "ATZ", over: Self.aerodromeZone, band: .low),
          communityArea(
            "oa-restricted-over-zone", type: "restricted", over: Self.aerodromeZone, band: .low),
          officialArea(
            "EGD219", type: "D", over: corridor,
            band: Band(floor: Band.ground, ceiling: Band.flightLevel(100))),
          communityArea("oa-egr157", type: "restricted", over: hydePark, band: parkBand),
          communityArea(
            "oa-egd219", type: "danger",
            over: Rectangle(west: -0.98, south: 51.2, east: -0.58, north: 51.3), band: .low),
          communityArea(
            "oa-above-hyde-park", type: "restricted", over: hydePark,
            band: Band(floor: Band.feet(2500), ceiling: Band.feet(5000))),
          communityArea("oa-prohibited", type: "prohibited", over: hydePark, band: parkBand),
          communityArea(
            "oa-within-hyde-park", type: "restricted",
            over: Rectangle(west: -0.175, south: 51.505, east: -0.165, north: 51.51),
            band: parkBand)
        ])
      #expect(
        try await airspaceIDs(in: store, source: .ukAIP)
          == [
            "EGR157", "EGD219", "oa-above-hyde-park", "oa-prohibited", "oa-within-hyde-park",
            "EGRAS", "oa-restricted-over-zone"
          ])
    }
  }

  @Test
  func `keeps airspace of an unmapped type and of heights above ground beside a better copy`()
    async throws
  {
    try await withDatabase { store in
      let (cifp, openAIP) = (Self.version(.cifp), Self.freshVersion(.openaip, dataset: "US"))
      let aboveGround: Value = .object(["unit": "ft", "datum": "AGL", "value": .int(10_000)])
      var heights = Self.communityAirspace(
        openAIP, "oa-agl", country: "US", type: "CTA", icaoClass: "E", band: nil)
      (heights.data["lower_limit"], heights.data["upper_limit"]) = (Band.ground, aboveGround)
      try await store.publish(
        [cifp, openAIP],
        records: Self.faaAirspace(cifp) + [
          Self.communityAirspace(
            openAIP, "oa-unmapped", country: "US", type: "mystery", icaoClass: "B"),
          heights
        ])
      #expect(
        try await airspaceIDs(in: store)
          == ["faa-b", "faa-e", "faa-restricted", "faa-moa", "oa-unmapped", "oa-agl"])
    }
  }

  @Test
  func `drops open flightmaps copies that differ by a cut-out or omitted limits`() async throws {
    try await withDatabase { store in
      let (openFlightmaps, openAIP) = (
        Self.version(.ofm, dataset: "ed"), Self.freshVersion(.openaip, dataset: "DE")
      )
      let terminalArea = Rectangle(west: 8.3, south: 49.8, east: 8.9, north: 50.2)
      let controlZone = Rectangle(west: 8.45, south: 49.95, east: 8.7, north: 50.1)
      let country = Rectangle(west: 6, south: 48, east: 12, north: 54)
      let terminalBand = Band(floor: Band.feet(1500), ceiling: Band.feet(2500))
      func openFlightmapsArea(
        _ id: String, type: String, icaoClass: String? = nil, over area: Rectangle,
        band: Band?
      ) -> AviationRecord {
        Self.airspace(
          openFlightmaps, id, country: "DE",
          data: ["airspace_type": .string(type)].merging(
            icaoClass.map { ["icao_class": .string($0)] } ?? [:]
          ) { first, _ in first }, over: area, band: band)
      }
      try await store.publish(
        [openFlightmaps, openAIP],
        records: [
          Self.communityAirspace(
            openAIP, "oa-tma", country: "DE", type: "TMA", icaoClass: "D", over: terminalArea,
            hole: controlZone, band: terminalBand),
          Self.communityAirspace(
            openAIP, "oa-area", country: "DE", type: "CTA", icaoClass: "E", over: country),
          openFlightmapsArea(
            "ofm-tma", type: "TMA", icaoClass: "D", over: terminalArea, band: terminalBand),
          openFlightmapsArea("ofm-container", type: "TMA", over: country, band: nil),
          openFlightmapsArea(
            "ofm-ctr", type: "CTR", icaoClass: "D", over: controlZone,
            band: Band(floor: Band.ground, ceiling: Band.feet(1500))),
          openFlightmapsArea(
            "ofm-class-e", type: "CLASS", icaoClass: "E", over: terminalArea, band: terminalBand)
        ])
      #expect(
        try await airspaceIDs(in: store, source: .ofm)
          == ["oa-tma", "oa-area", "ofm-ctr", "ofm-class-e"])
    }
  }
}
