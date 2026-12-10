import Crypto
import Fluent
import Foundation
import MCP
import SQLKit

struct PeriodicQueries: Sendable {
  static let obstacleRadiusLimitNM = 50.0
  private static let radiusLimitNM = 500.0
  private static let defaultRadiusNM = 5.0

  let store: AviationStore

  /// Searches the best data of every source holding `kinds`, one record per entity. `sources`
  /// names the sources the search depends on, each of which must have been published; the result
  /// lists them even when they hold none of the kinds.
  ///
  /// - Parameter only: Restricts the search to the data of these sources, for a caller that
  ///   depends on fields only they publish.
  func search(
    kinds: [String], sources: [SourceName], only: Set<SourceName>? = nil,
    arguments: ToolArguments
  ) async throws -> ToolResult {
    let limit = try arguments.limit()
    let includeGeometry = try arguments.boolean("include_geometry") ?? false
    let cursor = try arguments.string("cursor").map(QueryCursor.decode)
    let signature = try QueryCursor.signature(arguments.values)
    return try await store.withSnapshot { sql, published in
      let snapshot = only.map(published.limited(to:)) ?? published
      let composite = try CompositeQuery(kinds: kinds, sources: sources, snapshot: snapshot)
      if let cursor, cursor.versionToken != composite.versionToken || cursor.query != signature {
        throw StorageError.expiredCursor
      }
      guard !composite.versions.isEmpty else { throw StorageError.noRecords(kinds) }
      let context = try await SpatialContext.resolve(
        Self.spatialArguments(arguments, kinds: kinds), on: sql, snapshot: snapshot)
      if !context.candidates.isEmpty {
        return ToolResult(
          results: context.candidates, sources: composite.sources(for: []).stamps,
          completeness: "partial", warnings: context.warnings)
      }
      let airports = try await AirportReferences.resolve(
        arguments, kinds: kinds, on: sql, snapshot: snapshot)
      let warnings = try Self.coverage(
        versions: composite.versions.map(\.version), kinds: kinds,
        spatial: context.geometry != nil)
      var query = try Self.query(
        composite, arguments: arguments, context: context, airports: airports)
      query += " LIMIT \(bind: limit + 1) OFFSET \(bind: cursor?.offset ?? 0)"
      let rows = try await sql.raw(query).all()
      let entities = try await composite.merge(
        try rows.prefix(limit).map { try Self.entity($0, includeGeometry: includeGeometry) },
        on: sql)
      var sources = composite.sources(for: entities)
      for version in context.versions { sources.include(version) }
      var result = ToolResult(
        results: entities.map { ResultPresenter.present($0, sources: sources) },
        sources: sources.stamps)
      result.warnings =
        Self.omissions(composite, kinds, entities, airports) + warnings + context.warnings
      if rows.isEmpty { result.warnings += airports.emptyResultWarnings }
      if arguments.values["altitude_ft"] != nil {
        result.warnings.append(AirspaceAltitude.limitation)
      }
      Self.annotate(&result)
      if rows.count > limit {
        try result.offerPage(
          at: QueryCursor(
            versionToken: composite.versionToken, query: signature,
            offset: (cursor?.offset ?? 0) + limit))
      }
      return result
    }
  }

  /// Obstacle searches take every spatial context; other records take only coordinates or a
  /// route, since their `airport` argument filters instead of locating.
  private static func spatialArguments(_ arguments: ToolArguments, kinds: [String])
    -> ToolArguments
  {
    guard !kinds.contains("obstacle") else { return arguments }
    return ToolArguments(
      arguments.values.filter { ["latitude", "longitude", "route"].contains($0.key) })
  }

  private static func annotate(_ result: inout ToolResult) {
    if result.results.contains(where: { $0.objectValue?["source_warnings"] != nil }) {
      result.warnings.append(
        "Some records contain unrepresentable source fields; consult their source_warnings.")
    }
    if result.results.contains(where: { $0.objectValue?["geometry_omitted"] == true }) {
      result.warnings.append(
        "Some geometry exceeds the per-record payload limit and was omitted.")
    }
    if result.results.contains(where: { value in
      ["geometry_gaps", "geometry_gap_sequences", "missed_approach_geometry_gaps"].contains {
        !(value.objectValue?[$0]?.arrayValue ?? []).isEmpty
      }
    }) {
      result.warnings.append(
        "Some records have unresolved geometry; consult their geometry gap fields.")
    }
    let limitations = result.results.flatMap {
      $0.objectValue?["geometry_limitations"]?.arrayValue?.compactMap(\.stringValue) ?? []
    }
    result.warnings += Set(limitations).sorted()
    if !result.warnings.isEmpty { result.completeness = "partial" }
  }

  /// Parse-error warnings of the queried versions that lie in the result's countries.
  private static func omissions(
    _ composite: CompositeQuery, _ kinds: [String], _ entities: [CompositeEntity],
    _ airports: AirportReferences
  ) -> [String] {
    let countries = resultCountries(entities, airports)
    return composite.versions.map(\.version).flatMap {
      $0.omissionWarnings(for: kinds, countries: countries)
    }
  }

