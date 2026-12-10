import Foundation
import MCP
import SQLKit

/// A record taken whole from the best-ranked source describing its entity, with the safe fields
/// that lower-ranked descriptions of the same entity filled in.
struct CompositeEntity: Sendable {
  /// The version the record was taken from.
  let versionID: UUID
  let kind: String
  let id: String
  var record: [String: Value]
  /// The version each merged field was taken from.
  var fieldSources: [String: UUID] = [:]
}

/// Fields that describe an entity independently of its position, geometry and operation, so a
/// lower-ranked source may supply them when the best source lacks them.
enum SafeFields {
  /// The record's territory, stored in its own column rather than among its data.
  static let country = "country"

  static let airport: Set<String> = [
    "iata_code", "icao_identifier", "faa_lid", "gps_code", "local_code", "aliases", "city",
    "state", "region", "website", "wikipedia", country
  ]

  static func fields(of kind: String) -> Set<String> {
    kind == "airport" ? airport : []
  }
}

/// How records of one kind published by different sources are recognized as one entity.
enum EntityMatch {
  /// Records sharing an identity key within a distance describe one entity. Airports that share
  /// no key still describe one entity when they are the same kind of facility within
  /// ``airportNearbyMeters`` of each other.
  case identity(radiusMeters: Double)
  /// Records within a distance describe one entity.
  case proximity(radiusMeters: Double)

  private static let metersPerNauticalMile = 1_852.0
  private static let airportRadiusNM = 5.0
  private static let airportNearbyNM = 0.1
  private static let pointRadiusNM = 10.0
  private static let obstacleRadiusMeters = 100.0

  /// How airport records are matched.
  static let airport = Self(kind: "airport")

  /// The distance within which airports of one facility class describe one entity without sharing a
  /// key, or nil for kinds that match by key alone.
  static func nearbyMeters(kind: String) -> Double? {
    kind == "airport" ? airportNearbyNM * metersPerNauticalMile : nil
  }

  /// The distance within which records describe one entity.
  var radiusMeters: Double {
    switch self {
    case .identity(let radius), .proximity(let radius): radius
    }
  }

  init(kind: String) {
    switch kind {
    case "airport":
      self = .identity(radiusMeters: Self.airportRadiusNM * Self.metersPerNauticalMile)
    case "obstacle": self = .proximity(radiusMeters: Self.obstacleRadiusMeters)
    default: self = .identity(radiusMeters: Self.pointRadiusNM * Self.metersPerNauticalMile)
    }
  }
}

/// Composes the records of several ranked source versions into one record per entity.
///
/// A record survives only when no better-ranked record describes the same entity and no
/// better-ranked source lists every entity of its kind in the record's country. Both rules are
/// anti-joins, so the caller's filters, ordering and paging apply to the surviving records
/// alone. Kinds that only one rank of versions holds compose to a plain version filter.
struct CompositeQuery: Sendable {
  let kinds: [String]
  /// The versions holding the kinds, best first within each kind.
  let versions: [RankedVersion]
  /// The best versions of the sources the query names, which it lists even when they hold none of
  /// its kinds.
  let context: [RankedVersion]
  /// Identifies the ranked versions of the query's kinds and the standing of its named sources, so
  /// a cursor ends when either changes.
  let versionToken: String
  private let ranking: [KindRank]
  private let contested: Set<String>

  private var rankedKinds: [KindRank] { ranking.filter { contested.contains($0.kind) } }

  /// Ranks the versions holding `kinds`. Fails when a named source has never been published, or
  /// when no version holds any of the kinds and a named source has no effective version to
  /// explain why.
  init(kinds: [String], sources: [SourceName], snapshot: SourceSnapshot) throws {
    for source in sources where !source.partitioned && snapshot.best(source) == nil {
      throw StorageError.unavailable(source, reason: snapshot.unavailability(of: source))
    }
    let ranking = snapshot.ranking(kinds: kinds)
    if ranking.isEmpty, let missing = sources.first(where: { snapshot.versions[$0] == nil }) {
      throw StorageError.unavailable(missing, reason: snapshot.unavailability(of: missing))
    }
    let byID = Dictionary(snapshot.ranked.values.map { ($0.version.id, $0) }) { first, _ in first }
    var seen = Set<UUID>()
    self.kinds = kinds
    self.ranking = ranking
    versions = ranking.compactMap {
      seen.insert($0.version.id).inserted ? byID[$0.version.id] : nil
    }
    context = sources.compactMap { snapshot.best($0) }
    contested = Set(
      Dictionary(grouping: ranking, by: \.kind).filter { Set($0.value.map(\.rank)).count > 1 }.keys)
    versionToken = Normalization.checksum(
      Data(
        ([snapshot.token(for: kinds)] + context.map { "\($0.version.id)|\($0.status)" }).joined(
          separator: "\n"
        ).utf8))
  }

