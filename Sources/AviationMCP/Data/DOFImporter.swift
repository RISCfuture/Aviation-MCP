import Foundation
import MCP
import SwiftDOF

enum DOFImporter {
  static let revision = "dof-adapter-5/5afe24c34e7ee72c9f31ae8ac23e754bc6ba1217"

  static func parse(
    _ data: Data, effectiveFrom: Date, effectiveUntil: Date
  ) throws -> StagedImport {
    var diagnostics = ImportDiagnostics()
    let dof = try DOF(
      data: data,
      errorCallback: { error, line in
        diagnostics.record(error, kind: "obstacle", line: line)
      })
    guard !dof.all.isEmpty,
      let currency = dof.cycle.currencyDate,
      effectiveFrom == dof.cycle.releaseDate, effectiveUntil == dof.cycle.expirationDate
    else {
      throw StorageError.sourceRejected(
        "DOF import is empty or has invalid dates.")
    }
    var version = SourceVersion(
      id: UUID(), source: .dof, cycle: dof.cycle.id,
      effectiveFrom: effectiveFrom, effectiveUntil: effectiveUntil,
      checksum: Normalization.checksum(data),
      parserRevision: revision, validated: true)
    let records = diagnostics.recover(dof.all, kind: "obstacle", identifier: \.oasNumber) {
      var result = try record($0, versionID: version.id)
      result.data["currency_date"] = .string(String(currency.ISO8601Format().prefix(10)))
      return result
    }
    version.validation = diagnostics.validation
    return StagedImport(versions: [version], records: records)
  }

  private static func record(_ obstacle: Obstacle, versionID: UUID) throws -> AviationRecord {
    var record = AviationRecord(
      versionID: versionID, kind: "obstacle", id: obstacle.oasNumber,
      identifier: obstacle.oasNumber, name: obstacle.type + " – " + obstacle.city)
    record.country = Territory.fromDOF(country: obstacle.country, state: obstacle.state)
    record.identityKeys = [IdentityKeys.obstacle(obstacle.oasNumber)]
    record.elevationMSLFeet = Double(obstacle.heightFtMSL)
    record.heightAGLFeet = Double(obstacle.heightFtAGL)
    record.geometry = Normalization.point(
      latitude: obstacle.latitudeDeg, longitude: obstacle.longitudeDeg)
    record.data = [
      "obstacle_type": .string(obstacle.type), "city": .string(obstacle.city),
      "country": .string(obstacle.country), "quantity": .int(Int(obstacle.quantity)),
      "lighting_code": .string(String(obstacle.lighting.rawValue)),
      "marking_code": .string(String(obstacle.marking.rawValue)),
      "verification_code": .string(String(obstacle.verificationStatus.rawValue)),
      "horizontal_accuracy_code": .string(String(obstacle.horizontalAccuracy.rawValue)),
      "vertical_accuracy_code": .string(String(obstacle.verticalAccuracy.rawValue)),
      "action_code": .string(String(obstacle.action.rawValue))
    ]
    record.data["state"] = obstacle.state.map(Value.string)
    record.data["source_updated_at"] = obstacle.lastUpdatedDate.map { .string($0.ISO8601Format()) }
    return record
  }
}
