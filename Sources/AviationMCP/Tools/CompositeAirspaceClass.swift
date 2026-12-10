import SQLKit

extension CompositeQuery {
  /// The class of an airspace record that the FAA publishes, such as `class_b` or `restricted`,
  /// whether the record comes from the FAA or a community source; NULL for any other airspace.
  static var airspaceClass: SQLQueryString { airspaceClass(of: "aviation_records") }

  /// The class of the airspace record the table alias names.
  static func airspaceClass(of alias: String) -> SQLQueryString {
    """
    CASE WHEN \(ident: alias).data->>'airspace_type' = 'CTR'
        AND \(ident: alias).data->>'icao_class' IN ('B', 'C', 'D')
      THEN 'class_' || lower(\(ident: alias).data->>'icao_class')
      WHEN \(ident: alias).data->>'airspace_type' = 'controlled'
        AND \(ident: alias).data->>'class' IN ('B', 'C', 'D')
      THEN 'class_' || lower(\(ident: alias).data->>'class')
      WHEN \(ident: alias).data->>'airspace_type' = 'special_use'
      THEN CASE \(ident: alias).data->>'restrictive_type'
        WHEN 'R' THEN 'restricted' WHEN 'P' THEN 'prohibited' WHEN 'W' THEN 'warning'
        WHEN 'A' THEN 'alert' END
      WHEN \(ident: alias).data->>'airspace_type' IN ('restricted', 'prohibited', 'warning', 'alert')
      THEN \(ident: alias).data->>'airspace_type' END
    """
  }

  static let airspaceKind = "airspace"

  /// The airspace types that every source names alike, so that two records of one type that
  /// overlap describe one airspace.
  static let sharedAirspaceTypes = ["CTR", "CTA", "TMA", "ATZ", "MATZ", "RMZ", "TMZ"]

  /// Keeps a controlled or regulated airspace record unless a record of the same type in a
  /// better-ranked version contains a point of it, which that record then duplicates. Records of
  /// other kinds and types are unaffected.
  static var withoutBetterAirspaceCover: SQLQueryString {
    """
     AND (aviation_records.kind <> \(bind: airspaceKind)::text
      OR aviation_records.data->>'airspace_type' <> ALL(\(bind: sharedAirspaceTypes)::text[])
      OR NOT EXISTS (SELECT 1 FROM aviation_records b
        WHERE b.version_id = ANY(\(own("better_ids"))::uuid[]) AND b.kind = aviation_records.kind
          AND b.data->>'airspace_type' = aviation_records.data->>'airspace_type'
          AND ST_Intersects(b.geometry,
            ST_PointOnSurface(aviation_records.geometry::geometry)::geography)))
    """
  }

  /// Whether a record of the same airspace class in a better-ranked version contains a point of
  /// the airspace record, which that record then duplicates.
  static var hasBetterAirspaceCovering: SQLQueryString {
    """
    EXISTS (SELECT 1 FROM aviation_records b
      WHERE b.version_id = ANY(mine.better_ids) AND b.kind = aviation_records.kind
        AND \(airspaceClass(of: "b")) = \(airspaceClass)
        AND ST_Intersects(b.geometry,
          ST_PointOnSurface(aviation_records.geometry::geometry)::geography))
    """
  }

  /// The airspace classes, as `country:class`, that the entry's version drops wholesale because a
  /// better-ranked version lists them in full.
  func excludedClasses(for entry: KindRank) -> Set<String> {
    ranking.filter { $0.kind == entry.kind && $0.rank < entry.rank }.reduce(into: []) {
      let coverage = $1.version.source.coverage(kind: entry.kind)
      for country in coverage.countries ?? [] {
        $0.formUnion(coverage.exhaustiveClasses.map { "\(country):\($0)" })
      }
    }
  }

  /// The airspace classes, as `country:class`, that the entry's own source lists in full within
  /// countries a better-ranked version also covers. A better version need not list them in full,
  /// so the entry drops only the records that version has a covering record for.
  func coveredClasses(for entry: KindRank) -> Set<String> {
    let own = entry.version.source.coverage(kind: entry.kind)
    return ranking.filter { $0.kind == entry.kind && $0.rank < entry.rank }.reduce(into: []) {
      let countries = (own.countries ?? []).intersection($1.version.countries(kind: entry.kind))
      for country in countries { $0.formUnion(own.exhaustiveClasses.map { "\(country):\($0)" }) }
    }
  }
}

extension SourceVersion {
  /// The countries the version covers: its source's territory, or for a source published by
  /// country, its dataset.
  func countries(kind: String) -> Set<String> {
    source.coverage(kind: kind).countries ?? (dataset.isEmpty ? [] : [dataset])
  }
}
