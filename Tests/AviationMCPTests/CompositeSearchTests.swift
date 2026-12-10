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
    _ version: SourceVersion, _ id: String, country: String, data: [String: Value]
  ) -> AviationRecord {
    var record = AviationRecord(
      versionID: version.id, kind: "airspace", id: id, identifier: id, name: id)
    record.geometry = Normalization.point(latitude: 37.62, longitude: -122.38)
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

  private func airspaceIDs(in store: AviationStore) async throws -> Set<String> {
    let result = try await PeriodicQueries(store: store).search(
      kinds: ["airspace"], sources: [.cifp], arguments: ToolArguments([:]))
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
  func `drops expired FAA airspace that current community airspace outranks`() async throws {
    try await withDatabase { store in
      let cifp = Self.version(
        .cifp, from: .now.addingTimeInterval(-172_800), until: .now.addingTimeInterval(-86_400))
      let openAIP = Self.freshVersion(.openaip, dataset: "US")
      try await store.publish(
        [cifp, openAIP], records: Self.faaAirspace(cifp) + Self.communityUSAirspace(openAIP))
      #expect(
        try await airspaceIDs(in: store)
          == ["faa-e", "faa-moa", "oa-b", "oa-restricted", "oa-e"])
    }
  }
}
