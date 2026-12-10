import Fluent
import Foundation
import MCP
import SwiftAIXM
import Vapor
import ZIPFoundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

struct RemoteIngestionCommand: AsyncCommand {
  struct Signature: CommandSignature {
    @Argument(name: "plan", help: "Base64-encoded SourceDownload array for one publication.")
    var plan: String
  }

  var help: String { "Download, validate and publish source releases in a private ingestion job." }

  func run(using context: CommandContext, signature: Signature) async throws {
    guard let data = Data(base64Encoded: signature.plan), data.count < 32_768 else {
      throw StorageError.invalidImport("Invalid ingestion plan.")
    }
    let downloads = try JSONDecoder().decode([SourceDownload].self, from: data)
    try RemoteIngestion.validate(downloads)
    let store = AviationStore(database: context.application.db)
    guard downloads.map(\.source) != ["openaip"] else {
      try await OpenAIPPublication(
        store: store, plan: downloads, logger: context.application.logger
      ).run()
      return
    }
    let snapshot = try await store.snapshot()
    let published = snapshot.published
    let repeated = downloads.compactMap { RemoteIngestion.publishedVersion(of: $0, in: published) }
    if repeated.count == downloads.count {
      try await store.confirmCurrent(repeated.map(\.id))
      context.console.info("The checked releases are already published.")
      return
    }
    let service = IngestionService(store: store)
    let logger = context.application.logger
    let changed = try await service.ingest(
      source: downloads.map(\.source).joined(separator: "+"),
      checksum: Normalization.checksum(data), parserRevision: "source-download-1"
    ) {
      var batch = StagedImport(versions: [], records: [])
      for download in downloads {
        logger.info(
          "Downloading and normalizing source",
          metadata: [
            "source": "\(download.source)", "cycle": "\(download.cycle)"
          ])
        let source = try await RemoteIngestion.stage(download)
        logger.info(
          "Source normalization completed",
          metadata: [
            "source": "\(download.source)", "records": "\(source.records.count)"
          ])
        batch = StagedImport(
          versions: batch.versions + source.versions, records: batch.records + source.records)
      }
      logger.info(
        "Normalized source batch", metadata: ["records": "\(batch.records.count)"])
      return batch
    }
    context.console.info(
      changed
        ? "Source publication completed."
        : "The release repeats published content; nothing changed.")
  }
}

enum RemoteIngestion {
  static func validate(_ downloads: [SourceDownload]) throws {
    let sources = Set(downloads.map(\.source))
    let allowed: [Set<String>] = [
      ["nasr", "cifp"], ["nasr"], ["cifp"], ["dof"], ["aircraft"], ["ourairports"], ["openaip"],
      ["uk_aip"], ["uk_obstacles"], ["ofm"]
    ]
    guard allowed.contains(sources),
      sources.count == downloads.count
    else { throw StorageError.invalidImport("Publish one source or a NASR/CIFP cycle.") }
    for download in downloads {
      guard let url = URL(string: download.url), url.scheme == "https", url.user == nil,
        url.password == nil, url.port == nil, url.query == nil, url.fragment == nil,
        allowedURL(download.url, source: download.source),
        ISO8601DateFormatter().date(from: download.effectiveFrom) != nil,
        download.effectiveUntil.map({ $0 > Date.now.ISO8601Format() }) != false,
        SourceName(rawValue: download.source)?.requiresExpiry == false
          || download.effectiveUntil != nil,
        hasValidDataset(download)
      else { throw StorageError.sourceRejected("Invalid or expired source download metadata.") }
    }
  }

  private static func hasValidDataset(_ download: SourceDownload) -> Bool {
    download.source == "ofm"
      ? download.dataset.flatMap(OpenFlightmapsRegion.init(rawValue:)) != nil
      : download.dataset == nil
  }

  static func publishedVersion(of download: SourceDownload, in versions: [SourceVersion])
    -> SourceVersion?
  {
    guard download.etag != nil || download.lastModified != nil,
      let metadata = try? Value.encoded(download)
    else { return nil }
    return versions.first {
      $0.source.rawValue == download.source && $0.parserRevision == revision(download.source)
        && $0.validation?["download"] == metadata
    }
  }

  private static func effectiveFrom(of download: SourceDownload) throws -> Date {
    try boundary(download.effectiveFrom, of: download)
  }

  private static func effectiveUntil(of download: SourceDownload) throws -> Date {
    try boundary(download.effectiveUntil, of: download)
  }