  /// The `WITH` clause the restriction refers to, to place before the query's `SELECT`.
  var commonTableExpression: SQLQueryString {
    guard !contested.isEmpty else { return "" }
    return "WITH \(rankedTable) "
  }

  /// The `FROM` clause and the conditions that keep only the best record of each entity.
  var restriction: SQLQueryString {
    var query: SQLQueryString = """
       FROM aviation_records WHERE version_id IN (\(binds: versions.map(\.version.id)))
        AND kind IN (\(binds: kinds))
      """
    let matches = contested.map(EntityMatch.init(kind:))
    if matches.contains(where: \.isIdentity) {
      query += Self.withoutBetterIdentityMatch
    }
    if matches.contains(where: { !$0.isIdentity }) {
      query += Self.withoutBetterMatch(
        "ST_DWithin(b.geometry, aviation_records.geometry, \(Self.own("proximity_m")))")
    }
    if rankedKinds.contains(where: {
      !excludedCountries(for: $0).isEmpty || !excludedClasses(for: $0).isEmpty
    }) {
      query += """
         AND NOT EXISTS (SELECT 1 FROM ranked mine
          WHERE mine.version_id = aviation_records.version_id AND mine.kind = aviation_records.kind
            AND (aviation_records.country = ANY(mine.excluded)
              OR aviation_records.country || ':' || \(Self.airspaceClass) = ANY(mine.excluded_classes)))
        """
    }
    return query
  }

  /// The ranked versions with the rank, the countries and airspace classes better-ranked sources
  /// list in full, and the distances that match an entity, for each contested kind they hold.
  private var rankedTable: SQLQueryString {
    let rows = rankedKinds.map { entry -> SQLQueryString in
      let (identity, proximity) = matchRadii(for: entry)
      return """
        (\(bind: entry.version.id)::uuid, \(bind: entry.kind)::text, \(bind: entry.rank)::integer,
          \(bind: excludedCountries(for: entry).sorted())::text[],
          \(bind: excludedClasses(for: entry).sorted())::text[],
          \(bind: identity)::double precision, \(bind: proximity)::double precision,
          \(bind: EntityMatch.nearbyMeters(kind: entry.kind))::double precision,
          \(bind: betterVersions(than: entry))::uuid[])
        """
    }
    return """
      ranked(version_id, kind, rank, excluded, excluded_classes, identity_m, proximity_m, nearby_m,\
        better_ids) AS (VALUES \
      \(rows.joined(separator: ", ")))
      """
  }

  /// A column of the ranked version of the record being kept or dropped. As a scalar subquery it
  /// serves as a parameter of an index probe, so each record costs one probe of the records near
  /// it rather than one for each better-ranked version.
  private static func own(_ column: String) -> SQLQueryString {
    """
    (SELECT mine.\(ident: column) FROM ranked mine
      WHERE mine.version_id = aviation_records.version_id AND mine.kind = aviation_records.kind)
    """
  }

  /// Whether an airport record is a heliport, which a runway aerodrome beside it is not.
  private static func isHeliport(_ alias: String) -> SQLQueryString {
    """
    COALESCE(lower(\(ident: alias).data->>'facility_type')
      IN ('heliport', 'hp', 'civilheliport', 'militaryheliport'), FALSE)
    """
  }

