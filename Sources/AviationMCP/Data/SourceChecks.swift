import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

enum SourceChecks {
  /// How many times a request is attempted before a transient failure is reported.
  private static let maxAttempts = 3
  private static let retryDelay: Duration = .seconds(15)
  private static let requestTimeout: TimeInterval = 45
  private static let transientURLErrors: Set<Int> = Set(
    [
      URLError.Code.timedOut, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost,
      .dnsLookupFailed, .notConnectedToInternet
    ].map(\.rawValue))

  private static func checkOpenFlightmaps(at instant: Date) async throws -> [SourceDownload] {
    var downloads: [SourceDownload] = []
    for region in SourceDiscovery.openFlightmapsRegions {
      downloads += try await check("ofm/\(region)", at: instant)
    }
    return downloads
  }

  private static func obstacleCandidates(at instant: Date) async throws -> [SourceDownload] {
    let (data, _) = try await request(SourceDiscovery.obstacleSchedule, method: "GET")
    guard let html = String(data: data, encoding: .utf8) else {
      throw SourceDiscoveryError("FAA DOF schedule is not UTF-8.")
    }
    return try SourceDiscovery.obstacles(html, at: instant)
  }

  /// Checks the downloads of a source, named `ofm/<region>` for one open flightmaps region or
  /// `ofm` for all of them.
  static func check(_ source: String, at instant: Date = .now) async throws -> [SourceDownload] {
    if source == "ofm" { return try await checkOpenFlightmaps(at: instant) }
    if source == "openaip" { return [try await openAIP()] }
    let candidates: [SourceDownload]
    switch source {
    case "nasr", "cifp":
      candidates = try SourceDiscovery.navigation(source, at: instant)
    case "dof": candidates = try await obstacleCandidates(at: instant)
    case "aircraft":
      candidates = [
        try SourceDiscovery.aircraft(
          lastModified: await lastModified(of: SourceDiscovery.aircraftWorkbook))
      ]
    case "ourairports":
      candidates = [
        try SourceDiscovery.ourAirports(
          lastModified: await lastModified(of: SourceDiscovery.ourAirportsAirports))
      ]
    default:
      candidates = try await aixmCandidates(source, at: instant)
    }
    var available: [SourceDownload] = []
    for var candidate in candidates {
      let (_, response) = try await request(candidate.url, method: "HEAD", allowMissing: true)
      if response.statusCode == 404, candidate.effectiveFrom > instant.ISO8601Format() { continue }
      guard [200, 206].contains(response.statusCode) else {
        throw SourceDiscoveryError("Source \(candidate.url) returned HTTP \(response.statusCode).")
      }
      candidate.etag = response.value(forHTTPHeaderField: "ETag")
      candidate.lastModified = response.value(forHTTPHeaderField: "Last-Modified")
      available.append(candidate)
    }
    return available
  }

  /// The timestamp of the snapshot at `address`, which a source without published release dates
  /// supplies as its only version.
  private static func lastModified(of address: String) async throws -> String {
    let (_, response) = try await request(address, method: "HEAD")
    guard let modified = response.value(forHTTPHeaderField: "Last-Modified") else {
      throw SourceDiscoveryError("Source \(address) has no snapshot timestamp.")
    }
    return modified
  }

  /// Walks the paged listing of OpenAIP's export bucket. A listing that repeats a continuation
  /// token is rejected rather than followed forever.
  private static func openAIP() async throws -> SourceDownload {
    var pages: [String] = []
    var seenTokens: Set<String> = []
    var token: String?
    repeat {
      let (data, _) = try await request(
        SourceDiscovery.openAIPListing(continuationToken: token), method: "GET")
      guard let page = String(data: data, encoding: .utf8) else {
        throw SourceDiscoveryError("OpenAIP export listing is not UTF-8.")
      }
      pages.append(page)
      token = try SourceDiscovery.openAIPContinuation(page)
      if let token, !seenTokens.insert(token).inserted {
        throw SourceDiscoveryError("OpenAIP export listing repeated a continuation token.")
      }
    } while token != nil
    return try SourceDiscovery.openAIP(listingPages: pages)
  }

  private static func aixmCandidates(
    _ source: String, at instant: Date
  ) async throws -> [SourceDownload] {
    switch source {
    case "uk_aip", "uk_obstacles":
      let (data, _) = try await request(SourceDiscovery.natsDataSetsPage, method: "GET")
      guard let html = String(data: data, encoding: .utf8) else {
        throw SourceDiscoveryError("The NATS data sets page is not UTF-8.")
      }
      return try SourceDiscovery.nats(source, page: html, at: instant)
    case _ where source.hasPrefix("ofm/"):
      return try SourceDiscovery.openFlightmaps(
        region: String(source.dropFirst("ofm/".count)), at: instant)
    default:
      throw SourceDiscoveryError("Unknown source: \(source).")
    }
  }

  /// Requests `address`, retrying timeouts, dropped connections and server errors.
  private static func request(
    _ address: String, method: String, allowMissing: Bool = false, attempt: Int = 1
  ) async throws -> (Data, HTTPURLResponse) {
    do {
      return try await attemptRequest(address, method: method, allowMissing: allowMissing)
    } catch let error where attempt < maxAttempts && isTransient(error) {
      try await Task.sleep(for: retryDelay)
      return try await request(
        address, method: method, allowMissing: allowMissing, attempt: attempt + 1)
    }
  }

  private static func isTransient(_ error: any Error) -> Bool {
    if let error = error as? ServerError { return error.isTransient }
    let error = error as NSError
    return error.domain == NSURLErrorDomain && transientURLErrors.contains(error.code)
  }

  private static func attemptRequest(
    _ address: String, method: String, allowMissing: Bool, rangeProbe: Bool = false
  ) async throws -> (Data, HTTPURLResponse) {
    guard let url = URL(string: address) else { throw SourceDiscoveryError("Invalid source URL.") }
    var request = URLRequest(url: url, timeoutInterval: requestTimeout)
    request.httpMethod = method
    if rangeProbe { request.setValue("bytes=0-0", forHTTPHeaderField: "Range") }
    let (data, response) = try await URLSession.shared.data(for: request)
    guard let response = response as? HTTPURLResponse else {
      throw SourceDiscoveryError("Source did not return HTTP metadata: \(address).")
    }
    if method == "HEAD", [405, 501, 503].contains(response.statusCode) {
      return try await attemptRequest(
        address, method: "GET", allowMissing: allowMissing, rangeProbe: true)
    }
    guard
      response.statusCode == 200 || (rangeProbe && response.statusCode == 206)
        || (allowMissing && response.statusCode == 404)
    else {
      throw ServerError(address: address, statusCode: response.statusCode)
    }
    return (data, response)
  }
}

/// A source server answered with an unexpected HTTP status.
private struct ServerError: LocalizedError {
  let address: String
  let statusCode: Int

  var errorDescription: String? { "Source check failed for \(address): HTTP \(statusCode)." }

  /// Whether the status is a server-side failure that a later attempt may not repeat.
  var isTransient: Bool { (500..<600).contains(statusCode) }
}
