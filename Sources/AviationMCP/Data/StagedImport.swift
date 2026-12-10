import Crypto
import Foundation
import MCP

struct StagedImport: Codable, Sendable {
  let versions: [SourceVersion]
  let records: [AviationRecord]

  /// The published versions that repeat the dataset, cycle, content and parser of a version, or
  /// nil when some version repeats none.
  func repeated(in published: [SourceVersion]) -> [SourceVersion]? {
    let matches = versions.compactMap { version in
      published.first {
        $0.partition == version.partition && $0.cycle == version.cycle
          && $0.checksum == version.checksum && $0.parserRevision == version.parserRevision
      }
    }
    return !versions.isEmpty && matches.count == versions.count ? matches : nil
  }
}

enum Normalization {
  static func jsonText(_ value: Value) throws -> String {
    guard let text = String(data: try JSONEncoder().encode(value), encoding: .utf8) else {
      throw StorageError.invalidImport("Normalized JSON is not UTF-8.")
    }
    return text
  }

  static func checksum(_ data: Data) -> String {
    SHA256.hash(data: data).map { byte in
      let hex = String(byte, radix: 16)
      return hex.count == 1 ? "0" + hex : hex
    }.joined()
  }

  static func point(latitude: Double, longitude: Double) -> Value {
    .object(["type": "Point", "coordinates": .array([.double(longitude), .double(latitude)])])
  }

  static func object(_ fields: [String: Value?]) -> Value {
    .object(fields.compactMapValues { $0 })
  }

  static func encodedFields(_ record: some Encodable) throws -> [String: Value] {
    try Value.encoded(record).objectValue ?? [:]
  }
}