  /// Keeps a record unless a better-ranked record shares an identity key with it nearby or, for
  /// airports, is the same kind of facility within a few hundred meters. A record with no keys
  /// cannot match by key, and a record of the best-ranked version has no better match, so each skips
  /// the probe of the records near it. Each way of matching is
  /// its own anti-join, so each probes the index that suits it; OFFSET 0 keeps the nearby probe
  /// to the geometry index rather than also scanning other indexes of the better-ranked versions.
  private static var withoutBetterIdentityMatch: SQLQueryString {
    """
     AND (COALESCE(cardinality(aviation_records.identity_keys), 0) = 0 OR cardinality(\(own("better_ids"))) = 0
      OR NOT EXISTS (SELECT 1 FROM aviation_records b
        JOIN ranked better ON better.version_id = b.version_id AND better.kind = b.kind
        WHERE b.kind = aviation_records.kind AND better.rank < \(own("rank"))
          AND b.identity_keys && aviation_records.identity_keys
          AND ST_DWithin(b.geometry, aviation_records.geometry, \(own("identity_m")))))
     AND (\(own("nearby_m")) IS NULL OR cardinality(\(own("better_ids"))) = 0
      OR NOT EXISTS (SELECT 1 FROM (
          SELECT b.version_id, b.kind, b.data FROM aviation_records b
          WHERE ST_DWithin(b.geometry, aviation_records.geometry, \(own("nearby_m")))
          OFFSET 0) b
        WHERE b.version_id = ANY(\(own("better_ids"))::uuid[]) AND b.kind = aviation_records.kind
          AND \(isHeliport("b")) = \(isHeliport("aviation_records"))))
    """
  }

  /// Keeps a record unless a record of a better-ranked version of its kind satisfies `condition`,
  /// in which `b` is that record.
  private static func withoutBetterMatch(_ condition: SQLQueryString) -> SQLQueryString {
    """
     AND NOT EXISTS (SELECT 1 FROM aviation_records b
      JOIN ranked better ON better.version_id = b.version_id AND better.kind = b.kind
      WHERE b.kind = aviation_records.kind AND better.rank < \(own("rank"))
        AND \(condition))
    """
  }

  /// The countries in which a better-ranked source of the entry's kind lists every entity.
  private func excludedCountries(for entry: KindRank) -> Set<String> {
    ranking.filter { $0.kind == entry.kind && $0.rank < entry.rank }.reduce(into: []) {
      let coverage = $1.version.source.coverage(kind: entry.kind)
      if coverage.exhaustive, let countries = coverage.countries { $0.formUnion(countries) }
    }
  }

  private func betterVersions(than entry: KindRank) -> [UUID] {
    ranking.filter { $0.kind == entry.kind && $0.rank < entry.rank }.map(\.version.id)
  }

  /// The airspace classes, as `country:class`, that a better-ranked source lists in full.
  private func excludedClasses(for entry: KindRank) -> Set<String> {
    ranking.filter { $0.kind == entry.kind && $0.rank < entry.rank }.reduce(into: []) {
      let coverage = $1.version.source.coverage(kind: entry.kind)
      for country in coverage.countries ?? [] {
        $0.formUnion(coverage.exhaustiveClasses.map { "\(country):\($0)" })
      }
    }
  }

  /// The class of an airspace record that the FAA publishes, such as `class_b` or `restricted`;
  /// NULL for any other airspace.
  private static var airspaceClass: SQLQueryString {
    """
    CASE WHEN aviation_records.data->>'airspace_type' = 'CTR'
        AND aviation_records.data->>'icao_class' IN ('B', 'C', 'D')
      THEN 'class_' || lower(aviation_records.data->>'icao_class')
      WHEN aviation_records.data->>'airspace_type' IN ('restricted', 'prohibited', 'warning', 'alert')
      THEN aviation_records.data->>'airspace_type' END
    """
  }

  private func matchRadii(for entry: KindRank) -> (identity: Double?, proximity: Double?) {
    switch EntityMatch(kind: entry.kind) {
    case .identity(let radius): (radius, nil)
    case .proximity(let radius): (nil, radius)
    }
  }
}

extension CompositeQuery {
  /// The versions the entities came from, in the order they first appear, then the query's named
  /// sources.
  func sources(for entities: [CompositeEntity]) -> ResultSources {
    let ranked = Dictionary(versions.map { ($0.version.id, $0) }) { first, _ in first }
    var sources = ResultSources()
    for entity in entities {
      let fieldSources = entity.fieldSources.sorted { $0.key < $1.key }.map(\.value)
      for id in [entity.versionID] + fieldSources {
        if let version = ranked[id] { sources.include(version) }
      }
    }
    for version in context { sources.include(version) }
    return sources
  }

