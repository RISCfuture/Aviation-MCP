import Foundation
import SQLKit
import SwiftAIXM

extension CompositeQuery {
  static let airspaceKind = "airspace"

  /// The share of the smaller of two extents, laterally or vertically, that the copies of one
  /// airspace overlap by at least.
  private static let smallerOverlapShare = 0.8
  /// The share of the larger of two extents that the copies of one airspace overlap by at least,
  /// so that an airspace is not taken for a much larger one that contains it.
  private static let largerOverlapShare = 0.5
  /// The tolerance footprints are simplified to before they are compared, as a share of the side
  /// of a square as large as the footprint's bounding box.
  private static let simplificationShare = 0.005
  /// The height, in feet, that stands in for an unlimited ceiling.
  private static let unlimitedFeet = 100_000.0

  /// The class of an airspace record that the FAA publishes, such as `class_b` or `restricted`,
  /// whether the record comes from the FAA or a community source; NULL for any other airspace.
  static var airspaceClass: SQLQueryString {
    """
    CASE WHEN aviation_records.data->>'airspace_type' = 'CTR'
        AND aviation_records.data->>'icao_class' IN ('B', 'C', 'D')
      THEN 'class_' || lower(aviation_records.data->>'icao_class')
      WHEN aviation_records.data->>'airspace_type' = 'controlled'
        AND aviation_records.data->>'class' IN ('B', 'C', 'D')
      THEN 'class_' || lower(aviation_records.data->>'class')
      WHEN aviation_records.data->>'airspace_type' = 'special_use'
      THEN CASE aviation_records.data->>'restrictive_type'
        WHEN 'R' THEN 'restricted' WHEN 'P' THEN 'prohibited' WHEN 'W' THEN 'warning'
        WHEN 'A' THEN 'alert' END
      WHEN aviation_records.data->>'airspace_type'
        IN ('restricted', 'prohibited', 'warning', 'alert')
      THEN aviation_records.data->>'airspace_type' END
    """
  }

  /// Keeps an airspace record unless a better-ranked version publishes the same airspace: a
  /// record of the same family and designation, sharing a country with it, whose vertical band
  /// and footprint each overlap the record's by most of the smaller extent and half the larger. A
  /// record that publishes no vertical limits at all states only a footprint, so a better record
  /// of that footprint that does publish limits duplicates it.
  ///
  /// The CASE compares footprints, which reads whole geometries, only for records that already
  /// match on everything else.
  static var withoutBetterAirspaceCopy: SQLQueryString {
    """
     AND (aviation_records.kind <> \(bind: airspaceKind)::text OR aviation_records.geometry IS NULL
      OR cardinality(\(own("better_ids"))) = 0
      OR NOT EXISTS (SELECT 1 FROM ranked mine
        CROSS JOIN LATERAL \(profile(of: "aviation_records", in: "mine")) a
        JOIN ranked better ON better.version_id = ANY(mine.better_ids) AND better.kind = mine.kind
        JOIN aviation_records b ON b.version_id = better.version_id AND b.kind = better.kind
          AND b.geometry && aviation_records.geometry
        CROSS JOIN LATERAL \(profile(of: "b", in: "better")) c
        WHERE mine.version_id = aviation_records.version_id AND mine.kind = aviation_records.kind
          AND CASE WHEN c.family = a.family
              AND \(sharesDesignation)
              AND a.countries && c.countries AND \(sharesVerticalBand)
            THEN \(sharesFootprint(of: "aviation_records", and: "b")) ELSE FALSE END))
    """
  }

  /// Whether the profiles `a` and `c` carry one designation, or one of them accepts any within
  /// its family, or `a` states none and so is a vaguer copy of the better `c`. A prohibited,
  /// restricted or danger area is never taken for a copy of another designation.
  private static var sharesDesignation: SQLQueryString {
    """
    ((a.designation IS NOT DISTINCT FROM c.designation OR a.designation IS NULL
        OR a.designation = \(literal: AirspaceKind.anyDesignation)
        OR c.designation = \(literal: AirspaceKind.anyDesignation))
      AND (a.designation IS NULL OR a.designation NOT IN ('prohibited', 'restricted', 'danger')
        OR a.designation = c.designation))
    """
  }

  /// The family, designation, vertical band in feet and countries of the airspace record
  /// `record` of the ranked version `version`, which names its source's airspace types.
  /// Airspace a source types only by its ICAO class, with no airspace type at all, is controlled
  /// airspace of that class unless it is class G; an unmapped type has no family.
  /// The fields are read from the record's data in one pass.
  private static func profile(of record: String, in version: String) -> SQLQueryString {
    let types: SQLQueryString = "\(ident: version).airspace_types"
    return """
      (SELECT CASE WHEN airspace_type IS NULL
            THEN CASE WHEN icao_class <> 'G' THEN 'controlled' END
            ELSE kind->>0 END AS family,
          CASE WHEN COALESCE(kind->>0, 'controlled') = 'controlled' THEN icao_class
            ELSE kind->>1 END AS designation,
          floor, ceiling, limitless, countries
        FROM (SELECT fields.airspace_type,
          COALESCE(\(types) -> (fields.airspace_type || '/' || fields.restrictive_type),
            \(types) -> fields.airspace_type) AS kind,
          substring(COALESCE(fields.icao_class, fields.class) FROM '^[A-G]$') AS icao_class,
          \(limit("fields.lower_limit")) AS floor, \(limit("fields.upper_limit")) AS ceiling,
          fields.lower_limit IS NULL AND fields.upper_limit IS NULL AS limitless,
          array_remove(ARRAY[\(ident: record).country], NULL) || \(ident: version).countries
            AS countries
          FROM jsonb_to_record(\(ident: record).data) AS fields(airspace_type text,
            restrictive_type text, icao_class text, class text, lower_limit jsonb,
            upper_limit jsonb)) described)
      """
  }

