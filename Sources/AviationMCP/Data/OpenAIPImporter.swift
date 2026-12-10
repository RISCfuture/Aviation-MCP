import Foundation
import MCP
import SwiftOpenAIP
import Synchronization

/// Normalizes OpenAIP's per-country export files into records, one partition per country.
///
/// A country is published as its own source version whose `dataset` is the ISO country code, so a
/// country is republished only when one of its export files changed. Records stream in chunks, one
/// export file at a time, so the whole world never has to fit in memory.
enum OpenAIPImporter {
  static let revision = "openaip-adapter-4/swiftopenaip-1.0.0"
  static let licenseName = "CC BY-NC 4.0"
  static let licenseURL = "https://creativecommons.org/licenses/by-nc/4.0/"
  static let attribution = "Aeronautical data © OpenAIP contributors (openaip.net), CC BY-NC 4.0."

  /// The layers imported, in the order they are read. Airports come first so that reporting
  /// points can name the airports they serve.
  static let layers: [Layer] = [.airports, .airspaces, .navaids, .reportingPoints, .obstacles]

  /// Expands the plan descriptor of `SourceDiscovery.openAIP(listingPages:)` into every country's
  /// partition, by listing the export bucket.
  static func expand(
    _ plan: SourceDownload, downloader: ExportDownloader = ExportDownloader()
  ) async throws -> [OpenAIPPartition] {
    guard plan.source == "openaip", plan.url == SourceDiscovery.openAIPExports else {
      throw StorageError.invalidImport("Not an OpenAIP export plan.")
    }
    return partitions(try await downloader.files())
  }

  /// The export files of the imported layers, grouped by country.
  static func partitions(_ files: [ExportFile], importedAt: Date = .now) -> [OpenAIPPartition] {
    Dictionary(grouping: files.filter { layers.contains($0.layer) }) { $0.country.identifier }
      .sorted { $0.key < $1.key }
      .map { OpenAIPPartition(country: $0.key, files: $0.value, importedAt: importedAt) }
  }

  /// The partitions whose published version is missing or differs from their current files.
  static func changedPartitions(
    _ files: [ExportFile], published: [SourceVersion], importedAt: Date = .now
  ) -> [OpenAIPPartition] {
    partitions(files, importedAt: importedAt).filter { $0.publishedVersion(in: published) == nil }
  }
}

/// One country's export files and the source version they publish as.
struct OpenAIPPartition: Sendable {
  let country: String
  let files: [ExportFile]
  let version: SourceVersion
  private let diagnostics = DiagnosticsBox()

  init(country: String, files: [ExportFile], importedAt: Date = .now) {
    let files = files.sorted { $0.layer.rawValue < $1.layer.rawValue }
    let modified = files.map(\.lastModified).max() ?? importedAt
    self.country = country
    self.files = files
    version = SourceVersion(
      id: UUID(), source: .openaip, dataset: country, cycle: modified.ISO8601Format(),
      effectiveFrom: modified, effectiveUntil: nil, checksum: Self.checksum(files),
      parserRevision: OpenAIPImporter.revision, validated: true, importedAt: importedAt,
      validation: Self.metadata(country: country, files: files))
  }

  /// The published version that already holds these files.
  func publishedVersion(in published: [SourceVersion]) -> SourceVersion? {
    published.first {
      $0.source == .openaip && $0.dataset == country && $0.cycle == version.cycle
        && $0.checksum == version.checksum && $0.parserRevision == version.parserRevision
    }
  }

  /// The parse diagnostics of the records read so far, complete once the stream of
  /// ``chunks(downloader:chunkSize:)`` has finished.
  var parseDiagnostics: [String: Value] { diagnostics.validation }

  /// The country's records, at most `chunkSize` at a time. An export file is downloaded only when
  /// the consumer asks for records beyond the previous one.
  func chunks(
    downloader: ExportDownloader = ExportDownloader(), chunkSize: Int = 1000
  ) -> AsyncThrowingStream<[AviationRecord], any Error> {
    let diagnostics = diagnostics
    let reader = OpenAIPReader(
      partition: self, downloader: downloader, chunkSize: chunkSize,
      report: { diagnostics.record($0) })
    return AsyncThrowingStream { try await reader.next() }
  }

