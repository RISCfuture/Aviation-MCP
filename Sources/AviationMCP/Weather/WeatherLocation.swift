import Foundation
import SQLKit

/// Looks up a requested station among the published airports, whichever source describes them,
/// and the NASR weather stations for its ICAO identifier and position.
struct WeatherLocation: Sendable {
  let store: AviationStore

  /// Fills in the station's ICAO identifier and, when the query has none, its position; records
  /// why when the station cannot be located.
  func resolve(_ query: WeatherQuery) async throws -> WeatherQuery {
    guard let station = query.station else { return query }
    return try await store.withSnapshot { sql, snapshot in
      let candidates = try await Self.candidates(station, snapshot: snapshot, on: sql)
      guard candidates.count == 1, let position = candidates.first else {
        return query.unlocated(
          candidates.isEmpty
            ? "\(station) has no published position; supply coordinates."
            : "\(station) is ambiguous; supply coordinates.")
      }
      var located = query
      located.reportingStation = position.icao
      located.latitude = query.latitude ?? position.latitude
      located.longitude = query.longitude ?? position.longitude
      located.locationSource = snapshot.stamp(position.version)
      return located
    }
  }

  /// The airports the station names, or else the NASR weather stations it names.
  private static func candidates(
    _ station: String, snapshot: SourceSnapshot, on sql: any SQLDatabase
  ) async throws -> [StationPosition] {
    let airports = try await AirportCodes.records(
      matching: station,
      columns: """
        data->>'icao_identifier' AS icao, ST_Y(geometry::geometry) AS latitude,
        ST_X(geometry::geometry) AS longitude
        """, limit: 3, on: sql, snapshot: snapshot
    ).compactMap { try StationPosition($0, snapshot: snapshot) }
    guard airports.isEmpty, let nasr = snapshot.best(.nasr)?.version else { return airports }
    return try await sql.raw(
      """
      SELECT version_id, data->>'icao_identifier' AS icao, ST_Y(geometry::geometry) AS latitude,
        ST_X(geometry::geometry) AS longitude
      FROM aviation_records WHERE version_id = \(bind: nasr.id) AND kind = 'awos'
        AND geometry IS NOT NULL
        AND (upper(identifier) = \(bind: station) OR upper(data->>'faa_lid') = \(bind: station))
      ORDER BY id LIMIT 3
      """
    ).all().compactMap { try StationPosition($0, snapshot: snapshot) }
  }
}

private struct StationPosition {
  let version: SourceVersion
  let icao: String?
  let latitude: Double
  let longitude: Double

  /// The station a row describes, or nil when the row has no position.
  init?(_ row: any SQLRow, snapshot: SourceSnapshot) throws {
    guard let latitude = try row.decode(column: "latitude", as: Double?.self),
      let longitude = try row.decode(column: "longitude", as: Double?.self),
      let ranked = snapshot.rankedVersion(try row.decode(column: "version_id", as: UUID.self))
    else { return nil }
    version = ranked.version
    icao = try row.decode(column: "icao", as: String?.self)
    self.latitude = latitude
    self.longitude = longitude
  }
}
