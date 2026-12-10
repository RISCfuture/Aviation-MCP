import Foundation
import MCP
import SwiftOpenAIP

/// Maps OpenAIP records onto the common record shape the NASR, CIFP and DOF importers use.
enum OpenAIPRecords {
  private static let vorKinds: Set<NavaidType> = [
    .VOR, .VOR_DME, .VORTAC, .DVOR, .DVOR_DME, .DVORTAC
  ]

  // MARK: Airports

  /// The identifier airports are looked up by: ICAO, else the national code, else IATA.
  static func airportIdentifier(_ airport: Airport) -> String {
    airport.ICAOCode ?? airport.alternateIdentifier ?? airport.IATACode ?? airport.id
  }

  static func airport(_ airport: Airport, versionID: UUID) -> AviationRecord {
    let identifier = airportIdentifier(airport)
    var record = AviationRecord(
      versionID: versionID, kind: "airport", id: airport.id, identifier: identifier,
      name: airport.name)
    record.airport = identifier
    record.geometry = point(airport.location)
    record.elevationMSLFeet = feet(airport.location.elevation)
    record.country = country(airport.countries)
    record.identityKeys = airportKeys(airport)
    record.data = NASRNormalization.fields([
      "source_record_id": .string(airport.id),
      "icao_identifier": airport.ICAOCode.map(Value.string),
      "iata_code": airport.IATACode.map(Value.string),
      "alternate_identifier": airport.alternateIdentifier.map(Value.string),
      "facility_type": airport.type.map(label),
      "public_use": .bool(!airport.isPrivate), "requires_ppr": .bool(airport.requiresPPR),
      "traffic_types": .array(airport.trafficTypes.map(label).sorted(by: orderedText)),
      "magnetic_declination_deg": airport.magneticDeclination.map {
        .double($0.converted(to: .degrees).value)
      },
      "maximum_runway_length_ft": OpenAIPRunways.maximumLength(airport.runways),
      "frequencies": airport.frequencies.isEmpty
        ? nil : .array(airport.frequencies.map(frequency)),
      "runways": .array(OpenAIPRunways.values(airport.runways)),
      "contact": airport.contact.map(Value.string),
      "remarks": airport.remarks.map(Value.string),
      "source_updated_at": airport.updatedAt.map { .string($0.ISO8601Format()) }
    ])
    return record
  }

  private static func airportKeys(_ airport: Airport) -> [String] {
    var keys = airport.ICAOCode.map { ["icao:\($0)"] } ?? []
    if let region = country(airport.countries), let alternate = airport.alternateIdentifier {
      keys.append("lid:\(region):\(alternate)")
    }
    return keys
  }

  private static func frequency(_ frequency: Airport.Frequency) -> Value {
    Normalization.object([
      "facility": frequency.name.map(Value.string),
      "frequency": hertz(frequency.frequency),
      "uses": frequency.type.map { .array([label($0)]) },
      "primary": .bool(frequency.isPrimary),
      "remarks": frequency.remarks.map(Value.string)
    ])
  }

  // MARK: Airspaces

  static func airspace(_ airspace: Airspace, versionID: UUID) -> AviationRecord {
    var record = AviationRecord(
      versionID: versionID, kind: "airspace", id: airspace.id, identifier: airspace.name,
      name: airspace.name)
    record.geometry = polygon(airspace.boundary)
    record.country = country(airspace.countries)
    record.data = NASRNormalization.fields([
      "source_record_id": .string(airspace.id),
      "airspace_type": airspace.type.map(label),
      "icao_class": airspace.ICAOClass.map(label),
      "activity": airspace.activity.map(label),
      "lower_limit": airspace.lowerLimit.map(limit),
      "upper_limit": airspace.upperLimit.map(limit),
      "lower_limit_minimum": airspace.lowerLimitMinimum.map(limit),
      "upper_limit_maximum": airspace.upperLimitMaximum.map(limit),
      "frequencies": airspace.frequencies.isEmpty
        ? nil
        : .array(
          airspace.frequencies.map {
            Normalization.object([
              "facility": $0.name.map(Value.string), "frequency": hertz($0.value),
              "primary": .bool($0.isPrimary), "remarks": $0.remarks.map(Value.string)
            ])
          }),
      "activated_on_demand": airspace.activatedOnDemand ? .bool(true) : nil,
      "activated_on_request": airspace.activatedOnRequest ? .bool(true) : nil,
      "activated_by_notam": airspace.activatedByNOTAM ? .bool(true) : nil,
      "active_from": airspace.activeFrom.map { .string($0.ISO8601Format()) },
      "active_until": airspace.activeUntil.map { .string($0.ISO8601Format()) },
      "remarks": airspace.remarks.map(Value.string),
      "geometry_status": "polygon",
      "source_updated_at": airspace.updatedAt.map { .string($0.ISO8601Format()) }
    ])
    return record
  }

  /// A vertical limit in the altitude objects CIFP and NASR airspace use.
  static func limit(_ limit: VerticalLimit) -> Value {
    switch limit {
    case .ground: .object(["reference": "ground"])
    case .height(let height): altitude(height, datum: "AGL")
    case .altitude(let altitude): Self.altitude(altitude, datum: "MSL")
    case .flightLevel(let level):
      .object(["value": .int(Int(level)), "unit": "flight_level", "datum": "standard_pressure"])
    }
  }

