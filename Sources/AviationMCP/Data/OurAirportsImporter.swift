import Foundation
import MCP
import StreamingCSV

/// Imports the OurAirports community dataset: airports with their runways and frequencies, and
/// navaids. Records follow the shape the airport and navigation tools read from NASR.
enum OurAirportsImporter {
  static let revision = "ourairports-adapter-1"
  /// The CSV files that together make up one OurAirports release.
  static let files = ["airports.csv", "runways.csv", "airport-frequencies.csv", "navaids.csv"]

  private static let chunkSize = 1 << 20

  /// Parses the release in `directory`, which holds each of ``files``.
  static func parse(
    directory: URL, release: String, publishedAt: Date
  ) async throws -> StagedImport {
    let contents = try files.map { try Data(contentsOf: directory.appendingPathComponent($0)) }
    return try await parse(
      Files(
        airports: contents[0], runways: contents[1], frequencies: contents[2],
        navaids: contents[3]),
      release: release, publishedAt: publishedAt)
  }

  static func parse(
    _ files: Files, release: String, publishedAt: Date
  ) async throws -> StagedImport {
    let airportRows = try await rows(files.airports)
    guard !airportRows.isEmpty else {
      throw StorageError.sourceRejected("OurAirports distribution contains no airports.")
    }
    var version = SourceVersion(
      id: UUID(), source: .ourairports, cycle: release, effectiveFrom: publishedAt,
      effectiveUntil: nil, checksum: files.checksum, parserRevision: revision, validated: true)
    let runwaysByAirport = try await group(rows(files.runways)).mapValues {
      $0.compactMap(runway)
    }
    let frequenciesByAirport = try await group(rows(files.frequencies))
    var diagnostics = ImportDiagnostics()
    let airportRecords = diagnostics.recover(airportRows, kind: "airport", identifier: \.label) {
      try airport(
        $0, versionID: version.id, runways: runwaysByAirport[$0["id"] ?? ""] ?? [],
        frequencies: frequenciesByAirport[$0["id"] ?? ""] ?? [])
    }
    let navaidRecords = diagnostics.recover(
      try await rows(files.navaids), kind: "navaid", identifier: \.label
    ) { try navaid($0, versionID: version.id) }
    version.validation = diagnostics.validation
    return StagedImport(versions: [version], records: airportRecords + navaidRecords)
  }

  /// The CSV files that together make up one release.
  struct Files: Sendable {
    let airports: Data
    let runways: Data
    let frequencies: Data
    let navaids: Data

    var checksum: String {
      Normalization.checksum(
        Data([airports, runways, frequencies, navaids].map(Normalization.checksum).joined().utf8))
    }
  }

  /// Rows keyed by the id of the airport they belong to.
  private static func group(_ rows: [OurAirportsRow]) -> [String: [OurAirportsRow]] {
    Dictionary(grouping: rows.filter { $0["airport_ref"] != nil }) { $0["airport_ref"] ?? "" }
  }

  private static func rows(_ data: Data) async throws -> [OurAirportsRow] {
    let chunks = AsyncThrowingStream<Data, any Error> { continuation in
      for start in stride(from: data.startIndex, to: data.endIndex, by: chunkSize) {
        continuation.yield(data[start..<min(start + chunkSize, data.endIndex)])
      }
      continuation.finish()
    }
    var header: [String: Int]?
    var rows: [OurAirportsRow] = []
    for try await row in StreamingCSVReader.stream(from: chunks) {
      let fields = row.stringFields
      guard let header else {
        header = Dictionary(fields.enumerated().map { ($1, $0) }) { first, _ in first }
        continue
      }
      rows.append(OurAirportsRow(fields: fields, header: header))
    }
    return rows
  }

  /// Stores the cross-source identity keys and the ISO country with the record.
  private static func identified(
    _ record: AviationRecord, keys: [String], country: String?
  ) -> AviationRecord {
    var record = record
    record.identityKeys = keys
    record.country = country
    return record
  }
}

// MARK: - Airports

extension OurAirportsImporter {
  private static let closedAirport = "closed"
  private static let openStatus = "O"
  private static let closedStatus = "CI"
  private static let facilityTypes = [
    "heliport": "HELIPORT", "seaplane_base": "SEAPLANE BASE", "balloonport": "BALLOONPORT"
  ]

