import Foundation
import MCP
import SwiftAIXM

/// Normalizes the airports and obstacles of an AIXM 5.1 or OFMX data set into one source version.
enum AIXMImporter {
  static let revision = "aixm-adapter-3/swiftaixm-1.0.0"

  private static let polygonMinimumPositions = 4

  /// One published data set: the cycle it belongs to and the dates it is effective.
  struct Release: Sendable {
    let source: SourceName
    /// The open flightmaps region; empty for sources that are not partitioned.
    var dataset = ""
    let cycle: String
    let effectiveFrom: Date
    let effectiveUntil: Date
  }

  /// Reads the data set at `file`, resolving time-sliced features on the release's first day.
  static func parse(_ file: URL, release: Release) throws -> StagedImport {
    var diagnostics = ImportDiagnostics()
    let dataset = try read(file, effectiveDate: release.effectiveFrom) { error in
      diagnostics.record(error, details: ["phase": "parsing"])
    }
    let countries = AIXMCountries.countries(of: release.source, dataset: release.dataset)
    var version = SourceVersion(
      id: UUID(), source: release.source, dataset: release.dataset, cycle: release.cycle,
      effectiveFrom: release.effectiveFrom, effectiveUntil: release.effectiveUntil,
      checksum: Normalization.checksum(try Data(contentsOf: file, options: .mappedIfSafe)),
      parserRevision: revision, validated: true)
    let fallback = fallbackCountry(of: release, countries: countries)
    let records =
      airportRecords(dataset, version: version.id, fallbackCountry: fallback, &diagnostics)
      + obstacleRecords(dataset, version: version.id, fallbackCountry: fallback, &diagnostics)
    guard !records.isEmpty else {
      throw StorageError.sourceRejected("The \(release.source.rawValue) data set has no records.")
    }
    version.validation = diagnostics.validation.merging(
      metadata(release, format: dataset.format, countries: countries)
    ) { _, new in new }
    return StagedImport(versions: [version], records: records)
  }

  /// The country of records that name none: the sole country of a national publication. An open
  /// flightmaps region reaches past its country's borders, so its records are placed only by
  /// their ICAO indicator.
  private static func fallbackCountry(of release: Release, countries: [String]) -> String? {
    release.source == .ofm || countries.count != 1 ? nil : countries.first
  }

  private static func read(
    _ file: URL, effectiveDate: Date, report: (any Error) -> Void
  ) throws -> AIXMDataset {
    do {
      return try withoutActuallyEscaping(report) {
        try AIXMDataset(url: file, effectiveDate: effectiveDate, errorCallback: $0)
      }
    } catch {
      throw StorageError.sourceRejected(error.localizedDescription)
    }
  }

  private static func metadata(
    _ release: Release, format: AIXMDataset.Format, countries: [String]
  ) -> [String: Value] {
    NASRNormalization.fields([
      "format": .string(format.rawValue), "countries": .array(countries.map(Value.string)),
      "terms": [
        "license": .string(release.source.license),
        "attribution": .string(release.source.attribution)
      ]
    ])
  }
}

extension AIXMImporter {
  private static func airportRecords(
    _ dataset: AIXMDataset, version: UUID, fallbackCountry: String?,
    _ diagnostics: inout ImportDiagnostics
  ) -> [AviationRecord] {
    diagnostics.recover(dataset.airports, kind: "airport", identifier: \.id) { airport in
      let country = AIXMCountries.country(
        icao: airport.ICAOIdentifier, fallback: fallbackCountry)
      return airportRecord(airport, version: version, country: country)
    }
  }

  private static func airportRecord(
    _ airport: SwiftAIXM.Airport, version: UUID, country: String?
  ) -> AviationRecord {
    var record = AviationRecord(
      versionID: version, kind: "airport", id: airport.id,
      identifier: airport.ICAOIdentifier ?? airport.designator, name: airport.name)
    record.airport = record.identifier
    record.geometry = airport.referencePoint.map(point)
    record.elevationMSLFeet = airport.referencePoint?.elevation.map(feet)
    record.data = NASRNormalization.fields([
      "source_record_id": .string(airport.id), "local_identifier": .string(airport.designator),
      "icao_identifier": airport.ICAOIdentifier.map(Value.string),
      "iata_code": airport.IATAIdentifier.map(Value.string),
      "city": airport.city.map(Value.string),
      "facility_type": airport.type.map { .string($0.rawValue) },
      "magnetic_variation_deg": airport.magneticVariation.map(degrees),
      "maximum_runway_length_ft": airport.runways.compactMap(\.length).map(feet).max()
        .map { .int(Int($0.rounded())) },
      "runways": .array(airport.runways.map(runway))
    ])
    assignIdentity(&record, keys: airportKeys(airport, country: country), country: country)
    return record
  }

  /// Keys an airport is matched across sources by: its ICAO indicator, or its local designator
  /// within a known country. IATA codes are aliases and never identify an airport.
  static func airportKeys(_ airport: SwiftAIXM.Airport, country: String?) -> [String] {
    if let icao = airport.ICAOIdentifier { return ["icao:\(icao.uppercased())"] }
    return country.map { ["lid:\($0):\(airport.designator.uppercased())"] } ?? []
  }