  static func altitude(_ length: Measurement<UnitLength>, datum: String) -> Value {
    .object([
      "value": .int(Int(length.converted(to: .feet).value.rounded())), "unit": "ft",
      "datum": .string(datum)
    ])
  }

  private static func polygon(_ boundary: Polygon) -> Value? {
    let rings = [boundary.outerRing] + boundary.holes
    guard boundary.outerRing.count >= 4 else { return nil }
    return .object([
      "type": "Polygon",
      "coordinates": .array(
        rings.map { ring in
          .array(ring.map { .array([.double($0.longitudeDeg), .double($0.latitudeDeg)]) })
        })
    ])
  }

  // MARK: Navaids

  static func navaid(_ navaid: Navaid, versionID: UUID) -> AviationRecord {
    let identifier = navaid.identifier ?? navaid.name
    var record = AviationRecord(
      versionID: versionID, kind: "navaid", id: navaid.id, identifier: identifier,
      name: navaid.name)
    record.geometry = point(navaid.location)
    record.elevationMSLFeet = feet(navaid.location.elevation)
    record.country = country(navaid.countries)
    record.identityKeys = navaidKeys(navaid)
    record.data = NASRNormalization.fields([
      "source_record_id": .string(navaid.id),
      "facility_type": navaid.type.map(label),
      "frequency": navaid.frequency.flatMap(hertz),
      "channel": navaid.channel.map { .string("\($0.number)\($0.band)") },
      "range_nm": navaid.range.map { .double($0.converted(to: .nauticalMiles).value) },
      "magnetic_declination_deg": navaid.magneticDeclination.map {
        .double($0.converted(to: .degrees).value)
      },
      "remarks": navaid.remarks.map(Value.string),
      "source_updated_at": navaid.updatedAt.map { .string($0.ISO8601Format()) }
    ])
    return record
  }

  /// `navaid:VOR:US:SFO`, where every VOR variant counts as a VOR and a TACAN as a DME.
  private static func navaidKeys(_ navaid: Navaid) -> [String] {
    [
      IdentityKeys.navaid(
        navaid.type.flatMap(family), country: country(navaid.countries), navaid.identifier)
    ].compactMap(\.self)
  }

  private static func family(_ type: NavaidType) -> NavaidFamily? {
    switch type {
    case .NDB: .ndb
    case .DME, .TACAN: .dme
    default: vorKinds.contains(type) ? .vor : nil
    }
  }

  // MARK: Reporting points and obstacles

  static func reportingPoint(
    _ point: ReportingPoint, airports: [String: String], versionID: UUID
  ) -> AviationRecord {
    var record = AviationRecord(
      versionID: versionID, kind: "reporting_point", id: point.id, identifier: point.name,
      name: point.name)
    record.geometry = Self.point(point.location)
    record.country = country(point.countries)
    let served = point.airportIDs.compactMap { airports[$0] }
    record.airport = served.first
    record.data = NASRNormalization.fields([
      "source_record_id": .string(point.id),
      "compulsory": point.isCompulsory.map(Value.bool),
      "airports": served.isEmpty ? nil : .array(served.map(Value.string)),
      "remarks": point.remarks.map(Value.string),
      "source_updated_at": point.updatedAt.map { .string($0.ISO8601Format()) }
    ])
    if let region = country(point.countries) {
      record.identityKeys = ["reporting_point:\(region):\(point.name.uppercased())"]
    }
    return record
  }

  static func obstacle(_ obstacle: Obstacle, versionID: UUID) -> AviationRecord {
    var record = AviationRecord(
      versionID: versionID, kind: "obstacle", id: obstacle.id, identifier: obstacle.id,
      name: obstacle.name)
    let base = feet(obstacle.location.elevation)
    let height = feet(obstacle.height)
    record.geometry = point(obstacle.location)
    record.heightAGLFeet = height
    if let base, let height { record.elevationMSLFeet = base + height }
    record.country = country(obstacle.countries)
    record.data = NASRNormalization.fields([
      "source_record_id": .string(obstacle.id),
      "obstacle_type": obstacle.type.map(label),
      "base_elevation_msl_ft": base.map(Value.double),
      "osm_id": obstacle.OSMID.map { .string(String($0)) },
      "source_updated_at": obstacle.updatedAt.map { .string($0.ISO8601Format()) }
    ])
    return record
  }

  // MARK: Values

  static func point(_ location: Location) -> Value {
    Normalization.point(latitude: location.latitudeDeg, longitude: location.longitudeDeg)
  }

  static func wholeFeet(_ length: Measurement<UnitLength>?) -> Value? {
    feet(length).map { .int(Int($0.rounded())) }
  }

  static func feet(_ length: Measurement<UnitLength>?) -> Double? {
    length.map { $0.converted(to: .feet).value }
  }

  /// A radio frequency in the unit charted for its band.
  static func hertz(_ frequency: Measurement<UnitFrequency>) -> Value? {
    UInt(exactly: frequency.converted(to: .hertz).value.rounded()).flatMap {
      NASRNormalization.frequency(hertz: $0)
    }
  }

  /// The ISO region of a record's first country.
  private static func country(_ regions: [Locale.Region]) -> String? {
    regions.first?.identifier
  }

  static func label(_ value: some Any) -> Value { .string(String(describing: value)) }

  static func orderedText(_ left: Value, _ right: Value) -> Bool {
    (left.stringValue ?? "") < (right.stringValue ?? "")
  }
}