  static func airport(
    _ row: OurAirportsRow, versionID: UUID, runways: [Value], frequencies: [OurAirportsRow]
  ) throws -> AviationRecord {
    guard let id = row["id"], let identifier = row["ident"], let name = row["name"] else {
      throw StorageError.invalidImport("OurAirports airport lacks an id, ident or name.")
    }
    var record = AviationRecord(
      versionID: versionID, kind: "airport", id: id, identifier: identifier, name: name)
    record.airport = identifier
    record.geometry = try row.point()
    record.elevationMSLFeet = row.number("elevation_ft")
    let type = row["type"] ?? ""
    let communications = OurAirportsCommunications(frequencies)
    let icao = icaoCode(row)
    record.data = [
      "source_record_id": .string(id), "ident": .string(identifier),
      "icao_identifier": icao.map(Value.string),
      "iata_code": row["iata_code"].map(Value.string),
      "local_code": row["local_code"].map(Value.string),
      "gps_code": row["gps_code"].map(Value.string),
      "city": row["municipality"].map(Value.string), "region": row["iso_region"].map(Value.string),
      "public_use": row["scheduled_service"] == "yes" ? true : nil,
      "facility_type": .string(facilityTypes[type] ?? "AIRPORT"),
      "status": .string(type == closedAirport ? closedStatus : openStatus),
      "control_tower": .bool(communications.hasTower),
      "ctaf_frequency": communications.ctaf, "unicom_frequency": communications.unicom,
      "maximum_runway_length_ft": runways.compactMap { $0.objectValue?["length_ft"]?.intValue }
        .max().map(Value.int),
      "runways": .array(runways),
      "frequencies": communications.groups.isEmpty ? nil : .array(communications.groups),
      "website": row["home_link"].map(Value.string),
      "wikipedia": row["wikipedia_link"].map(Value.string)
    ].compactMapValues { $0 }
    return identified(record, keys: airportKeys(row, icao: icao), country: row["iso_country"])
  }

  private static func icaoCode(_ row: OurAirportsRow) -> String? {
    [row["icao_code"], row["gps_code"]].lazy.compactMap { $0?.uppercased() }
      .first { $0.count == 4 && $0.allSatisfy(\.isLetter) }
  }

  private static func airportKeys(_ row: OurAirportsRow, icao: String?) -> [String] {
    var keys = icao.map { ["icao:\($0)"] } ?? []
    if let country = row["iso_country"], let local = row["local_code"] {
      keys.append("lid:\(country):\(local.uppercased())")
    }
    return keys
  }
}

// MARK: - Runways

extension OurAirportsImporter {
  private static let pavedSurfaces = [
    "ASP", "CON", "BIT", "TAR", "PEM", "MAC", "PAV", "CEM", "BRI", "STE", "MET"
  ]
  private static let unpavedSurfaces = [
    "GR", "TURF", "DIRT", "SAND", "CLAY", "SOIL", "EARTH", "GVL", "WAT", "ICE", "SNOW", "MUD",
    "COR", "SOD", "LAT", "DRT", "UNPAVED"
  ]

  /// A runway in the NASR runway shape, or nil for a runway marked closed.
  static func runway(_ row: OurAirportsRow) -> Value? {
    guard row["closed"] != "1" else { return nil }
    let ends = [("le", "he"), ("he", "le")].compactMap { end(row, prefix: $0.0) }
    let identifiers = ends.compactMap { $0.objectValue?["identifier"]?.stringValue }
    return Normalization.object([
      "identifier": .string(identifiers.joined(separator: "/")),
      "length_ft": row.number("length_ft").map { .int(Int($0.rounded())) },
      "width_ft": row.number("width_ft").map { .int(Int($0.rounded())) },
      "paved": paved(row["surface"]).map(Value.bool) ?? .null,
      "surface": row["surface"].map(Value.string),
      "edge_lights": row["lighted"] == "1" ? .string("LIGHTED") : nil,
      "ends": .array(ends)
    ])
  }

  private static func end(_ row: OurAirportsRow, prefix: String) -> Value? {
    guard let identifier = row["\(prefix)_ident"] else { return nil }
    let threshold = try? row.point(
      latitude: "\(prefix)_latitude_deg", longitude: "\(prefix)_longitude_deg")
    return Normalization.object([
      "identifier": .string(identifier), "threshold": threshold,
      "threshold_displacement_ft": row.number("\(prefix)_displaced_threshold_ft").map {
        .int(Int($0.rounded()))
      },
      "threshold_elevation_msl_ft": row.number("\(prefix)_elevation_ft").map(Value.double),
      "heading_true_deg": row.number("\(prefix)_heading_degT").map { .int(Int($0.rounded())) }
    ])
  }

