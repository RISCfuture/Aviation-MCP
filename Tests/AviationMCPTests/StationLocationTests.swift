import Foundation
import MCP
import SQLKit
import Testing

@testable import AviationMCP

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
      let community = Self.freshVersion(.ourairports)
      var zurich = Self.airport(
        community, icao: "LSZH", lid: "LSZH", name: "Zurich",
        at: GeoPoint(latitude: 47.458, longitude: 8.548))
      zurich.identityKeys = ["icao:LSZH"]
      try await store.publish([community], records: [zurich])
      let foreign = try await WeatherLocation(store: store).resolve(
        try WeatherQuery(arguments: ToolArguments(["station": "LSZH"])))
      #expect(foreign.latitude == 47.458)
      #expect(foreign.reportingStation == "LSZH")
      #expect(foreign.locationSource?.source == "ourairports")
    }
  }
}
