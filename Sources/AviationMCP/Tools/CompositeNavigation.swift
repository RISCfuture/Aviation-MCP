import Foundation
import SQLKit

extension CompositeQuery {
  /// Whether the better-ranked record `b` shares a designator key with the record being kept, or
  /// lies within the distance that sharing only a name-derived key matches at, when the kind has
  /// one.
  static var sharesStrongKeyOrIsNear: SQLQueryString {
    """
    (\(own("name_m")) IS NULL
      OR ST_DWithin(b.geometry, aviation_records.geometry, \(own("name_m")))
      OR EXISTS (SELECT 1 FROM unnest(aviation_records.identity_keys) key
        WHERE starts_with(key, \(literal: IdentityKeys.reportingPointDesignatorPrefix))
          AND key = ANY(b.identity_keys)))
    """
  }

  /// Keeps a navaid that has no identity keys unless a better-ranked navaid of the same family
  /// and identifier lies within a few miles. The nested select with OFFSET 0 keeps the probe to
  /// the geometry index.
  static var withoutBetterKeylessNavaid: SQLQueryString {
    """
    (aviation_records.kind <> 'navaid'
      OR COALESCE(cardinality(aviation_records.identity_keys), 0) > 0
      OR cardinality(\(own("better_ids"))) = 0
      OR NOT EXISTS (SELECT 1 FROM (
          SELECT b.version_id, b.kind, b.identifier, b.data FROM aviation_records b
          WHERE ST_DWithin(b.geometry, aviation_records.geometry,
            \(literal: EntityMatch.keylessNavaidMeters))
          OFFSET 0) b
        WHERE b.version_id = ANY(\(own("better_ids"))::uuid[]) AND b.kind = 'navaid'
          AND upper(b.identifier) = upper(aviation_records.identifier)
          AND \(navaidFamily("b")) IS NOT DISTINCT FROM \(navaidFamily("aviation_records"))
          AND \(navaidFamily("b")) IS NOT NULL))
    """
  }

  /// The family of a navaid record, from its facility type: any VOR variant is a VOR, an NDB with
  /// or without DME an NDB, and a DME or TACAN a DME.
  private static func navaidFamily(_ alias: String) -> SQLQueryString {
    """
    (CASE WHEN upper(\(ident: alias).data->>'facility_type') LIKE '%VOR%' THEN 'vor'
      WHEN upper(\(ident: alias).data->>'facility_type') LIKE '%NDB%' THEN 'ndb'
      WHEN upper(\(ident: alias).data->>'facility_type') ~ 'DME|TACAN' THEN 'dme' END)
    """
  }
}