  private static func checksum(_ files: [ExportFile]) -> String {
    Normalization.checksum(
      Data(
        files.map { "\($0.id)|\(changeToken($0))|\($0.size)" }
          .joined(separator: "\n").utf8))
  }

  /// The file's entity tag when the listing gives one, otherwise its modification time.
  private static func changeToken(_ file: ExportFile) -> String {
    file.entityTag.map { "etag:\($0)" } ?? "modified:\(file.lastModified.ISO8601Format())"
  }

  private static func metadata(country: String, files: [ExportFile]) -> [String: Value] {
    [
      "license": .object([
        "name": .string(OpenAIPImporter.licenseName), "url": .string(OpenAIPImporter.licenseURL)
      ]),
      "attribution": .string(OpenAIPImporter.attribution),
      "country": .string(country),
      "files": .object(
        Dictionary(
          uniqueKeysWithValues: files.map {
            (
              $0.layer.rawValue,
              .object(
                [
                  "last_modified": .string($0.lastModified.ISO8601Format()),
                  "size": .int(Int($0.size)),
                  "entity_tag": $0.entityTag.map(Value.string)
                ].compactMapValues(\.self))
            )
          }))
    ]
  }
}

private final class DiagnosticsBox: Sendable {
  private let state = Mutex(ImportDiagnostics())

  var validation: [String: Value] { state.withLock { $0.validation } }

  func record(_ error: any Error) {
    state.withLock { _ = $0.record(error) }
  }
}

/// Reads a partition's export files one at a time, handing out their records in chunks.
private actor OpenAIPReader {
  private let partition: OpenAIPPartition
  private let downloader: ExportDownloader
  private let chunkSize: Int
  private let report: @Sendable (any Error) -> Void
  private var remainingFiles: [ExportFile]
  private var pending: [AviationRecord] = []
  private var pendingStart = 0
  private var airportIdentifiers: [String: String] = [:]

  init(
    partition: OpenAIPPartition, downloader: ExportDownloader, chunkSize: Int,
    report: @escaping @Sendable (any Error) -> Void
  ) {
    self.partition = partition
    self.downloader = downloader
    self.chunkSize = chunkSize
    self.report = report
    remainingFiles = OpenAIPImporter.layers.compactMap { layer in
      partition.files.first { $0.layer == layer }
    }
  }

  func next() async throws -> [AviationRecord]? {
    while pendingStart >= pending.count {
      guard !remainingFiles.isEmpty else { return nil }
      pending = try await records(of: remainingFiles.removeFirst())
      pendingStart = 0
    }
    let end = min(pendingStart + chunkSize, pending.count)
    defer { pendingStart = end }
    return Array(pending[pendingStart..<end])
  }

  private func records(of file: ExportFile) async throws -> [AviationRecord] {
    let versionID = partition.version.id
    let report = report
    switch file.layer {
    case .airports:
      let airports = try await downloader.records(
        Airport.self, country: file.country, errorCallback: report)
      airportIdentifiers.merge(
        airports.map { ($0.id, OpenAIPRecords.airportIdentifier($0)) }
      ) { first, _ in first }
      return airports.map { OpenAIPRecords.airport($0, versionID: versionID) }
    case .airspaces:
      return try await downloader.records(
        Airspace.self, country: file.country, errorCallback: report
      ).map { OpenAIPRecords.airspace($0, versionID: versionID) }
    case .navaids:
      return try await downloader.records(Navaid.self, country: file.country, errorCallback: report)
        .map { OpenAIPRecords.navaid($0, versionID: versionID) }
    case .reportingPoints:
      let identifiers = airportIdentifiers
      return try await downloader.records(
        ReportingPoint.self, country: file.country, errorCallback: report
      ).map { OpenAIPRecords.reportingPoint($0, airports: identifiers, versionID: versionID) }
    case .obstacles:
      return try await downloader.records(
        Obstacle.self, country: file.country, errorCallback: report
      ).map { OpenAIPRecords.obstacle($0, versionID: versionID) }
    default: return []
    }
  }
}