  /// A vertical limit in feet, counting flight levels as 100 ft each; NULL when the limit is
  /// missing, above ground level other than the surface, or of an unknown unit or datum.
  private static func limit(_ limit: SQLQueryString) -> SQLQueryString {
    """
    (CASE \(limit)->>'reference' WHEN 'ground' THEN 0::double precision
        WHEN 'unlimited' THEN \(literal: unlimitedFeet)::double precision
        ELSE CASE WHEN \(limit)->>'unit' = 'flight_level'
            THEN (\(limit)->>'value')::double precision * 100
          WHEN \(limit)->>'unit' = 'ft' AND \(limit)->>'datum' = 'MSL'
            THEN (\(limit)->>'value')::double precision
          WHEN \(limit)->>'unit' = 'ft' AND \(limit)->>'datum' = 'AGL'
            AND (\(limit)->>'value')::double precision = 0 THEN 0::double precision END
      END)
    """
  }

  /// Whether the vertical bands of the profiles `a` and `c` describe one airspace, or `a`
  /// publishes no limits and `c` publishes both. A limit that cannot be compared matches nothing,
  /// which `LEAST` and `GREATEST` would otherwise skip.
  private static var sharesVerticalBand: SQLQueryString {
    let overlap: SQLQueryString = "(LEAST(a.ceiling, c.ceiling) - GREATEST(a.floor, c.floor))"
    return """
      ((a.limitless AND c.floor IS NOT NULL AND c.ceiling IS NOT NULL)
        OR (a.floor IS NOT NULL AND a.ceiling IS NOT NULL
          AND c.floor IS NOT NULL AND c.ceiling IS NOT NULL AND \(overlap) > 0
          AND \(overlapsMostly(overlap, "(a.ceiling - a.floor)", "(c.ceiling - c.floor)"))))
      """
  }

  /// Whether the footprints of two airspace records describe one airspace. Each footprint is
  /// measured and intersected as an outline simplified to a tolerance far below the overlap that
  /// decides a match, and comparing areas first spares the intersection of outlines of unlike
  /// size.
  private static func sharesFootprint(of first: String, and second: String) -> SQLQueryString {
    """
    (SELECT CASE WHEN LEAST(first_area, second_area) > 0
        AND LEAST(first_area, second_area)
          >= \(literal: largerOverlapShare) * GREATEST(first_area, second_area)
      THEN \(overlapsMostly(
        """
        ST_Area(ST_Intersection(ST_CollectionExtract(ST_MakeValid(first_outline), 3),
          ST_CollectionExtract(ST_MakeValid(second_outline), 3)))
        """,
        "first_area", "second_area")) ELSE FALSE END
      FROM (SELECT first_outline, second_outline,
          ST_Area(first_outline) AS first_area, ST_Area(second_outline) AS second_area
        FROM (SELECT \(outline(of: first)) AS first_outline,
          \(outline(of: second)) AS second_outline OFFSET 0) outlines) sized)
    """
  }

  /// The footprint of an airspace record simplified to a share of the size of its bounding box.
  private static func outline(of record: String) -> SQLQueryString {
    """
    ST_Simplify(\(ident: record).geometry::geometry,
      \(literal: simplificationShare) * sqrt(ST_Area(ST_Envelope(\(ident: record).geometry::geometry))),
      true)
    """
  }

  /// Whether `overlap` covers most of the smaller of two extents and half the larger.
  private static func overlapsMostly(
    _ overlap: SQLQueryString, _ first: SQLQueryString, _ second: SQLQueryString
  ) -> SQLQueryString {
    """
    \(overlap) >= GREATEST(\(literal: smallerOverlapShare) * LEAST(\(first), \(second)),
      \(literal: largerOverlapShare) * GREATEST(\(first), \(second)))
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

  /// The source's airspace type vocabulary, as JSON, for an airspace entry; nil for other kinds.
  func airspaceTypes(for entry: KindRank) -> String? {
    guard entry.kind == Self.airspaceKind else { return nil }
    return AirspaceVocabulary(entry.version.source)?.json
  }
}

extension SourceVersion {
  /// The countries the version covers: its source's territory, the countries of its AIXM data
  /// set, or for a source published by country, its dataset.
  func countries(kind: String) -> Set<String> {
    if let countries = source.coverage(kind: kind).countries { return countries }
    if let aixm = AIXMSource(source, dataset: dataset) {
      return Set(aixm.countries.map(\.identifier))
    }
    return dataset.isEmpty ? [] : [dataset]
  }
}
