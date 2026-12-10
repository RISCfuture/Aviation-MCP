import Foundation
import SQLKit

/// The FAA location identifiers and ICAO codes under which datasets may record one requested
/// airport, resolved through the identity keys that tie the airport's records in every ranked
/// airport source together. An IATA code is accepted as the requested identifier, but is an alias
/// and never one of the codes searched.
struct AirportCodes: Sendable {
  enum Resolution: Sendable {
    case matched, unknown, unverifiable
  }

  /// The identifier as the client supplied it, uppercased.
  let requested: String
  /// Every code to match, beginning with the requested identifier.
  let codes: [String]
  let resolution: Resolution
  /// The countries of the airports the identifier names.
  var countries: Set<String> = []
  /// The identity keys of every ranked record of the airports the identifier names, which tie
  /// the best record of each airport to the identifier even when it carries none of the codes.
  var identityKeys: [String] = []
  /// The reference points of the airports the identifier names, from every ranked source.
  var positions: [GeoPoint] = []

  /// The codes an identifier stands for across the published airport sources; only the requested
  /// identifier when no source publishes airports or none lists a matching airport.
  static func resolve(
    _ identifier: String, on sql: any SQLDatabase, snapshot: SourceSnapshot
  ) async throws -> Self {
    let requested = identifier.uppercased()
    let versions = snapshot.ranking(kinds: ["airport"]).map(\.version.id)
    guard !versions.isEmpty else {
      return Self(requested: requested, codes: [requested], resolution: .unverifiable)
    }
    let radius = EntityMatch.airport.radiusMeters
    let rows = try await sql.raw(
      """
      SELECT DISTINCT p.identifier, p.data->>'faa_lid' AS faa_lid,
        p.data->>'icao_identifier' AS icao, p.country, p.identity_keys,
        ST_Y(ST_Centroid(p.geometry::geometry)) AS latitude,
        ST_X(ST_Centroid(p.geometry::geometry)) AS longitude
      FROM aviation_records s
      JOIN aviation_records p ON p.kind = 'airport' AND p.version_id IN (\(binds: versions))
        AND (p.id = s.id AND p.version_id = s.version_id
          OR (p.identity_keys && s.identity_keys AND ST_DWithin(p.geometry, s.geometry, \(bind: radius))))
      WHERE s.kind = 'airport' AND s.version_id IN (\(binds: versions))
        AND \(Self.matching(requested, in: "s"))
      """
    ).all(decoding: AirportCodeRow.self)
    let aliases = Set(rows.flatMap(\.codes)).subtracting([requested]).sorted()
    return Self(
      requested: requested, codes: [requested] + aliases,
      resolution: rows.isEmpty ? .unknown : .matched,
      countries: Set(rows.compactMap(\.country)),
      identityKeys: Array(Set(rows.flatMap { $0.identityKeys ?? [] })).sorted(),
      positions: rows.compactMap(\.position))
  }

  /// Whether every airport the identifier names lies outside the United States and its
  /// territories, which are the only places the NOTAM feed covers.
  var isOutsideNOTAMCoverage: Bool {
    !countries.isEmpty
      && countries.isDisjoint(with: SourceName.nasr.coverage(kind: "airport").countries ?? [])
  }

  /// A condition that holds for the airport records `code` names under their identifier, FAA
  /// location identifier, ICAO identity key or IATA alias.
  static func matching(_ code: String, in table: String = "aviation_records") -> SQLQueryString {
    let keys = [IdentityKeys.icao(code)].compactMap(\.self)
    return """
      (upper(\(unsafeRaw: table).identifier) = \(bind: code)
        OR upper(\(unsafeRaw: table).data->>'faa_lid') = \(bind: code)
        OR \(unsafeRaw: table).data ? 'iata_code'
          AND upper(\(unsafeRaw: table).data->>'iata_code') = \(bind: code)
        OR \(unsafeRaw: table).identity_keys && \(bind: keys)::text[])
      """
  }

  /// A condition that holds for the best record of each airport the identifier names, whichever
  /// source's record carries the identifier: it matches the requested identifier, the codes
  /// the airport's other records publish, and the airport's identity keys.
  var predicate: SQLQueryString {
    let keys = ([IdentityKeys.icao(requested)].compactMap(\.self) + identityKeys)
    return """
      (upper(aviation_records.identifier) IN (\(binds: codes))
        OR upper(aviation_records.data->>'faa_lid') IN (\(binds: codes))
        OR aviation_records.data ? 'iata_code'
          AND upper(aviation_records.data->>'iata_code') = \(bind: requested)
        OR aviation_records.identity_keys && \(bind: keys)::text[])
      """
  }

