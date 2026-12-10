import Foundation
import MCP
import SwiftAIXM

/// Navigation aids and designated points, mapped onto the navaid, ils, fix and reporting point
/// records the other sources produce.
extension AIXMImporter {
  static func navaidRecords(
    _ dataset: AIXMDataset, _ context: Context, _ diagnostics: inout ImportDiagnostics
  ) -> [AviationRecord] {
    diagnostics.recover(dataset.navaids, kind: "navaid", identifier: \.id) { navaid in
      navaid.type.isLocalizer ? localizer(navaid, context) : radioNavaid(navaid, context)
    }
  }

  static func designatedPointRecords(
    _ dataset: AIXMDataset, _ context: Context, _ diagnostics: inout ImportDiagnostics
  ) -> [AviationRecord] {
    diagnostics.recover(dataset.designatedPoints, kind: "fix", identifier: \.id) { point in
      isReportingPoint(point) ? reportingPoint(point, context) : fix(point, context)
    }
  }

  private static func radioNavaid(
    _ navaid: SwiftAIXM.Navaid, _ context: Context
  ) -> AviationRecord {
    var record = AviationRecord(
      versionID: context.version, kind: "navaid", id: navaid.id, identifier: navaid.identifier,
      name: navaid.name ?? navaid.identifier)
    let country = navaid.country?.identifier ?? context.fallbackCountry
    record.geometry = point(navaid.location)
    record.elevationMSLFeet = navaid.location.elevation.map(feet)
    record.airport = navaid.airportID.flatMap { context.airports[$0] }
    record.data = NASRNormalization.fields([
      "source_record_id": .string(navaid.id), "facility_type": .string(navaid.type.rawValue),
      "frequency": navaid.frequency.flatMap(OpenAIPRecords.hertz),
      "channel": navaid.DMEChannel.map { .string($0.description) },
      "magnetic_variation_deg": navaid.magneticVariation.map(degrees),
      "airport": record.airport.map(Value.string)
    ])
    let keyCountries = country.map { [$0] } ?? context.countries
    let keys = family(navaid.type).map { family in
      keyCountries.compactMap { IdentityKeys.navaid(family, country: $0, navaid.identifier) }
    }
    assignIdentity(&record, keys: keys ?? [], country: country)
    return record
  }

  /// An ILS or localizer, in the shape of an ILS facility of the FAA's data.
  private static func localizer(_ navaid: SwiftAIXM.Navaid, _ context: Context) -> AviationRecord {
    var record = AviationRecord(
      versionID: context.version, kind: "ils", id: navaid.id, identifier: navaid.identifier,
      name: navaid.name ?? navaid.identifier)
    record.geometry = point(navaid.location)
    record.elevationMSLFeet = navaid.location.elevation.map(feet)
    record.airport = navaid.airportID.flatMap { context.airports[$0] }
    record.data = NASRNormalization.fields([
      "source_record_id": .string(navaid.id), "airport": record.airport.map(Value.string),
      "runway": navaid.runwayDirectionID.flatMap { context.runwayEnds[$0] }.map(Value.string),
      "system_type": .string(navaid.type.rawValue),
      "localizer_frequency": navaid.frequency.flatMap(OpenAIPRecords.hertz),
      "localizer_course_deg": navaid.course.map(degrees),
      "localizer_course_true": navaid.course == nil ? nil : .bool(navaid.isCourseTrue),
      "dme_channel": navaid.DMEChannel.map { .string($0.description) },
      "magnetic_variation_deg": navaid.magneticVariation.map(degrees)
    ])
    assignIdentity(
      &record, keys: [], country: navaid.country?.identifier ?? context.fallbackCountry)
    return record
  }

  /// The component a pilot tunes, with combined facilities collapsing to it.
  private static func family(_ type: NavaidType) -> NavaidFamily? {
    switch type {
    case .VOR, .VORTAC, .VOR_DME: .vor
    case .NDB, .NDB_DME: .ndb
    case .DME, .TACAN: .dme
    case .ILS, .ILS_DME, .LOC, .LOC_DME: nil
    }
  }

  private static func isReportingPoint(_ point: DesignatedPoint) -> Bool {
    switch point.type {
    case .visualReportingPoint, .compulsoryVisualReportingPoint, .visualEnRoutePoint,
      .gliderReportingPoint, .helicopterReportingPoint:
      true
    default: false
    }
  }

  private static func fix(_ point: DesignatedPoint, _ context: Context) -> AviationRecord {
    var record = AviationRecord(
      versionID: context.version, kind: "fix", id: point.id, identifier: point.identifier,
      name: point.name ?? point.identifier)
    record.geometry = Self.point(point.location)
    record.airport = point.airportID.flatMap { context.airports[$0] }
    record.data = NASRNormalization.fields([
      "source_record_id": .string(point.id), "category": point.type.map { .string($0.rawValue) },
      "airport": record.airport.map(Value.string)
    ])
    assignIdentity(&record, keys: [], country: point.country?.identifier ?? context.fallbackCountry)
    return record
  }

  private static func reportingPoint(
    _ point: DesignatedPoint, _ context: Context
  ) -> AviationRecord {
    var record = AviationRecord(
      versionID: context.version, kind: "reporting_point", id: point.id,
      identifier: point.identifier, name: point.name ?? point.identifier)
    let country = point.country?.identifier ?? context.fallbackCountry
    record.geometry = Self.point(point.location)
    record.airport = point.airportID.flatMap { context.airports[$0] }
    record.data = NASRNormalization.fields([
      "source_record_id": .string(point.id),
      "compulsory": .bool(point.type == .compulsoryVisualReportingPoint),
      "airports": record.airport.map { .array([.string($0)]) }
    ])
    let name = (point.name ?? point.identifier).uppercased()
    assignIdentity(
      &record, keys: country.map { ["reporting_point:\($0):\(name)"] } ?? [], country: country)
    return record
  }
}
