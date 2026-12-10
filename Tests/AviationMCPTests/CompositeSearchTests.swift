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

  private static func airspace(
    _ version: SourceVersion, _ id: String, country: String, data: [String: Value],
    longitude: Double = -122.38
  ) -> AviationRecord {
    var record = AviationRecord(
      versionID: version.id, kind: "airspace", id: id, identifier: id, name: id)
    record.geometry = Normalization.point(latitude: 37.62, longitude: longitude)
    record.country = country
    record.data = data
    return record
  }

  private static func communityAirspace(
    _ version: SourceVersion, _ id: String, country: String, type: String, icaoClass: String
  ) -> AviationRecord {
    airspace(
      version, id, country: country,
      data: ["airspace_type": .string(type), "icao_class": .string(icaoClass)])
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

  private func airspaceIDs(in store: AviationStore, source: SourceName = .cifp) async throws
    -> Set<String>
  {
    let result = try await PeriodicQueries(store: store).search(
      kinds: ["airspace"], sources: [source], arguments: ToolArguments([:]))
    return Set(result.results.compactMap { $0.objectValue?["id"]?.stringValue })
  }

  @Test
  func `drops community airspace the FAA publishes in full and keeps the rest`() async throws {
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
          == ["faa-b", "faa-e", "faa-restricted", "faa-moa", "oa-e", "oa-ch-b"])
    }
  }

  @Test
  func `warns of parse errors of sources in the result's countries only`() async throws {
    func expectCommunityWarning(
      _ expected: Bool, dataset: String, kept communityID: String, errors: [[String: Value]]
    ) async throws {
      try await withDatabase { store in
        let cifp = Self.version(.cifp)
        var openAIP = Self.freshVersion(.openaip, dataset: dataset)
        openAIP.validation = [
          "parse_errors": ["count": 1, "samples": .array(errors.map(Value.object))]
        ]
        let community = Self.communityUSAirspace(openAIP).filter { $0.id == communityID }
        try await store.publish([cifp, openAIP], records: Self.faaAirspace(cifp) + community)
        let warnings = try await PeriodicQueries(store: store).search(
          kinds: ["airspace"], sources: [.cifp], arguments: ToolArguments([:])
        ).warnings
        #expect(warnings.contains { $0.contains("openaip") } == expected)
      }
    }
    let lost: [[String: Value]] = [["kind": "airspace", "record_id": "lost"]]
    let unattributed: [[String: Value]] = [["record_id": "lost"]]
    try await expectCommunityWarning(true, dataset: "US", kept: "oa-b", errors: lost)
    try await expectCommunityWarning(true, dataset: "US", kept: "oa-e", errors: lost)
    try await expectCommunityWarning(true, dataset: "US", kept: "oa-b", errors: unattributed)
    try await expectCommunityWarning(false, dataset: "AT", kept: "oa-b", errors: lost)
    try await expectCommunityWarning(
      false, dataset: "US", kept: "oa-b", errors: [["kind": "obstacle", "record_id": "lost"]])
  }

  @Test
  func `drops expired FAA airspace that current community airspace covers`() async throws {
    try await withDatabase { store in
      let cifp = Self.version(
        .cifp, from: .now.addingTimeInterval(-172_800), until: .now.addingTimeInterval(-86_400))
      let openAIP = Self.freshVersion(.openaip, dataset: "US")
      let campDavid = Self.airspace(
        cifp, "faa-prohibited", country: "US",
        data: ["airspace_type": "special_use", "restrictive_type": "P"], longitude: -77.46)
      try await store.publish(
        [cifp, openAIP],
        records: Self.faaAirspace(cifp) + [campDavid] + Self.communityUSAirspace(openAIP))
      #expect(
        try await airspaceIDs(in: store)
          == ["faa-e", "faa-moa", "faa-prohibited", "oa-b", "oa-restricted", "oa-e"])
    }
  }

  @Test
  func `drops community airspace that an official copy of the same type covers`() async throws {
    try await withDatabase { store in
      let (official, openAIP) = (Self.version(.ukAIP), Self.freshVersion(.openaip, dataset: "GB"))
      func ctr(_ version: SourceVersion, _ id: String, longitude: Double) -> AviationRecord {
        Self.airspace(
          version, id, country: "GB", data: ["airspace_type": "CTR"], longitude: longitude)
      }
      try await store.publish(
        [official, openAIP],
        records: [
          ctr(official, "aip-heathrow", longitude: -0.45),
          ctr(official, "aip-luton", longitude: -0.37),
          ctr(openAIP, "oa-heathrow", longitude: -0.45),
          ctr(openAIP, "oa-elsewhere", longitude: -1.2)
        ])
      #expect(
        try await airspaceIDs(in: store, source: .ukAIP)
          == ["aip-heathrow", "aip-luton", "oa-elsewhere"])
    }
  }
}