  /// The best record of each airport that `code` names, with the columns `columns` and the
  /// airport's `version_id`; empty when no source publishes airports.
  static func records(
    matching code: String, columns: SQLQueryString, limit: Int, on sql: any SQLDatabase,
    snapshot: SourceSnapshot
  ) async throws -> [any SQLRow] {
    let composite = try CompositeQuery(kinds: ["airport"], sources: [], snapshot: snapshot)
    guard !composite.versions.isEmpty else { return [] }
    let airport = try await resolve(code, on: sql, snapshot: snapshot)
    return try await sql.raw(
      """
      \(composite.commonTableExpression) SELECT version_id, \(columns)\(composite.restriction)
        AND \(airport.predicate) ORDER BY id LIMIT \(bind: limit)
      """
    ).all()
  }

  /// Explains an empty result when the identifier could not be cross-referenced.
  func emptyResultWarning(role: String) -> String? {
    switch resolution {
    case .matched: nil
    case .unknown:
      "No airport \(requested) is listed by any published source; check the \(role) identifier."
    case .unverifiable:
      "No airport source is published to cross-reference \(requested) to its other identifiers; "
        + "only \(requested) was searched."
    }
  }
}

/// Airport, origin and destination filters for periodic record searches.
struct AirportReferences: Sendable {
  private static let routeKinds: Set = ["preferred_route", "coded_departure_route"]

  /// The airports an `identifier` argument names, when the search is for airports alone.
  var identified: AirportCodes?
  var airport: AirportCodes?
  var origin: AirportCodes?
  var destination: AirportCodes?
  let routes: Bool
  let airspace: Bool

  /// Resolves the airport-like arguments; obstacle searches use `airport` as a runway context
  /// instead of a filter.
  static func resolve(
    _ arguments: ToolArguments, kinds: [String], on sql: any SQLDatabase, snapshot: SourceSnapshot
  ) async throws -> Self {
    func codes(_ name: String) async throws -> AirportCodes? {
      guard let identifier = try arguments.string(name) else { return nil }
      return try await AirportCodes.resolve(identifier, on: sql, snapshot: snapshot)
    }
    return Self(
      identified: kinds == ["airport"] ? try await codes("identifier") : nil,
      airport: kinds.contains("obstacle") ? nil : try await codes("airport"),
      origin: try await codes("origin"), destination: try await codes("destination"),
      routes: Set(kinds).isSubset(of: routeKinds), airspace: kinds.contains("airspace"))
  }

  /// Every airport reference the arguments carry.
  var all: [AirportCodes] { [identified, airport, origin, destination].compactMap(\.self) }

  /// The countries of every airport the arguments name.
  var countries: Set<String> {
    all.reduce(into: []) { $0.formUnion($1.countries) }
  }

  /// SQL conditions restricting records to the requested airports.
  var predicate: SQLQueryString {
    var query: SQLQueryString = ""
    if let identified { query += " AND \(identified.predicate)" }
    if let airport { query += " AND \(filter(airport))" }
    if let origin { query += " AND \(Self.recorded(origin))" }
    if let destination { query += " AND \(Self.destination(destination))" }
    return query
  }

  /// Warnings for identifiers that could not be cross-referenced, given an empty result.
  var emptyResultWarnings: [String] {
    [
      airport?.emptyResultWarning(role: "airport"), origin?.emptyResultWarning(role: "origin"),
      destination?.emptyResultWarning(role: "destination")
    ].compactMap(\.self)
  }

  /// Routes at either end of the airport, airspace recorded for it or over it (most sources
  /// record no airport for their airspace), and other records recorded for it.
  private func filter(_ airport: AirportCodes) -> SQLQueryString {
    if routes { return "(\(Self.recorded(airport)) OR \(Self.destination(airport)))" }
    if airspace { return "(\(Self.recorded(airport)) OR \(Self.overhead(airport)))" }
    return Self.recorded(airport)
  }

  private static func overhead(_ airport: AirportCodes) -> SQLQueryString {
    guard !airport.positions.isEmpty else { return "FALSE" }
    let points = airport.positions.map { "(\($0.longitude) \($0.latitude))" }
    let multipoint = "SRID=4326;MULTIPOINT(\(points.joined(separator: ",")))"
    return "(kind = 'airspace' AND ST_Intersects(geometry, ST_GeogFromText(\(bind: multipoint))))"
  }

  private static func recorded(_ airport: AirportCodes) -> SQLQueryString {
    "(airport IS NOT NULL AND upper(airport) IN (\(binds: airport.codes)))"
  }

  private static func destination(_ airport: AirportCodes) -> SQLQueryString {
    "upper(data->>'destination') IN (\(binds: airport.codes))"
  }
}

private struct AirportCodeRow: Decodable {
  let identifier: String
  let faaLID: String?
  let icao: String?
  let country: String?
  let identityKeys: [String]?
  let latitude: Double?
  let longitude: Double?

  var codes: [String] { [identifier, faaLID, icao].compactMap { $0?.uppercased() } }

  var position: GeoPoint? {
    guard let latitude, let longitude else { return nil }
    return GeoPoint(latitude: latitude, longitude: longitude)
  }

  enum CodingKeys: String, CodingKey {
    case identifier
    case faaLID = "faa_lid"
    case icao
    case country
    case identityKeys = "identity_keys"
    case latitude, longitude
  }
}