  /// The countries of the returned records, or of the requested airports when none are returned;
  /// nil when either is unknown.
  private static func resultCountries(
    _ entities: [CompositeEntity], _ airports: AirportReferences
  ) -> Set<String>? {
    guard !entities.isEmpty else {
      let countries = airports.countries
      return countries.isEmpty ? nil : countries
    }
    let countries = entities.map { $0.record[SafeFields.country]?.stringValue }
    return countries.contains(nil) ? nil : Set(countries.compactMap(\.self))
  }

  private static func coverage(
    versions: [SourceVersion], kinds: [String], spatial: Bool
  ) throws -> [String] {
    var warnings: [String] = []
    var covered = 0
    for kind in kinds {
      let total = versions.reduce(0) {
        $0 + ($1.validation?["record_counts"]?.objectValue?[kind]?.intValue ?? 0)
      }
      guard total > 0 else {
        warnings.append("The published source does not cover \(kind).")
        continue
      }
      guard spatial else {
        covered += 1
        continue
      }
      warnings += versions.flatMap {
        $0.validation?["spatial_limitations"]?.objectValue?[kind]?.arrayValue?
          .compactMap(\.stringValue) ?? []
      }
      let count = versions.reduce(0) {
        $0 + ($1.validation?["spatial_counts"]?.objectValue?[kind]?.intValue ?? 0)
      }
      guard count > 0 else {
        warnings.append("Spatial coverage is unavailable for \(kind).")
        continue
      }
      covered += 1
      if count < total {
        warnings.append(
          "Some \(kind) records have unresolved geometry and cannot be spatially matched.")
      }
    }
    guard covered > 0 else {
      throw StorageError.invalidImport(warnings.joined(separator: " "))
    }
    return warnings
  }

  private static func query(
    _ composite: CompositeQuery, arguments: ToolArguments, context: SpatialContext,
    airports: AirportReferences
  ) throws -> SQLQueryString {
    let kinds = composite.kinds
    let altitude = try arguments.number("altitude_ft", range: -2_000...100_000).map(
      AirspaceAltitude.match)
    var query = composite.commonTableExpression
    query += """
      SELECT version_id, id, kind, identifier, name, airport, sequence, country,
        elevation_msl_ft, height_agl_ft, data::text AS payload,
        ST_AsGeoJSON(geometry)::text AS geometry
      """
    query += try context.measurementColumns()
    if let altitude { query += ", \(altitude) AS altitude_match" }
    query += composite.restriction
    query += try filters(arguments, kinds: kinds)
    query += airports.predicate
    query += try context.filter(radiusNM: radius(arguments, kinds: kinds))
    if let altitude { query += " AND \(altitude) <> 'outside'" }
    query += try ordering(
      order(arguments, kinds: kinds, context: context), context: context,
      searchText: arguments.string("query"))
    return query
  }

  /// Obstacle searches stop at 50 NM so a single search stays within the statement timeout.
  private static func radius(_ arguments: ToolArguments, kinds: [String]) throws -> Double {
    let limit = kinds.contains("obstacle") ? obstacleRadiusLimitNM : radiusLimitNM
    return try arguments.number("radius_nm", default: defaultRadiusNM, range: 0.01...limit)
      ?? defaultRadiusNM
  }

  private static func filters(_ arguments: ToolArguments, kinds: [String])
    throws -> SQLQueryString
  {
    var query: SQLQueryString = ""
    if kinds != ["airport"], let identifier = try arguments.string("identifier")?.uppercased() {
      query +=
        " AND (upper(identifier) = \(bind: identifier) OR upper(data->>'faa_lid') = \(bind: identifier))"
    }
    if let id = try arguments.string("record_id") { query += " AND id = \(bind: id)" }
    if let text = try arguments.string("query") {
      query += try SearchIndexes.predicate(matching: text)
    }
    if kinds.contains("airport") { query += try AirportFilters.predicate(arguments) }
    if kinds.contains("procedure") { query += try ProcedureFilters.predicate(arguments) }
    return query
  }

  /// The requested ordering; by default the highest obstacles, otherwise the nearest records to
  /// a spatial context, otherwise the best text matches, otherwise identifiers.
  private static func order(_ arguments: ToolArguments, kinds: [String], context: SpatialContext)
    throws -> String
  {
    let requested = try arguments.string("order")
    let order = try requested ?? defaultOrder(arguments, kinds: kinds, context: context)
    guard ["identifier", "highest", "nearest"].contains(requested ?? "identifier") else {
      throw MCPError.invalidParams("Unsupported ordering")
    }
    guard order != "nearest" || context.geometry != nil else {
      throw MCPError.invalidParams("Nearest ordering requires coordinates")
    }
    return order
  }

  private static func defaultOrder(
    _ arguments: ToolArguments, kinds: [String], context: SpatialContext
  ) throws -> String {
    if kinds.contains("obstacle") { return "highest" }
    if context.geometry != nil { return "nearest" }
    return try arguments.string("query") == nil ? "identifier" : "relevance"
  }

