import Foundation
import MCP

/// A navigation or procedure record a route element may resolve to.
struct RouteRecord: Sendable {
  let id: String
  let kind: String
  let identifier: String
  let name: String
  let data: [String: Value]
  let position: GeoPoint?

  /// The FAA location identifier and ICAO code an airport record answers to.
  var airportCodes: [String] {
    [identifier, data["faa_lid"]?.stringValue, data["icao_identifier"]?.stringValue]
      .compactMap { $0?.uppercased() }
  }

  /// A VOR test facility (VOT) radiates a test signal; it is not a point to navigate to.
  var isTestFacility: Bool { data["facility_type"] == "VOT" }

  var transition: String? { data["transition"]?.stringValue }

  /// Whether a procedure record is a runway transition, as `ProcedureExpansion` tells them.
  var isRunwayTransition: Bool {
    guard let name = transition?.uppercased() else { return false }
    return name.hasPrefix("RW") || name == "ALL"
  }

  var segments: [[String: Value]] {
    data["segments"]?.arrayValue?.compactMap(\.objectValue) ?? []
  }

  var legs: [[String: Value]] { data["legs"]?.arrayValue?.compactMap(\.objectValue) ?? [] }

  /// The positions in `segments` of an airway point with this identifier.
  func segmentIndices(of identifier: String) -> [Int] {
    let segments = segments
    return segments.indices.filter {
      segments[$0]["identifier"]?.stringValue?.uppercased() == identifier
    }
  }

  /// Whether the importer withheld this record's geometry because a parse error may have
  /// dropped one of its points or legs, so what remains cannot be joined up.
  var hasWithheldGeometry: Bool { data["geometry_scope"] == "unavailable_due_to_parse_errors" }

  /// The record as a candidate to choose with `selections`.
  var candidate: [String: Value] {
    var fields: [String: Value] = [
      "id": .string(id), "record_kind": .string(kind), "identifier": .string(identifier),
      "name": .string(name)
    ]
    for key in ["facility_type", "airway_type", "city", "state", "icao_region"] {
      fields[key] = data[key]
    }
    fields["position"] = position.map {
      Normalization.point(latitude: $0.latitude, longitude: $0.longitude)
    }
    return fields
  }
}

/// A point on the resolved path, with the leg that arrives at it.
struct RoutePoint: Sendable {
  let identifier: String
  let kind: String
  let position: GeoPoint
  /// The index of the route element that produced the point.
  let element: Int
  var via = "DCT"
  var viaKind = "direct"
  /// What the source publishes for the arriving leg, such as an airway segment's altitudes.
  var published: [String: Value] = [:]
}