  private static func boundary(_ text: String?, of download: SourceDownload) throws -> Date {
    guard let text, let date = ISO8601DateFormatter().date(from: text) else {
      throw StorageError.sourceRejected("The \(download.source) release boundaries are invalid.")
    }
    return date
  }

  static func stage(_ download: SourceDownload) async throws -> StagedImport {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let (batch, received): (StagedImport, SourceDownload)
    if let source = AIXMSource(download) {
      (batch, received) = try await stageAIXM(download, source: source, in: directory)
    } else {
      (batch, received) = try await stageArchive(download, in: directory)
    }
    let versions = try batch.versions.map { version in
      guard version.effectiveFrom.ISO8601Format() == download.effectiveFrom,
        version.effectiveUntil?.ISO8601Format() == download.effectiveUntil
      else {
        throw StorageError.sourceRejected("Parsed source dates disagree with the checked release.")
      }
      var version = version
      version.validation = (version.validation ?? [:]).merging(
        ["download": try .encoded(received)], uniquingKeysWith: { _, new in new })
      return version
    }
    return StagedImport(versions: versions, records: batch.records)
  }

  /// Downloads a release of an AIXM source and parses it, with the validators of the copy received.
  private static func stageAIXM(
    _ download: SourceDownload, source: AIXMSource, in directory: URL
  ) async throws -> (StagedImport, SourceDownload) {
    guard let name = SourceName(rawValue: download.source),
      let cycle = AIRACCycle(identifier: download.cycle)
    else { throw StorageError.sourceRejected("AIXM release boundaries are invalid.") }
    let file = directory.appendingPathComponent("source.xml")
    let release: AIXMRelease
    do {
      let downloader = AIXMDownloader()
      release = try await downloader.release(of: source, for: cycle)
      try await downloader.download(release, to: file)
    } catch AIXMDownloadError.notPublished {
      throw StorageError.sourceRejected(
        "The \(source.name) data set for cycle \(cycle.identifier) is not published; check it again."
      )
    } catch {
      throw StorageError.sourceRejected("The source download failed: \(error.localizedDescription)")
    }
    var received = download
    received.etag = release.entityTag
    received.lastModified = release.lastModified.map(httpDate)
    let batch = try AIXMImporter.parse(
      file, release: .init(source: name, dataset: download.dataset ?? "", cycle: cycle))
    return (batch, received)
  }

  /// A date as an HTTP `Last-Modified` header spells it.
  private static func httpDate(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
    return formatter.string(from: date)
  }

  private static func stageArchive(
    _ download: SourceDownload, in directory: URL
  ) async throws -> (StagedImport, SourceDownload) {
    let (archive, received) = try await fetch(download, to: directory)
    let batch: StagedImport
    switch download.source {
    case "nasr": batch = try await NASRImporter.parse(archive)
    case "cifp":
      batch = try await CIFPImporter.parse(extract(archive, named: "FAACIFP18", to: directory))
    case "dof":
      batch = try await DOFImporter.parse(
        extract(archive, named: "DOF.DAT", to: directory),
        effectiveFrom: effectiveFrom(of: download), effectiveUntil: effectiveUntil(of: download))
    case "aircraft":
      batch = try await AircraftImporter.parse(
        directory: directory, release: download.cycle, publishedAt: effectiveFrom(of: download))
    case "ourairports":
      batch = try await OurAirportsImporter.parse(
        directory: directory, release: download.cycle, publishedAt: effectiveFrom(of: download))
    default: throw StorageError.invalidImport("Unknown source.")
    }
    return (batch, received)
  }

  /// Downloads the release and returns it with the validators of the copy received. The FAA's CDN
  /// serves identical copies with different validators, so only an aircraft snapshot, whose
  /// release time is its Last-Modified time, must match the checked validators; the other sources
  /// are checked against the dates parsed from their content.
  private static func fetch(
    _ download: SourceDownload, to directory: URL
  ) async throws -> (URL, SourceDownload) {
    guard let url = URL(string: download.url) else {
      throw StorageError.invalidImport("Invalid URL.")
    }
    let (destination, response) = try await retrieve(url, to: directory, named: fileName(download))
    var received = download
    received.etag = response.value(forHTTPHeaderField: "ETag")
    received.lastModified = response.value(forHTTPHeaderField: "Last-Modified")
    guard
      SourceName(rawValue: download.source)?.requiresExpiry != false
        || received.lastModified == download.lastModified
    else {
      throw StorageError.sourceRejected("The \(download.source) snapshot changed; check it again.")
    }
    if download.source == "ourairports" {
      for name in OurAirportsImporter.files where name != destination.lastPathComponent {
        let sibling = URL(string: SourceDiscovery.ourAirportsDirectory + name)
        _ = try await retrieve(sibling ?? url, to: directory, named: name)
      }
    }
    return (destination, received)
  }