  /// The ORDER BY clause. Identifier ordering follows the `aviation_identifier` index so that a
  /// broad match can stop scanning once a page is filled. Without an explicit order, a text
  /// search ranks its matches by relevance, which sorts only the rows the text filter selects.
  private static func ordering(
    _ order: String, context: SpatialContext, searchText: String?
  ) throws -> SQLQueryString {
    if order == "highest" {
      return " ORDER BY elevation_msl_ft DESC NULLS LAST, id, kind, version_id"
    }
    if order == "nearest", let nearest = try context.nearestOrdering() { return nearest }
    if order == "relevance", let searchText {
      return try SearchIndexes.relevanceOrdering(matching: searchText)
    }
    return " ORDER BY upper(identifier), sequence NULLS LAST, id, kind, version_id"
  }
}

extension PeriodicQueries {
  private static let lineGeometryFields = [
    "missed_approach_geometry", "geometry_gaps", "missed_approach_geometry_gaps",
    "geometry_gap_sequences", "geometry_scope", "geometry_limitations"
  ]

  private static func entity(_ row: any SQLRow, includeGeometry: Bool) throws -> CompositeEntity {
    CompositeEntity(
      versionID: try row.decode(column: "version_id", as: UUID.self),
      kind: try row.decode(column: "kind", as: String.self),
      id: try row.decode(column: "id", as: String.self),
      record: try record(row, includeGeometry: includeGeometry))
  }

  private static func record(_ row: any SQLRow, includeGeometry: Bool) throws -> [String: Value] {
    let payload = try row.decode(column: "payload", as: String.self)
    var object = try JSONDecoder().decode([String: Value].self, from: Data(payload.utf8))
    object["id"] = .string(try row.decode(column: "id", as: String.self))
    object["record_kind"] = .string(try row.decode(column: "kind", as: String.self))
    if let country = try row.decode(column: "country", as: String?.self) {
      object[SafeFields.country] = .string(country)
    }
    object["identifier"] = .string(try row.decode(column: "identifier", as: String.self))
    object["name"] = .string(try row.decode(column: "name", as: String.self))
    if let msl = try row.decode(column: "elevation_msl_ft", as: Double?.self) {
      object["elevation_msl_ft"] = .double(msl)
    }
    if let agl = try row.decode(column: "height_agl_ft", as: Double?.self) {
      object["height_agl_ft"] = .double(agl)
    }
    object.merge(try SpatialContext.measurements(in: row)) { _, new in new }
    if row.contains(column: "altitude_match") {
      object["altitude_match"] = .string(try row.decode(column: "altitude_match", as: String.self))
    }
    let geometry = try row.decode(column: "geometry", as: String?.self)
    guard includeGeometry || geometry.map(isPoint) == true else {
      for field in lineGeometryFields { object.removeValue(forKey: field) }
      return object
    }
    if let geometry {
      if geometry.utf8.count <= 32_768 {
        object["geometry"] = try JSONDecoder().decode(Value.self, from: Data(geometry.utf8))
      } else {
        object["geometry_omitted"] = true
      }
    }
    return object
  }

  private static func isPoint(_ geoJSON: String) -> Bool {
    geoJSON.hasPrefix(#"{"type":"Point""#)
  }
}

/// A continuation token authenticated with a key that only this process holds, so a client can
/// neither forge an offset nor reuse a cursor after the server restarts.
struct QueryCursor: Codable {
  /// The deepest offset paging reaches; a query matching more must be narrowed instead.
  static let maximumOffset = 10_000
  private static let key = SymmetricKey(size: .bits256)
  private static let separator: Character = "."

  let versionToken: String
  let query: String
  let offset: Int

  static func signature(_ arguments: [String: Value]) throws -> String {
    var arguments = arguments
    arguments.removeValue(forKey: "cursor")
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return try encoder.encode(arguments).base64EncodedString()
  }

  static func decode(_ text: String) throws -> Self {
    let parts = text.split(separator: separator, omittingEmptySubsequences: false)
    guard parts.count == 2, let payload = Data(base64Encoded: String(parts[0])),
      let code = Data(base64Encoded: String(parts[1])),
      HMAC<SHA256>.isValidAuthenticationCode(code, authenticating: payload, using: key),
      let cursor = try? JSONDecoder().decode(Self.self, from: payload),
      (0...maximumOffset).contains(cursor.offset)
    else { throw StorageError.expiredCursor }
    return cursor
  }

  func encode() throws -> String {
    let payload = try JSONEncoder().encode(self)
    let code = HMAC<SHA256>.authenticationCode(for: payload, using: Self.key)
    return payload.base64EncodedString() + String(Self.separator)
      + Data(code).base64EncodedString()
  }
}

extension ToolResult {
  /// Offers the page at `cursor`, or marks the result partial when that page lies beyond the
  /// deepest offset paging reaches.
  mutating func offerPage(at cursor: QueryCursor) throws {
    guard cursor.offset <= QueryCursor.maximumOffset else {
      completeness = "partial"
      warnings.append(
        "More results match than paging reaches (\(QueryCursor.maximumOffset) records); "
          + "narrow the query to see the rest.")
      return
    }
    nextCursor = try cursor.encode()
  }
}
