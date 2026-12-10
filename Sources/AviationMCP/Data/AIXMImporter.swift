import Foundation
import MCP
import SwiftAIXM

/// Normalizes the airports, navigation aids, designated points, airspace and obstacles of an AIXM
/// 5.1 or OFMX data set into one source version.
enum AIXMImporter {
  static let revision = "aixm-adapter-5/swiftaixm-1.1.0"

  private static let polygonMinimumPositions = 4

  /// One published data set: the AIRAC cycle it belongs to, which dates it unless the data set
  /// states its own effective period.
  struct Release: Sendable {
    let source: SourceName
    /// The open flightmaps region; empty for sources that are not partitioned.
    var dataset = ""
    let cycle: AIRACCycle
  }

  /// What the records of one data set are normalized against.
  struct Context {
    let version: UUID
    let fallbackCountry: String?
    /// The ISO 3166 countries the release's source covers.
    let countries: [String]
    /// The identifier of each airport, by feature id.
    let airports: [String: String]
    /// The designator of each runway direction, by feature id.
    let runwayEnds: [String: String]
  }

  /// Reads the data set at `file`, resolving time-sliced features on the cycle's effective date.
  static func parse(_ file: URL, release: Release) throws -> StagedImport {
    var diagnostics = ImportDiagnostics()
    let dataset = try read(file, cycle: release.cycle) { error in
      diagnostics.record(error, details: ["phase": "parsing"])
    }
    guard let effectiveFrom = dataset.effectiveFrom, let effectiveUntil = dataset.effectiveUntil
    else { throw StorageError.sourceRejected("The data set has no effective period.") }
    let countries = try countries(of: release)
    var version = SourceVersion(
      id: UUID(), source: release.source, dataset: release.dataset,
      cycle: release.cycle.identifier, effectiveFrom: effectiveFrom, effectiveUntil: effectiveUntil,
      checksum: Normalization.checksum(try Data(contentsOf: file, options: .mappedIfSafe)),
      parserRevision: revision, validated: true)
    let context = Context(
      version: version.id, fallbackCountry: fallbackCountry(of: release, countries: countries),
      countries: countries,
      airports: Dictionary(
        dataset.airports.map { ($0.id, $0.ICAOIdentifier ?? $0.designator) },
        uniquingKeysWith: { first, _ in first }),
      runwayEnds: Dictionary(
        dataset.airports.flatMap(\.runways).flatMap(\.directions).map { ($0.id, $0.designator) },
        uniquingKeysWith: { first, _ in first }))
    let records = firstOfEachFeature(
      airportRecords(dataset, context, &diagnostics)
        + navaidRecords(dataset, context, &diagnostics)
        + designatedPointRecords(dataset, context, &diagnostics)
        + airspaceRecords(dataset, context, &diagnostics)
        + obstacleRecords(dataset, context, &diagnostics))
    guard !records.isEmpty else {
      throw StorageError.sourceRejected("The \(release.source.rawValue) data set has no records.")
    }
    version.validation = diagnostics.validation.merging(
      metadata(release, format: dataset.format, countries: countries)
    ) { _, new in new }
    return StagedImport(versions: [version], records: records)
  }

  /// The records with a repeated feature, which a data set may list more than once, kept once.
  private static func firstOfEachFeature(_ records: [AviationRecord]) -> [AviationRecord] {
    var seen = Set<[String]>()
    return records.filter { seen.insert([$0.kind, $0.id]).inserted }
  }

  /// The ISO 3166 countries the release's source covers.
  private static func countries(of release: Release) throws -> [String] {
    guard let source = AIXMSource(release.source, dataset: release.dataset) else {
      throw StorageError.sourceRejected("\(release.source.rawValue) is not an AIXM source.")
    }
    return source.countries.map(\.identifier)
  }

  /// The country of records that name none: the sole country of a national publication. An open
  /// flightmaps region reaches past its country's borders, so its records are placed only by
  /// their ICAO indicator.
  private static func fallbackCountry(of release: Release, countries: [String]) -> String? {
    release.source == .ofm || countries.count != 1 ? nil : countries.first
  }

  private static func read(
    _ file: URL, cycle: AIRACCycle, report: (any Error) -> Void
  ) throws -> AIXMDataset {
    do {
      return try withoutActuallyEscaping(report) {
        try AIXMDataset(
          url: file, cycle: cycle, effectiveDate: cycle.effectiveDate, errorCallback: $0)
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
    _ dataset: AIXMDataset, _ context: Context, _ diagnostics: inout ImportDiagnostics
  ) -> [AviationRecord] {
    diagnostics.recover(dataset.airports, kind: "airport", identifier: \.id) { airport in
      let country =
        airport.country?.identifier
        ?? AIXMCountries.country(icao: airport.ICAOIdentifier, fallback: context.fallbackCountry)
      return airportRecord(airport, version: context.version, country: country)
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
      "runways": .array(airport.runways.map(runway)),
      "frequencies": airport.radioServices.isEmpty
        ? nil : .array(airport.radioServices.flatMap(frequencies))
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

  /// One frequency entry for each channel of a radio service.
  private static func frequencies(_ service: RadioService) -> [Value] {
    service.channels.map { channel in
      Normalization.object([
        "facility": (channel.callSign ?? service.callSign).map(Value.string),
        "frequency": OpenAIPRecords.hertz(channel.frequency),
        "reception_frequency": channel.receptionFrequency.flatMap(OpenAIPRecords.hertz),
        "uses": service.type.map { .array([.string($0.rawValue)]) }
      ])
    }
  }

  /// Stores a record's cross-source identity keys and ISO 3166 country.
  static func assignIdentity(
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

  static func feet(_ length: Measurement<UnitLength>) -> Double {
    length.converted(to: .feet).value
  }

  static func degrees(_ angle: Measurement<UnitAngle>) -> Value {
    .double(angle.converted(to: .degrees).value)
  }

  static func point(_ location: SwiftAIXM.Location) -> Value {
    Normalization.point(latitude: location.latitudeDeg, longitude: location.longitudeDeg)
  }
}

extension AIXMImporter {
  private static func obstacleRecords(
    _ dataset: AIXMDataset, _ context: Context, _ diagnostics: inout ImportDiagnostics
  ) -> [AviationRecord] {
    diagnostics.recover(dataset.obstacles, kind: "obstacle", identifier: \.id) { obstacle in
      try obstacleRecord(obstacle, version: context.version, country: context.fallbackCountry)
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
    guard !locations.isEmpty else { return nil }
    guard let ring = closedRing(locations) else { return lineString(locations) }
    return .object(["type": "Polygon", "coordinates": .array([ring])])
  }

  /// The GeoJSON positions of a ring closed on its first position, or `nil` when it has too few
  /// positions to enclose an area.
  static func closedRing(_ locations: [SwiftAIXM.Location]) -> Value? {
    guard let first = locations.first else { return nil }
    let closed = locations.last == first ? locations : locations + [first]
    return closed.count >= polygonMinimumPositions ? positions(closed) : nil
  }

  private static func positions(_ locations: [SwiftAIXM.Location]) -> Value {
    .array(locations.map { .array([.double($0.longitudeDeg), .double($0.latitudeDeg)]) })
  }
}
