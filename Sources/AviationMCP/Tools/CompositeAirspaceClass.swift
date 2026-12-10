import SQLKit

extension CompositeQuery {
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
      WHEN aviation_records.data->>'airspace_type' IN ('restricted', 'prohibited', 'warning', 'alert')
      THEN aviation_records.data->>'airspace_type' END
    """
  }
}

extension SourceVersion {
  /// The countries the version covers: its source's territory, or for a source published by
  /// country, its dataset.
  func countries(kind: String) -> Set<String> {
    source.coverage(kind: kind).countries ?? (dataset.isEmpty ? [] : [dataset])
  }
}
