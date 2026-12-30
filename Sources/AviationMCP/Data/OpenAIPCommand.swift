import Fluent
import Foundation
import MCP
import Vapor

/// Publishes the OpenAIP countries whose export files changed.
struct OpenAIPIngestionCommand: AsyncCommand {
  struct Signature: CommandSignature {
    @Option(
      name: "countries", help: "Comma-separated ISO country codes; every country when omitted.")
    var countries: String?
  }

  var help: String { "Download and publish OpenAIP's per-country exports." }

  func run(using context: CommandContext, signature: Signature) async throws {
    let wanted = signature.countries.map {
      Set($0.uppercased().split(separator: ",").map(String.init))
    }
    let plan = try await SourceChecks.check("openaip")
    try await OpenAIPPublication(
      store: AviationStore(database: context.application.db), plan: plan, countries: wanted,
      logger: context.application.logger
    ).run()
  }
}

/// Publishes OpenAIP's countries one at a time, so that no more than one export file is in memory
/// and no transaction outlives one country's download.
struct OpenAIPPublication: Sendable {
  let store: AviationStore
  let plan: [SourceDownload]
  var countries: Set<String>?
  let logger: Logger

  func run() async throws {
    let published = try await store.snapshot().published
    var partitions: [OpenAIPPartition] = []
    for download in plan { partitions += try await OpenAIPImporter.expand(download) }
    partitions = partitions.filter { countries?.contains($0.country) ?? true }
    let current = partitions.compactMap { $0.publishedVersion(in: published) }
    let changed = partitions.filter { $0.publishedVersion(in: published) == nil }
    try await IngestionService(store: store).recorded(
      source: "openaip", checksum: Self.checksum(of: partitions),
      parserRevision: OpenAIPImporter.revision
    ) {
      try await store.confirmCurrent(current.map(\.id))
      guard !changed.isEmpty else { return .unchanged(versions: current.map(\.cycle)) }
      return try await publish(changed)
    }
  }

  private func publish(
    _ partitions: [OpenAIPPartition]
  ) async throws -> IngestionService.RunResult {
    let completeness = try await store.completeness(replacing: partitions.map(\.version))
    var problems: [String] = []
    var parseErrors = 0
    var published: [UUID] = []
    for partition in partitions {
      logger.info("Publishing OpenAIP country", metadata: ["country": "\(partition.country)"])
      do {
        try await store.publish(
          versions: [partition.version], chunks: partition.chunks(),
          finalValidation: { [partition.version.id: partition.parseDiagnostics] },
          verify: { try completeness.verify(inserted: $0, airspaceTypes: $1) },
          reclaimsSpace: false)
        published.append(partition.version.id)
        parseErrors +=
          partition.parseDiagnostics["parse_errors"]?.objectValue?["count"]?.intValue ?? 0
      } catch let error as IncompleteReleaseError {
        problems += error.problems
      }
    }
    try await store.purge()
    guard problems.isEmpty else { throw IncompleteReleaseError(problems: problems) }
    return .published(
      parseErrors: parseErrors,
      details: ["versions": published.map(\.uuidString).joined(separator: ",")])
  }

  private static func checksum(of partitions: [OpenAIPPartition]) -> String {
    Normalization.checksum(Data(partitions.map(\.version.checksum).joined().utf8))
  }
}
