import Foundation
import MCP
import SQLKit

struct SpatialContext {
  private static let feetPerNauticalMile = 6_076.115
  private static let departureHalfWidthNM = 500 / feetPerNauticalMile
  private static let departureSplayDeg = 15.0

  /// The reference distances, bearings and nearest ordering are measured from.
  var geometry: Value?
  /// The area searched instead of a radius around `geometry`.
  var area: Value?
  var warnings: [String] = []
  var candidates: [Value] = []
  /// The versions the reference was taken from.
  var versions: [RankedVersion] = []

  /// Whether the query is limited to a place: a reference or an area.
  var isSpatial: Bool { geometry != nil || area != nil }

  /// Whether the reference is a single position, so bearings toward records are meaningful.
  var hasPointReference: Bool { geometry?.objectValue?["type"] == "Point" }

  static func resolve(
    _ arguments: ToolArguments, on sql: any SQLDatabase, snapshot: SourceSnapshot
  ) async throws -> Self {
    let coordinate = try arguments.coordinate()
    let runway = try arguments.string("runway")
    guard try arguments.string("airport") == nil || runway != nil else {
      throw MCPError.invalidParams("An airport obstacle context requires a runway departure end")
    }
    let procedure = try arguments.string("procedure_id")
    let route = arguments.values["route"]
    guard
      [coordinate != nil, runway != nil, procedure != nil, route != nil].filter({ $0 }).count <= 1
    else {
      throw MCPError.invalidParams(
        "Choose one spatial context: coordinates, runway, route or procedure_id")
    }
    if let coordinate {
      return Self(
        geometry: Normalization.point(
          latitude: coordinate.latitude, longitude: coordinate.longitude))
    }
    if route != nil { return Self(geometry: try routeGeometry(from: arguments)) }
    if let runway {
      return try await departure(runway, arguments: arguments, on: sql, snapshot: snapshot)
    }
    if let procedure { return try await procedureGeometry(procedure, on: sql, snapshot: snapshot) }
    return Self()
  }

  private static func departure(
    _ runway: String, arguments: ToolArguments, on sql: any SQLDatabase, snapshot: SourceSnapshot
  ) async throws -> Self {
    let airport = try arguments.string("airport", required: true)?.uppercased() ?? ""
    let rows = try await AirportCodes.records(
      matching: airport,
      columns: "id, identifier, name, data::text AS payload", limit: 200, on: sql,
      snapshot: snapshot)
    guard !rows.isEmpty else {
      throw StorageError.invalidImport("The requested airport was not found.")
    }
    if rows.count > 1 {
      return Self(
        warnings: ["The airport identifier is ambiguous; select a candidate."],
        candidates: try rows.map {
          .object([
            "id": .string(try $0.decode(column: "id", as: String.self)),
            "identifier": .string(try $0.decode(column: "identifier", as: String.self)),
            "name": .string(try $0.decode(column: "name", as: String.self))
          ])
        })
    }
    let versions = [try rows[0].decode(column: "version_id", as: UUID.self)].compactMap(
      snapshot.rankedVersion)
    let data = try payload(rows[0])
    let ends =
      data["runways"]?.arrayValue?.flatMap { $0.objectValue?["ends"]?.arrayValue ?? [] } ?? []
    guard
      let end = ends.first(where: {
        $0.objectValue?["identifier"]?.stringValue.map(RunwayName.canonical)
          == RunwayName.canonical(runway)
      })?.objectValue,
      let geometry = end["departure_end"], geometry != .null
    else {
      throw StorageError.invalidImport(
        "The requested runway departure end has no published position.")
    }
    var context: Self
    switch try arguments.string("departure_area") ?? "sector" {
    case "circle": context = Self(geometry: geometry)
    case "sector":
      context = try departureSector(from: end, departureEnd: geometry, arguments: arguments)
    default: throw MCPError.invalidParams("departure_area must be sector or circle")
    }
    context.versions = versions
    context.warnings += snapshot.notices(for: versions.map(\.version))
    return context
  }

