import Foundation
import MCP
import SwiftAIXM

/// Airspace, mapped onto the airspace records the other sources produce.
extension AIXMImporter {
  static func airspaceRecords(
    _ dataset: AIXMDataset, _ context: Context, _ diagnostics: inout ImportDiagnostics
  ) -> [AviationRecord] {
    diagnostics.recover(dataset.airspaces, kind: "airspace", identifier: \.id) { airspace in
      try airspaceRecord(airspace, context)
    }
  }

  private static func airspaceRecord(
    _ airspace: SwiftAIXM.Airspace, _ context: Context
  ) throws -> AviationRecord {
    guard let geometry = multiPolygon(airspace.boundary) else {
      throw StorageError.invalidImport("Airspace \(airspace.id) has no lateral boundary.")
    }
    let identifier = airspace.designator ?? airspace.name ?? airspace.id
    var record = AviationRecord(
      versionID: context.version, kind: "airspace", id: airspace.id, identifier: identifier,
      name: airspace.name ?? identifier)
    record.geometry = geometry
    record.data = NASRNormalization.fields([
      "source_record_id": .string(airspace.id),
      "airspace_type": airspace.type.map { .string($0.rawValue) },
      "icao_class": airspace.airspaceClass.map { .string($0.rawValue) },
      "activity": airspace.activations.lazy.compactMap(\.activity).first.map {
        .string($0.rawValue)
      },
      "lower_limit": airspace.lowerLimit.map(limit), "upper_limit": airspace.upperLimit.map(limit),
      "activations": airspace.activations.isEmpty
        ? nil : .array(airspace.activations.map(activation)),
      "geometry_status": "polygon"
    ])
    assignIdentity(&record, keys: [], country: context.fallbackCountry)
    return record
  }

  /// One polygon for each ring of the boundary, whose union is the airspace.
  private static func multiPolygon(_ boundary: [[SwiftAIXM.Location]]) -> Value? {
    let polygons = boundary.compactMap(closedRing).map { Value.array([$0]) }
    return polygons.isEmpty
      ? nil : .object(["type": "MultiPolygon", "coordinates": .array(polygons)])
  }

  /// A vertical limit in the altitude objects CIFP and NASR airspace use.
  private static func limit(_ limit: VerticalLimit) -> Value {
    switch limit {
    case .surface: .object(["reference": "ground"])
    case .unlimited: .object(["reference": "unlimited"])
    case .aboveGroundLevel(let height): OpenAIPRecords.altitude(height, datum: "AGL")
    case .aboveMeanSeaLevel(let altitude): OpenAIPRecords.altitude(altitude, datum: "MSL")
    case .aboveEllipsoid(let altitude): OpenAIPRecords.altitude(altitude, datum: "ellipsoid")
    case .flightLevel(let level):
      .object(["value": .int(Int(level)), "unit": "flight_level", "datum": "standard_pressure"])
    }
  }

  private static func activation(_ activation: AirspaceActivation) -> Value {
    Normalization.object([
      "activity": activation.activity.map { .string($0.rawValue) },
      "status": activation.status.map { .string($0.rawValue) },
      "hours": activation.hours.flatMap { try? Value.encoded($0) },
      "remarks": activation.remarks.map(Value.string)
    ])
  }
}