  /// Stores a record's cross-source identity keys and ISO 3166 country.
  private static func assignIdentity(
    _ record: inout AviationRecord, keys: [String], country: String?
  ) {
    record.identityKeys = keys
    record.country = country
  }

  private static func runway(_ runway: SwiftAIXM.Runway) -> Value {
    Normalization.object([
      "identifier": .string(runway.designator),
      "length_ft": distance(runway.length), "width_ft": distance(runway.width),
      "fixed_wing": .bool(runway.isFixedWing),
      "surface": runway.composition.map { .string($0.rawValue) },
      "ends": .array(runway.directions.map(end))
    ])
  }

  private static func end(_ direction: RunwayDirection) -> Value {
    let distances = direction.declaredDistances
    return Normalization.object([
      "identifier": .string(direction.designator),
      "threshold": direction.threshold.map(point),
      "displaced_threshold": direction.displacedThreshold.map(point),
      "departure_end": direction.end.map(point),
      "threshold_elevation_msl_ft": direction.threshold?.elevation.map { .double(feet($0)) },
      "heading_true_deg": direction.trueBearing.map(degrees),
      "heading_magnetic_deg": direction.magneticBearing.map(degrees),
      "tora_ft": distance(distances.TORA), "toda_ft": distance(distances.TODA),
      "asda_ft": distance(distances.ASDA), "lda_ft": distance(distances.LDA),
      "threshold_displacement_ft": distance(distances.thresholdDisplacement)
    ])
  }

  private static func distance(_ length: Measurement<UnitLength>?) -> Value? {
    length.map { .int(Int(feet($0).rounded())) }
  }

  private static func feet(_ length: Measurement<UnitLength>) -> Double {
    length.converted(to: .feet).value
  }

  private static func degrees(_ angle: Measurement<UnitAngle>) -> Value {
    .double(angle.converted(to: .degrees).value)
  }

  private static func point(_ location: SwiftAIXM.Location) -> Value {
    Normalization.point(latitude: location.latitudeDeg, longitude: location.longitudeDeg)
  }
}

extension AIXMImporter {
  private static func obstacleRecords(
    _ dataset: AIXMDataset, version: UUID, fallbackCountry: String?,
    _ diagnostics: inout ImportDiagnostics
  ) -> [AviationRecord] {
    diagnostics.recover(dataset.obstacles, kind: "obstacle", identifier: \.id) { obstacle in
      try obstacleRecord(obstacle, version: version, country: fallbackCountry)
    }
  }

  private static func obstacleRecord(
    _ obstacle: SwiftAIXM.Obstacle, version: UUID, country: String?
  ) throws -> AviationRecord {
    guard let geometry = geometry(of: obstacle.parts) else {
      throw StorageError.invalidImport("Obstacle \(obstacle.id) has no position.")
    }
    let type = obstacle.type.map {
      $0.rawValue.replacingOccurrences(of: "_", with: " ").lowercased()
    }
    var record = AviationRecord(
      versionID: version, kind: "obstacle", id: obstacle.id,
      identifier: obstacle.name ?? obstacle.id,
      name: [type, obstacle.name].compactMap(\.self).joined(separator: " – "))
    record.geometry = geometry
    record.elevationMSLFeet = obstacle.parts.compactMap(\.topElevation).map(feet).max()
    record.heightAGLFeet = obstacle.parts.compactMap(\.height).map(feet).max()
    record.data = NASRNormalization.fields([
      "source_record_id": .string(obstacle.id),
      "obstacle_type": obstacle.type.map { .string($0.rawValue) },
      "lighted": obstacle.isLighted.map(Value.bool), "parts": .int(obstacle.parts.count)
    ])
    assignIdentity(&record, keys: [], country: country)
    return record
  }

  private static func geometry(of parts: [ObstaclePart]) -> Value? {
    let geometries = parts.compactMap { geoJSON($0.geometry) }
    guard geometries.count > 1 else { return geometries.first }
    return .object(["type": "GeometryCollection", "geometries": .array(geometries)])
  }

  private static func geoJSON(_ geometry: ObstacleGeometry) -> Value? {
    switch geometry {
    case .point(let location): point(location)
    case .line(let locations): lineString(locations)
    case .surface(let locations): polygon(locations)
    }
  }

  private static func lineString(_ locations: [SwiftAIXM.Location]) -> Value? {
    guard locations.count >= 2 else { return locations.first.map(point) }
    return .object(["type": "LineString", "coordinates": positions(locations)])
  }

  private static func polygon(_ locations: [SwiftAIXM.Location]) -> Value? {
    guard let first = locations.first else { return nil }
    let closed = locations.last == first ? locations : locations + [first]
    guard closed.count >= polygonMinimumPositions else { return lineString(locations) }
    return .object(["type": "Polygon", "coordinates": .array([positions(closed)])])
  }

  private static func positions(_ locations: [SwiftAIXM.Location]) -> Value {
    .array(locations.map { .array([.double($0.longitudeDeg), .double($0.latitudeDeg)]) })
  }
}
