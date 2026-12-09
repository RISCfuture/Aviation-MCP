import Foundation
import MCP
import SwiftCIFP

enum CIFPImporter {
  static let revision = "cifp-adapter-6/d57301f98db1b850b9c57d823c7f7dcf996fc730"

  static func parse(_ bytes: Data) async throws -> StagedImport {
    var diagnostics = CIFPDiagnostics()
    guard let text = String(data: bytes, encoding: .utf8) else {
      throw StorageError.sourceRejected("CIFP contains invalid text encoding.")
    }
    let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
    let cifp = try CIFP(
      data: bytes,
      errorCallback: { error, line in
        let sourceLine = line.flatMap { lines.indices.contains($0 - 1) ? lines[$0 - 1] : nil }
        diagnostics.record(error, line: line, sourceLine: sourceLine)
      })
    guard let start = cifp.cycle.effectiveDate?.addingTimeInterval(SourceDiscovery.changeover),
      let end = cifp.cycle.expirationDate?.addingTimeInterval(SourceDiscovery.changeover)
    else {
      throw StorageError.sourceRejected(
        "CIFP has invalid cycle dates.")
    }
    var version = SourceVersion(
      id: UUID(), source: .cifp, cycle: String(start.ISO8601Format().prefix(10)),
      effectiveFrom: start, effectiveUntil: end, checksum: Normalization.checksum(bytes),
      parserRevision: revision, validated: true)
    let linked = await cifp.linked()
    var records: [AviationRecord] = []
    for airport in await linked.airports.values.sorted(by: { $0.id < $1.id }) {
      records += await procedures(airport, versionID: version.id, diagnostics: &diagnostics.errors)
    }
    records += CIFPAirspace.records(cifp, versionID: version.id)
    guard !records.isEmpty else {
      throw StorageError.sourceRejected("CIFP contains no usable records.")
    }
    version.validation = diagnostics.errors.validation
    return StagedImport(versions: [version], records: diagnostics.applying(to: records))
  }

  private static func approachDetails(_ approach: Approach) -> [String: Value] {
    let details: [String: Value?] = [
      "approach_name": .string(CIFPNames.approachName(approach)),
      "approach_type": .string(approach.approachType.description),
      "navigation_requirement": approach.navigationRequirement.map { .string($0.name) },
      "landing": approach.landing.map { .string($0.name) }
    ]
    return details.compactMapValues { $0 }
  }

  private static func procedures(
    _ airport: Airport, versionID: UUID, diagnostics: inout ImportDiagnostics
  ) async
    -> [AviationRecord]
  {
    var records: [AviationRecord] = []
    for approach in airport.approaches {
      do {
        var record = try await ProcedureDefinition(
          identifier: approach.identifier, airport: airport.id, type: "approach",
          routeType: CIFPRestrictions.routeType(approach.routeType),
          transition: approach.transitionId,
          runways: approach.runwayId.map { [$0] } ?? [], legs: approach.legs,
          missed: approach.missedApproachLegs
        ).record(versionID: versionID)
        record.data.merge(approachDetails(approach)) { $1 }
        record.data["levels_of_service"] = approach.levelsOfService.map(CIFPRestrictions.levels)
        records.append(record)
      } catch {
        diagnostics.record(
          error, kind: "procedure", recordID: airport.id + "/" + approach.identifier)
      }
    }
    for sid in airport.sids {
      do {
        let record = try await ProcedureDefinition(
          identifier: sid.identifier, airport: airport.id, type: "departure",
          routeType: CIFPNames.routeType(sid.routeType), transition: sid.transitionId,
          runways: sid.runwayNames.sorted(), legs: sid.legs, missed: []
        ).record(versionID: versionID)
        records.append(record)
      } catch {
        diagnostics.record(error, kind: "procedure", recordID: airport.id + "/" + sid.identifier)
      }
    }
    for star in airport.stars {
      do {
        let record = try await ProcedureDefinition(
          identifier: star.identifier, airport: airport.id, type: "arrival",
          routeType: CIFPNames.routeType(star.routeType), transition: star.transitionId,
          runways: star.runwayNames.sorted(), legs: star.legs, missed: []
        ).record(versionID: versionID)
        records.append(record)
      } catch {
        diagnostics.record(error, kind: "procedure", recordID: airport.id + "/" + star.identifier)
      }
    }
    return records
  }

}

private struct ProcedureDefinition {
  let identifier: String
  let airport: String
  let type: String
  let routeType: String?
  let transition: String?
  let runways: [String]
  let legs: [ProcedureLeg]
  let missed: [ProcedureLeg]

  func record(versionID: UUID) async throws -> AviationRecord {
    let identity = [airport, type, identifier, routeType ?? "", transition ?? ""].joined(
      separator: "/")
    var record = AviationRecord(
      versionID: versionID, kind: "procedure", id: identity, identifier: identifier,
      name: "\(airport) \(identifier) \(transition ?? "")", airport: airport)
    record.country = Territory.fromICAO(airport)
    let main = await Self.normalizedPath(legs)
    let missedPath = await Self.normalizedPath(missed)
    record.data = [
      "airport": .string(airport), "procedure_type": .string(type),
      "runways": .array(runways.map(Value.string)), "legs": .array(main.legs),
      "missed_approach_legs": .array(missedPath.legs),
      "geometry_gaps": .array(main.path.gaps),
      "missed_approach_geometry_gaps": .array(missedPath.path.gaps),
      "geometry_scope": "determinable_IF_TF_segments",
      "obstacle_clearance_assessed": false
    ]
    record.data["transition"] = transition.map(Value.string)
    record.data["route_type"] = routeType.map(Value.string)
    record.data["missed_approach_geometry"] = missedPath.path.geometry
    record.geometry = main.path.geometry
    return record
  }

  private static func normalizedPath(_ legs: [ProcedureLeg]) async -> (
    legs: [Value], path: ProcedurePath
  ) {
    var path = ProcedurePath()
    var normalized: [Value] = []
    for leg in legs.sorted() {
      let coordinate = await leg.fix?.coordinate
      normalized.append(CIFPRestrictions.leg(leg, coordinate: coordinate))
      path.append(
        sequence: leg.sequenceNumber, terminator: leg.pathTerminator?.rawValue,
        coordinate: coordinate)
    }
    return (normalized, path)
  }
}
