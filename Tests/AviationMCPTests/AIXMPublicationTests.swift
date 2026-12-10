import Foundation
import SQLKit
import SwiftAIXM
import Testing

@testable import AviationMCP

extension `Transactional publication` {
  @Test
  func `publishes open flightmaps records of every geometry type`() async throws {
    let file = try #require(
      Bundle.module.url(forResource: "ofm-ljla", withExtension: "ofmx", subdirectory: "Fixtures"))
    let batch = try AIXMImporter.parse(
      file,
      release: .init(source: .ofm, dataset: "ljla", cycle: .current))
    try await withDatabase { store in
      try await store.publish(batch.versions, records: batch.records)
      let published = try await store.withSnapshot { sql, _ in
        try await sql.raw("SELECT count(*) AS total FROM aviation_records")
          .first(decodingColumn: "total", as: Int.self)
      }
      #expect(published == batch.records.count)
    }
  }
}