  private static func departureSector(
    from end: [String: Value], departureEnd: Value, arguments: ToolArguments
  ) throws -> Self {
    guard let departure = point(departureEnd), let course = departureCourse(end, to: departure)
    else {
      throw StorageError.invalidImport(
        "The runway has no published threshold or heading to orient a departure sector; "
          + "request departure_area circle.")
    }
    let length =
      try arguments.number(
        "radius_nm", default: 5, range: 0.01...PeriodicQueries.obstacleRadiusLimitNM) ?? 5
    let farHalfWidth = departureHalfWidthNM + length * tan(departureSplayDeg * .pi / 180)
    let farCenter = Geodesy.destination(from: departure, courseDeg: course, distanceNM: length)
    let corners = [
      (departure, departureHalfWidthNM, -90.0), (farCenter, farHalfWidth, -90),
      (farCenter, farHalfWidth, 90), (departure, departureHalfWidthNM, 90)
    ].map { center, halfWidth, offset in
      Geodesy.destination(from: center, courseDeg: course + offset, distanceNM: halfWidth)
    }
    return Self(
      geometry: departureEnd, area: AirspacePolygon.geometry(rings: [corners]),
      warnings: [
        "Obstacles are searched in a departure sector beginning 500 ft either side of the "
          + "departure end and splaying 15° each side along the runway course for radius_nm; "
          + "it does not assess TERPS obstacle clearance surfaces."
      ])
  }

  private static func departureCourse(_ end: [String: Value], to departure: GeoPoint) -> Double? {
    if let threshold = end["threshold"].flatMap(point), threshold != departure {
      return Geodesy.initialCourse(from: threshold, to: departure)
    }
    return end["heading_true_deg"].flatMap { $0.doubleValue ?? $0.intValue.map(Double.init) }
  }

  private static func point(_ value: Value) -> GeoPoint? {
    guard let coordinates = value.objectValue?["coordinates"]?.arrayValue, coordinates.count == 2,
      let longitude = coordinates[0].doubleValue ?? coordinates[0].intValue.map(Double.init),
      let latitude = coordinates[1].doubleValue ?? coordinates[1].intValue.map(Double.init)
    else { return nil }
    return GeoPoint(latitude: latitude, longitude: longitude)
  }

  private static func procedureGeometry(
    _ identifier: String, on sql: any SQLDatabase, snapshot: SourceSnapshot
  ) async throws -> Self {
    let version = try snapshot.requireBest(.cifp)
    guard
      let row = try await sql.raw(
        """
        SELECT data::text AS payload, ST_AsGeoJSON(geometry)::text AS geometry FROM aviation_records
        WHERE version_id = \(bind: version.id) AND kind = 'procedure' AND id = \(bind: identifier)
        """
      ).first(), let geometry = try row.decode(column: "geometry", as: String?.self)
    else {
      throw StorageError.invalidImport(
        "The procedure has no determinable geometry; select its exact id from find_procedures.")
    }
    let data = try payload(row)
    var warnings = [
      "Obstacle search covers determinable procedure segments only; "
        + "it does not assess obstacle clearance or chart minima."
    ]
    if let gaps = data["geometry_gaps"]?.arrayValue, !gaps.isEmpty {
      warnings.append(
        "\(gaps.count) unresolved procedure legs are excluded; consult the procedure geometry_gaps."
      )
    }
    warnings.append(
      "Missed approach legs require a separate analysis and are excluded from this search.")
    return Self(
      geometry: try JSONDecoder().decode(Value.self, from: Data(geometry.utf8)),
      warnings: warnings + snapshot.notices(for: [version]),
      versions: [snapshot.best(.cifp)].compactMap(\.self))
  }

  private static func routeGeometry(from arguments: ToolArguments) throws -> Value {
    let coordinates = try arguments.coordinatePairs("route", count: 2...200)
    return .object(["type": "LineString", "coordinates": .array(coordinates)])
  }

  private static func payload(_ row: any SQLRow) throws -> [String: Value] {
    try JSONDecoder().decode(
      [String: Value].self, from: Data(row.decode(column: "payload", as: String.self).utf8))
  }
}

enum RunwayName {
  static func matches(_ published: String, requested: String) -> Bool {
    let published = canonical(published)
    let requested = canonical(requested)
    if published == "ALL" || published == requested { return true }
    return published.hasSuffix("B") && ["L", "C", "R"].contains(String(requested.suffix(1)))
      && published.dropLast() == requested.dropLast()
  }

  static func canonical(_ value: String) -> String {
    var value = value.uppercased()
    if value.hasPrefix("RW") { value.removeFirst(2) }
    if value.first?.isNumber == true, value.prefix(2).last?.isNumber != true { value = "0" + value }
    if value.count == 1, value.first?.isNumber == true { value = "0" + value }
    return value
  }
}