  /// Whether a surface description names a paved surface, nil when it names neither kind.
  private static func paved(_ surface: String?) -> Bool? {
    let tokens = surface?.uppercased().split { !$0.isLetter }.map(String.init) ?? []
    for token in tokens {
      if pavedSurfaces.contains(where: token.hasPrefix) { return true }
      if unpavedSurfaces.contains(where: token.hasPrefix) { return false }
    }
    return nil
  }
}

// MARK: - Frequencies

/// An airport's frequencies in the NASR shape, with the fields derived from their types.
private struct OurAirportsCommunications {
  private static let towerType = "TWR"
  private static let unicomType = "UNIC"
  private static let kilohertzPerMegahertz = 1000.0

  private struct Entry {
    let type: String
    let kilohertz: UInt

    var frequency: Value? { NASRNormalization.frequency(kilohertz: kilohertz) }
  }

  private let entries: [Entry]
  let groups: [Value]

  var hasTower: Bool { entries.contains { $0.type == Self.towerType } }
  var ctaf: Value? { first("CTAF") }
  var unicom: Value? { first(Self.unicomType) }

  init(_ rows: [OurAirportsRow]) {
    var entries: [Entry] = []
    var groups: [Value] = []
    for row in rows {
      guard let type = row["type"]?.uppercased(),
        let kilohertz = row.number("frequency_mhz").flatMap({
          UInt(exactly: ($0 * Self.kilohertzPerMegahertz).rounded())
        })
      else { continue }
      let entry = Entry(type: type, kilohertz: kilohertz)
      let remark = row["description"].flatMap { $0.uppercased() == type ? nil : $0 }
      entries.append(entry)
      groups.append(
        Normalization.object([
          "frequency": entry.frequency, "uses": .array([.string(type)]),
          "remarks": remark.map { .array([.string($0)]) }
        ]))
    }
    self.entries = entries
    self.groups = groups
  }

  private func first(_ type: String) -> Value? {
    entries.first { $0.type == type }?.frequency
  }
}

// MARK: - Navaids

extension OurAirportsImporter {
  private static let navaidTypes = ["VOR-DME": "VOR/DME", "NDB-DME": "NDB/DME"]

  private static func navaidFamily(_ type: String) -> NavaidFamily? {
    if type.contains("VOR") {
      .vor
    } else if type.contains("NDB") {
      .ndb
    } else if type.contains("DME") || type.contains("TACAN") {
      .dme
    } else {
      nil
    }
  }

  static func navaid(_ row: OurAirportsRow, versionID: UUID) throws -> AviationRecord {
    guard let id = row["id"], let identifier = row["ident"], let rawType = row["type"] else {
      throw StorageError.invalidImport("OurAirports navaid lacks an id, ident or type.")
    }
    let type = navaidTypes[rawType.uppercased()] ?? rawType.uppercased()
    var record = AviationRecord(
      versionID: versionID, kind: "navaid", id: id, identifier: identifier,
      name: row["name"] ?? identifier)
    record.geometry = try row.point()
    record.elevationMSLFeet = row.number("elevation_ft")
    record.data = [
      "source_record_id": .string(id), "facility_type": .string(type),
      "frequency": row.number("frequency_khz").flatMap { UInt(exactly: $0.rounded()) }
        .flatMap { NASRNormalization.frequency(kilohertz: $0) },
      "associated_airport": row["associated_airport"].map(Value.string)
    ].compactMapValues { $0 }
    let keys = [IdentityKeys.navaid(navaidFamily(type), country: row["iso_country"], identifier)]
      .compactMap { $0 }
    return identified(record, keys: keys, country: row["iso_country"])
  }
}

// MARK: - Rows

struct OurAirportsRow: Sendable {
  let fields: [String]
  let header: [String: Int]

  /// A description of the row for diagnostics.
  var label: String { self["ident"] ?? self["id"] ?? "" }

  subscript(column: String) -> String? {
    guard let index = header[column], fields.indices.contains(index) else { return nil }
    let value = fields[index].trimmingCharacters(in: .whitespaces)
    return value.isEmpty ? nil : value
  }

  func number(_ column: String) -> Double? { self[column].flatMap(Double.init) }

  func point(
    latitude: String = "latitude_deg", longitude: String = "longitude_deg"
  ) throws -> Value {
    guard let latitude = number(latitude), let longitude = number(longitude),
      (-90...90).contains(latitude), (-180...180).contains(longitude)
    else { throw StorageError.invalidImport("OurAirports record has no valid coordinates.") }
    return Normalization.point(latitude: latitude, longitude: longitude)
  }
}