  /// Fills each entity's missing safe fields from the lower-ranked records the entity displaced,
  /// taking each field from the best-ranked record that has it.
  func merge(_ entities: [CompositeEntity], on sql: any SQLDatabase) async throws
    -> [CompositeEntity]
  {
    let mergeable = entities.filter {
      contested.contains($0.kind) && !SafeFields.fields(of: $0.kind).isEmpty
        && EntityMatch(kind: $0.kind).isIdentity
    }
    guard !mergeable.isEmpty else { return entities }
    var merged = entities
    let positions = Dictionary(
      entities.indices.map { (MergeKey(entities[$0]), $0) }
    ) { first, _ in first }
    for row in try await displaced(mergeable, on: sql) {
      guard let position = positions[row.key] else { continue }
      merged[position].fill(from: row)
    }
    return merged
  }

  private func displaced(_ entities: [CompositeEntity], on sql: any SQLDatabase) async throws
    -> [DisplacedFields]
  {
    let page = entities.map {
      "(\(bind: $0.versionID)::uuid, \(bind: $0.kind)::text, \(bind: $0.id)::text)"
        as SQLQueryString
    }
    let safe = Array(Set(entities.flatMap { SafeFields.fields(of: $0.kind) })).sorted()
    // OFFSET 0 keeps the lateral probe from being flattened into a join, so each kept record costs
    // one probe of the records near it rather than one for each lower-ranked version.
    return try await sql.raw(
      """
      WITH \(rankedTable), page(version_id, kind, id) AS (VALUES \(page.joined(separator: ", ")))
      SELECT k.version_id AS kept_version, k.kind AS kept_kind, k.id AS kept_id,
        w.version_id AS version_id,
        (SELECT jsonb_object_agg(key, value) FROM jsonb_each(
            w.data || jsonb_strip_nulls(jsonb_build_object(\(bind: SafeFields.country)::text,
              w.country)))
          WHERE key IN (\(binds: safe)) AND value <> 'null'::jsonb)::text AS fields
      FROM page
      JOIN aviation_records k
        ON k.version_id = page.version_id AND k.kind = page.kind AND k.id = page.id
      JOIN ranked mine ON mine.version_id = k.version_id AND mine.kind = k.kind
      CROSS JOIN LATERAL (
        SELECT w.version_id, w.kind, w.id, w.data, w.country FROM aviation_records w
        WHERE w.kind = k.kind AND w.identity_keys && k.identity_keys
          AND ST_DWithin(w.geometry, k.geometry, mine.identity_m)
        UNION
        SELECT w.version_id, w.kind, w.id, w.data, w.country FROM aviation_records w
        WHERE w.kind = k.kind AND ST_DWithin(w.geometry, k.geometry, mine.nearby_m)
          AND \(Self.isHeliport("w")) = \(Self.isHeliport("k"))
        OFFSET 0) w
      JOIN ranked worse
        ON worse.version_id = w.version_id AND worse.kind = w.kind AND worse.rank > mine.rank
      ORDER BY worse.rank, w.version_id, w.id
      """
    ).all().map(DisplacedFields.init)
  }
}

extension EntityMatch {
  fileprivate var isIdentity: Bool {
    if case .identity = self { true } else { false }
  }
}

private struct MergeKey: Hashable {
  let versionID: UUID
  let kind: String
  let id: String

  init(_ entity: CompositeEntity) {
    versionID = entity.versionID
    kind = entity.kind
    id = entity.id
  }

  init(versionID: UUID, kind: String, id: String) {
    self.versionID = versionID
    self.kind = kind
    self.id = id
  }
}

/// The safe fields of a lower-ranked record that an entity displaced.
private struct DisplacedFields {
  let key: MergeKey
  let versionID: UUID
  let fields: [String: Value]

  init(_ row: any SQLRow) throws {
    key = MergeKey(
      versionID: try row.decode(column: "kept_version", as: UUID.self),
      kind: try row.decode(column: "kept_kind", as: String.self),
      id: try row.decode(column: "kept_id", as: String.self))
    versionID = try row.decode(column: "version_id", as: UUID.self)
    fields =
      try row.decode(column: "fields", as: String?.self).map {
        try JSONDecoder().decode([String: Value].self, from: Data($0.utf8))
      } ?? [:]
  }
}

extension CompositeEntity {
  fileprivate mutating func fill(from displaced: DisplacedFields) {
    for (field, value) in displaced.fields where record[field] == nil || record[field] == .null {
      record[field] = value
      fieldSources[field] = displaced.versionID
    }
  }
}
