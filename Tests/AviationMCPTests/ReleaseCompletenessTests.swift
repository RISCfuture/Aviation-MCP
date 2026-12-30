import Foundation
import MCP
import Testing

@testable import AviationMCP

struct `Release completeness` {
  private static func version(
    _ partition: SourcePartition, cycle: String, counts: [String: Int] = [:],
    failedFamilies: [String] = []
  ) -> SourceVersion {
    var version = SourceVersion(
      id: UUID(), source: partition.source, dataset: partition.dataset, cycle: cycle,
      effectiveFrom: .now, effectiveUntil: nil, checksum: "fixture", parserRevision: "fixture",
      validated: true)
    version.validation = [
      "record_counts": .object(counts.mapValues(Value.int)),
      ReleaseCompleteness.failedFamiliesKey: .array(failedFamilies.map(Value.string))
    ]
    return version
  }

  private static func staged(
    replacing published: SourceVersion, counts: [String: Int], failedFamilies: [String] = [],
    airspaceTypes: [String: Int] = [:]
  ) -> StagedImport {
    let version = version(published.partition, cycle: "next", failedFamilies: failedFamilies)
    var records = counts.flatMap { kind, count in
      (0..<count).map {
        AviationRecord(
          versionID: version.id, kind: kind, id: "\($0)", identifier: "\($0)", name: kind)
      }
    }
    for (type, count) in airspaceTypes {
      records += (0..<count).map {
        AviationRecord(
          versionID: version.id, kind: "airspace", id: "\(type)\($0)", identifier: type,
          name: type, data: ["airspace_type": .string(type)])
      }
    }
    return StagedImport(versions: [version], records: records)
  }

  private static func gate(
    after published: SourceVersion, airspaceTypes: [String: Int]? = nil,
    reviewed: Set<ReviewedCount> = []
  ) -> ReleaseCompleteness {
    ReleaseCompleteness(
      snapshot: SourceSnapshot(
        ranked: [published.partition: RankedVersion(version: published, status: .current)]),
      airspaceTypes: airspaceTypes.map { [published.id: $0] } ?? [:], reviewed: reviewed)
  }

  @Test(arguments: [SourcePartition(.nasr), SourcePartition(.ofm, dataset: "lbsr")])
  func `withholds only a community release that loses data`(_ partition: SourcePartition) throws {
    let published = Self.version(
      partition, cycle: "current", counts: ["airport": 1000, "fix": 500, "fss": 10])
    let gate = Self.gate(after: published)
    let complete = Self.staged(
      replacing: published, counts: ["airport": 950, "fix": 500, "fss": 5])
    #expect(try gate.verified(complete).versions[0].shortfalls.isEmpty)
    for (kind, incomplete) in [
      ("fix", Self.staged(replacing: published, counts: ["airport": 1000, "fix": 400, "fss": 10])),
      ("fss", Self.staged(replacing: published, counts: ["airport": 1000, "fix": 500])),
      (
        "fix",
        Self.staged(
          replacing: published, counts: ["airport": 1000, "fix": 500, "fss": 10],
          failedFamilies: ["fix"])
      )
    ] {
      if partition.source.authority == .official {
        let release = try gate.verified(incomplete)
        #expect(release.records.count == incomplete.records.count)
        #expect(Array(release.versions[0].shortfalls.keys) == [kind])
      } else {
        #expect(throws: IncompleteReleaseError.self) { try gate.verified(incomplete) }
      }
    }
  }

  @Test
  func `withholds an official release of which nothing could be read`() throws {
    let published = Self.version(.init(.nasr), cycle: "current", counts: ["airport": 1000])
    #expect(throws: IncompleteReleaseError.self) {
      try Self.gate(after: published).verified(Self.staged(replacing: published, counts: [:]))
    }
  }

  @Test
  func `weighs lost controlled airspace but not temporarily reserved airspace`() throws {
    let types = ["CTA": 12, "TMA": 33, "D": 127, "TRA": 57, "TSA": 21]
    let published = Self.version(
      .init(.ofm, dataset: "lbsr"), cycle: "2612", counts: ["airspace": 250])
    let gate = Self.gate(after: published, airspaceTypes: types)
    let release = { (changes: [String: Int]) in
      Self.staged(
        replacing: published, counts: [:], airspaceTypes: types.merging(changes) { $1 })
    }
    _ = try gate.verified(release(["CTA": 9, "TSA": 0]))
    let withheld = #expect(throws: IncompleteReleaseError.self) {
      try gate.verified(release(["CTA": 2]))
    }
    #expect(
      withheld?.problems == [
        "ofm/lbsr next: 35 controlled airspace records, compared with 45 in published release 2612."
      ])
  }

  @Test
  func `publishes a smaller release only at the counts a review approved`() throws {
    let partition = SourcePartition(.ofm, dataset: "lbsr")
    let published = Self.version(
      partition, cycle: "2612", counts: ["airspace": 250, "navaid": 200])
    let gate = Self.gate(
      after: published,
      reviewed: [ReviewedCount(partition, cycle: "2613", kind: "airspace", count: 216)])
    let verify = { (cycle: String, counts: [String: Int], failedFamilies: [String]) in
      try gate.verify(
        inserted: [
          Self.version(partition, cycle: cycle, counts: counts, failedFamilies: failedFamilies)
        ], airspaceTypes: [:])
    }
    try verify("2613", ["airspace": 216, "navaid": 200], [])
    for (cycle, counts, failedFamilies) in [
      ("2613", ["airspace": 215, "navaid": 200], []),
      ("2701", ["airspace": 216, "navaid": 200], []),
      ("2613", ["airspace": 216, "navaid": 100], []),
      ("2613", ["airspace": 216, "navaid": 200], ["airspace"])
    ] {
      #expect(throws: IncompleteReleaseError.self) { try verify(cycle, counts, failedFamilies) }
    }
  }
}
