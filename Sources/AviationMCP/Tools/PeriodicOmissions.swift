import Foundation
import MCP
import SQLKit

extension PeriodicQueries {
  /// What a query asked for and returned, which decides which parse errors bear on it.
  struct QueryScope {
    let kinds: [String]
    let entities: [CompositeEntity]
    let airports: AirportReferences
    let context: SpatialContext
    let radiusNM: Double

    init(
      kinds: [String], entities: [CompositeEntity], airports: AirportReferences,
      context: SpatialContext, arguments: ToolArguments
    ) throws {
      (self.kinds, self.entities, self.airports, self.context) = (
        kinds, entities, airports, context
      )
      radiusNM = try PeriodicQueries.radius(arguments, kinds: kinds)
    }
  }

  /// Parse-error warnings of the queried versions that bear on the query: those lying in the
  /// countries it concerns, or holding a record of the requested kind inside its geometry.
  static func omissions(
    _ composite: CompositeQuery, _ scope: QueryScope, on sql: any SQLDatabase
  ) async throws -> [String] {
    let countries = queryCountries(
      scope.entities, scope.airports, spatial: scope.context.isSpatial)
    var warnings: [String] = []
    for version in composite.versions.map(\.version) where version.parseErrorCount > 0 {
      let located = try await kindsWithRecordsInScope(of: version, scope, on: sql)
      warnings += version.omissionWarnings(
        for: scope.kinds, countries: countries, located: located)
    }
    return warnings
  }

  /// The countries the query concerns: those of the requested airports and of the returned
  /// records. Nil, meaning any country, when an airport did not resolve, when a returned record
  /// has no country, or when the query names no airport, area or record.
  private static func queryCountries(
    _ entities: [CompositeEntity], _ airports: AirportReferences, spatial: Bool
  ) -> Set<String>? {
    guard airports.all.allSatisfy({ $0.resolution == .matched }) else { return nil }
    let recordCountries = entities.map { $0.record[SafeFields.country]?.stringValue }
    guard !recordCountries.contains(nil) else { return nil }
    let countries = airports.countries.union(recordCountries.compactMap(\.self))
    return countries.isEmpty && !spatial && airports.all.isEmpty ? nil : countries
  }

  /// The requested kinds of which `version` holds a record inside the query's geometry.
  private static func kindsWithRecordsInScope(
    of version: SourceVersion, _ scope: QueryScope, on sql: any SQLDatabase
  ) async throws -> Set<String> {
    guard scope.context.isSpatial else { return [] }
    var located: Set<String> = []
    for kind in scope.kinds {
      let rows = try await sql.raw(
        """
        SELECT 1 AS present FROM aviation_records
        WHERE version_id = \(bind: version.id) AND kind = \(bind: kind)
        \(try scope.context.filter(radiusNM: scope.radiusNM)) LIMIT 1
        """
      ).all()
      if !rows.isEmpty { located.insert(kind) }
    }
    return located
  }
}