  private static func fileName(_ download: SourceDownload) -> String {
    switch download.source {
    case "aircraft": "FAA.xlsx"
    case "ourairports": "airports.csv"
    default: "source.zip"
    }
  }

  private static func retrieve(
    _ url: URL, to directory: URL, named name: String
  ) async throws -> (URL, HTTPURLResponse) {
    let (temporary, response) = try await StorageError.rejectingSource(
      "The source download failed"
    ) { try await URLSession.shared.download(for: URLRequest(url: url, timeoutInterval: 240)) }
    defer { try? FileManager.default.removeItem(at: temporary) }
    guard let response = response as? HTTPURLResponse, response.statusCode == 200 else {
      throw StorageError.sourceRejected("The source download failed; check it again.")
    }
    let destination = directory.appendingPathComponent(name)
    try FileManager.default.moveItem(at: temporary, to: destination)
    return (destination, response)
  }

  private static func extract(
    _ archive: URL, named name: String, to directory: URL
  ) async throws -> Data {
    try Data(
      contentsOf: await extractedFile(
        in: archive, to: directory, matching: (name, { $0.uppercased() == name })))
  }

  /// Extracts the archive and returns its one file whose name satisfies `matching.predicate`;
  /// `matching.description` names the expected file in the error.
  private static func extractedFile(
    in archive: URL, to directory: URL, matching: (description: String, predicate: (String) -> Bool)
  ) async throws -> URL {
    let contents = directory.appendingPathComponent("extracted")
    try await StorageError.rejectingSource("The distribution could not be extracted") {
      try FileManager.default.unzipItem(at: archive, to: contents)
    }
    let files = FileManager.default.enumerator(at: contents, includingPropertiesForKeys: nil)
    let matches =
      files?.compactMap { $0 as? URL }.filter { matching.predicate($0.lastPathComponent) } ?? []
    guard matches.count == 1, let file = matches.first else {
      throw StorageError.sourceRejected(
        "Distribution must contain exactly one \(matching.description) file.")
    }
    return file
  }

  private static func revision(_ source: String) -> String {
    switch source {
    case "nasr": NASRImporter.revision
    case "cifp": CIFPImporter.revision
    case "dof": DOFImporter.revision
    case "ourairports": OurAirportsImporter.revision
    case "openaip": OpenAIPImporter.revision
    case "uk_aip", "uk_obstacles", "ofm": AIXMImporter.revision
    default: AircraftImporter.revision
    }
  }

  private static func allowedURL(_ url: String, source: String) -> Bool {
    let pattern: String
    switch source {
    case "nasr":
      pattern =
        #"^https://nfdc\.faa\.gov/webContent/28DaySub/extra/\d{2}_[A-Z][a-z]{2}_\d{4}_CSV\.zip$"#
    case "cifp": pattern = #"^https://aeronav\.faa\.gov/Upload_313-d/cifp/CIFP_\d{6}\.zip$"#
    case "dof": pattern = #"^https://aeronav\.faa\.gov/Obst_Data/DOF_\d{6}\.zip$"#
    case "ourairports": return url == SourceDiscovery.ourAirportsAirports
    case "openaip": return url == SourceDiscovery.openAIPExports
    case "uk_aip":
      pattern = #"^https://nats-uk\.ead-it\.com/[^?#]*/EG_AIP_DS_\d{8}_XML\.zip$"#
    case "uk_obstacles":
      pattern = #"^https://nats-uk\.ead-it\.com/[^?#]*/EG_OBS_DS_AREA1_FULL_\d{8}_XML\.zip$"#
    case "ofm":
      pattern =
        #"^https://snapshots\.openflightmaps\.org/live/\d{4}/ofmx/[a-z]+/latest/isolated/ofmx_[a-z]{2}\.ofmx$"#
    case "aircraft": return url == SourceDiscovery.aircraftWorkbook
    default: return false
    }
    return url.range(of: pattern, options: .regularExpression) != nil
  }
}
