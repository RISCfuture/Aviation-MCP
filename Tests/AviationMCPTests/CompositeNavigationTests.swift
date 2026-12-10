import Foundation
import MCP
import Testing

@testable import AviationMCP

extension `Transactional publication` {
  private static func pointRecord(
    _ version: SourceVersion, kind: String, _ id: String, identifier: String, keys: [String],
    facilityType: String? = nil, northNM: Double = 0
  ) -> AviationRecord {
    var record = AviationRecord(
      versionID: version.id, kind: kind, id: id, identifier: identifier, name: identifier)
    record.geometry = Normalization.point(latitude: 51 + northNM / 60, longitude: 0)
    record.identityKeys = keys
    record.data = facilityType.map { ["facility_type": .string($0)] } ?? [:]
    return record
  }

  private func ids(of kind: String, in store: AviationStore) async throws -> Set<String> {
    let result = try await PeriodicQueries(store: store).search(
      kinds: [kind], sources: [.ofm], arguments: ToolArguments([:]))
    return Set(result.results.compactMap { $0.objectValue?["id"]?.stringValue })
  }

  @Test
  func `drops a navaid without keys beside a better one of its family and identifier`()
    async throws
  {
    try await withDatabase { store in
      let (openAIP, openFlightmaps) = (
        Self.freshVersion(.openaip, dataset: "GB"), Self.version(.ofm, dataset: "eg")
      )
      func navaid(
        _ version: SourceVersion, _ id: String, type: String, keys: [String] = [],
        northNM: Double = 0
      ) -> AviationRecord {
        Self.pointRecord(
          version, kind: "navaid", id, identifier: "LBL", keys: keys, facilityType: type,
          northNM: northNM)
      }
      try await store.publish(
        [openAIP, openFlightmaps],
        records: [
          navaid(openAIP, "oa-lbl", type: "VOR-DME", keys: ["navaid:VOR:GB:LBL"]),
          navaid(openFlightmaps, "ofm-near", type: "VOR_DME", northNM: 0.5),
          navaid(openFlightmaps, "ofm-far", type: "VOR_DME", northNM: 20),
          navaid(openFlightmaps, "ofm-ndb", type: "NDB", northNM: 0.5)
        ])
      #expect(try await ids(of: "navaid", in: store) == ["oa-lbl", "ofm-far", "ofm-ndb"])
    }
  }

  @Test
  func `matches reporting points sharing a designator widely and a name closely`() async throws {
    try await withDatabase { store in
      let (openAIP, openFlightmaps) = (
        Self.freshVersion(.openaip, dataset: "GB"), Self.version(.ofm, dataset: "eg")
      )
      let designator = "reporting_point_designator:GB:VP1"
      func point(
        _ version: SourceVersion, _ id: String, keys: [String], northNM: Double = 0
      ) -> AviationRecord {
        Self.pointRecord(
          version, kind: "reporting_point", id, identifier: id, keys: keys, northNM: northNM)
      }
      try await store.publish(
        [openAIP, openFlightmaps],
        records: [
          point(openAIP, "oa-alpha", keys: [designator, "reporting_point:GB:ALPHA"]),
          point(openFlightmaps, "ofm-designator", keys: [designator], northNM: 5),
          point(openFlightmaps, "ofm-name-near", keys: ["reporting_point:GB:ALPHA"], northNM: 0.5),
          point(openFlightmaps, "ofm-name-far", keys: ["reporting_point:GB:ALPHA"], northNM: 5)
        ])
      #expect(try await ids(of: "reporting_point", in: store) == ["oa-alpha", "ofm-name-far"])
    }
  }
}
