import Fluent
import Vapor

/// Publishes the OpenAIP countries whose export files changed, in one transaction.
struct OpenAIPIngestionCommand: AsyncCommand {
  struct Signature: CommandSignature {
    @Option(
      name: "countries", help: "Comma-separated ISO country codes; every country when omitted.")
    var countries: String?
  }

  var help: String { "Download and publish OpenAIP's per-country exports." }

  func run(using context: CommandContext, signature: Signature) async throws {
    let store = AviationStore(database: context.application.db)
    let wanted = signature.countries.map {
      Set($0.uppercased().split(separator: ",").map(String.init))
    }
    let plan = try await SourceChecks.check("openaip")
    let published = try await store.snapshot().published
    var expanded: [OpenAIPPartition] = []
    for download in plan {
      expanded += try await OpenAIPImporter.expand(download, published: published)
    }
    let partitions = expanded.filter { wanted?.contains($0.country) ?? true }
    guard !partitions.isEmpty else {
      context.console.info("The selected OpenAIP countries are already published.")
      return
    }
    let chunks = AsyncThrowingStream<[AviationRecord], any Error> { continuation in
      let task = Task {
        do {
          for partition in partitions {
            for try await chunk in partition.chunks() { continuation.yield(chunk) }
          }
          continuation.finish()
        } catch { continuation.finish(throwing: error) }
      }
      continuation.onTermination = { _ in task.cancel() }
    }
    try await store.publish(versions: partitions.map(\.version), chunks: chunks)
    context.console.info("Published \(partitions.count) OpenAIP countries.")
  }
}
