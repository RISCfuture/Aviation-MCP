import AsyncKit
import Foundation
import MCP

struct ToolCatalog: Sendable {
  private static let unreachableRetrySeconds: TimeInterval = 5

  let store: AviationStore
  let groups: Set<DomainGroup>
  let weather: WeatherService
  let notams: NOTAMQueries?
  var terrain: TerrainService?
  var reporter: any ErrorReporter = DisabledErrorReporter()

  var tools: [Tool] {
    ToolDefinition.allCases.filter { groups.contains($0.group) }.map(\.tool)
  }

  func call(_ parameters: CallTool.Parameters) async throws -> CallTool.Result {
    guard let tool = ToolDefinition(rawValue: parameters.name), groups.contains(tool.group) else {
      throw MCPError.invalidParams("Unknown or disabled tool")
    }
    do {
      let arguments = try ToolSchemas.validated(ToolArguments(parameters.arguments), for: tool)
      return try ResultPresenter.finish(try await execute(tool, arguments: arguments)).response()
    } catch let error as TerrainFailure {
      return try Self.failure("terrain_unavailable", message: error.reason)
    } catch let error as WeatherFailure {
      var details = try Value.encoded(error).objectValue ?? [:]
      details["code"] = "weather_unavailable"
      return try ToolResult(
        results: [], completeness: "unavailable",
        rateLimits: try error.rateLimits.map(Value.encoded), error: .object(details)
      ).response()
    } catch let error as ToolInputError {
      return try Self.failure("invalid_argument", message: error.reason)
    } catch MCPError.invalidParams(let message) {
      return try Self.failure("invalid_argument", message: message ?? "Invalid arguments.")
    } catch StorageError.expiredCursor {
      return try Self.failure(
        "cursor_expired", message: StorageError.expiredCursor.failureReason ?? "")
    } catch let error as StorageError {
      return try Self.failure(
        "data_unavailable", message: error.failureReason ?? "Data unavailable")
    } catch is CancellationError {
      throw CancellationError()
    } catch let error as MCPError {
      throw error
    } catch {
      return try Self.unexpectedFailure(
        error, tool: parameters.name, arguments: parameters.arguments, reporter: reporter)
    }
  }

  /// Returns the failure shown to clients for an error no specific clause handles: a retryable
  /// `temporarily_unavailable` while a database is unreachable, otherwise a generic
  /// `service_failure`, reporting `error` when it is a defect.
  static func unexpectedFailure(
    _ error: any Error, tool: String, arguments: [String: Value]?, reporter: any ErrorReporter
  ) throws -> CallTool.Result {
    if isDatabaseUnreachable(error) {
      return try failure(
        "temporarily_unavailable", message: "The database is temporarily unavailable.",
        retryAt: .now.addingTimeInterval(unreachableRetrySeconds))
    }
    if DefectClassification.isDefect(error) {
      reporter.report(error, tags: ["tool": tool], context: reportContext(arguments: arguments))
    }
    return try failure("service_failure", message: "The request could not be completed.")
  }

  private static func isDatabaseUnreachable(_ error: any Error) -> Bool {
    error is ConnectionPoolTimeoutError || SQLConnectionAcquisition.isTransient(error)
  }

  private static func reportContext(arguments: [String: Value]?) -> [String: String] {
    let call = ToolCallContext.current
    let fields = [
      "fly_request_id": call?.flyRequestID, "jsonrpc_id": call?.jsonrpcID,
      "arguments": ToolCallLog.encodedArguments(arguments)
    ]
    return fields.compactMapValues(\.self)
  }

  private static func failure(
    _ code: String, message: String, retryAt: Date? = nil
  ) throws -> CallTool.Result {
    var error: [String: Value] = ["code": .string(code), "message": .string(message)]
    error["retryAt"] = retryAt.map { .string($0.ISO8601Format()) }
    return try ToolResult(results: [], completeness: "unavailable", error: .object(error))
      .response()
  }

  private func execute(
    _ tool: ToolDefinition, arguments: ToolArguments
  ) async throws -> ToolResult {
    switch tool {
    case .getDataStatus: return try await status()
    case .queryTerrain: return try await queryTerrain(arguments)
    case .convertCoordinates, .computeGeometry, .magneticVariation, .getDaylight, .runwayWind,
      .atmosphere, .coldTemperatureCorrection, .holdingEntry:
      return try await UtilityTools(store: store, weather: weather).call(tool, arguments)
    case .resolveRoute: return try await RouteResolver(store: store).resolve(arguments)
    case .parseWeather: return try await WeatherParsing.parse(arguments)
    case .getWeather: return try await weather.weather(WeatherQuery(arguments: arguments))
    case .queryWeatherHazards: return try await weather.hazards(arguments)
    case .queryNOTAMs: return try await queryNOTAMs(arguments)
    case .aircraftCatalog, .takeoffPerformance, .landingPerformance, .climbProfile,
      .takeoffLimits, .sf50TakeoffPerformance, .sf50LandingPerformance, .sf50ClimbProfile,
      .sf50TakeoffLimits:
      return try await PerformanceTools(store: store, weather: weather).call(tool, arguments)
    case .findAirports, .getAirport, .findNavigation, .getAirway, .findRoutes, .queryAirspace,
      .findProcedures, .getProcedure, .queryObstacles, .getAircraft:
      return try await periodic(tool, arguments: arguments)
    }
  }

  private func queryTerrain(_ arguments: ToolArguments) async throws -> ToolResult {
    guard let terrain else { throw TerrainFailure(reason: "Terrain is not configured.") }
    return try await terrain.query(arguments)
  }

  private func queryNOTAMs(_ arguments: ToolArguments) async throws -> ToolResult {
    guard let notams else {
      throw StorageError.invalidImport("The NOTAM database is not configured.")
    }
    return try await notams.search(arguments, area: NOTAMArea.resolve(arguments, store: store))
  }

  private func periodic(
    _ tool: ToolDefinition, arguments: ToolArguments
  ) async throws -> ToolResult {
    let kinds = try arguments.strings("kinds") ?? tool.kinds
    guard !kinds.isEmpty, Set(kinds).isSubset(of: Set(tool.kinds)) else {
      throw MCPError.invalidParams("Unsupported record kinds")
    }
    var values = arguments.values
    if tool == .queryObstacles, values["order"] == nil { values["order"] = "highest" }
    // ProcedureExpansion selects the transition, so it can list every published one.
    if tool == .getProcedure { values["transition"] = nil }
    let result = try await PeriodicQueries(store: store).search(
      kinds: kinds, sources: [], arguments: ToolArguments(values))
    return try shape(result, for: tool, arguments: arguments)
  }

  private func shape(
    _ found: ToolResult, for tool: ToolDefinition, arguments: ToolArguments
  ) throws -> ToolResult {
    var result = found
    switch tool {
    case .getAirway: result = try AirwayExpansion.apply(result, arguments: arguments)
    case .getProcedure:
      result = try ProcedureExpansion.apply(
        result, transition: arguments.string("transition"),
        includeGeometry: arguments.boolean("include_geometry") ?? false)
    case .findProcedures:
      result.results = result.results.map {
        ProcedureSummary.summary($0, keeping: ResultPresenter.provenanceFields)
      }
    default: break
    }
    if [.getAirport, .getAirway, .getProcedure].contains(tool), result.results.count > 1 {
      result.completeness = "partial"
      result.warnings.append(
        "The identifier matches several records; call again with record_id set to one candidate's id."
      )
    }
    return result
  }

  private func status() async throws -> ToolResult {
    let snapshot = try await store.snapshot()
    var values: [Value] = try SourceName.allCases.map { try Self.status(of: $0, in: snapshot) }
    if groups.contains(.terrain) {
      values.append(
        try await store.database.withReadOnlySQLTransaction {
          try await TerrainCatalog(database: $0).status()
        })
    }
    let versions = snapshot.ranked.values.map(\.version) + Array(snapshot.next.values)
    let warnings = versions.flatMap(\.coverageWarnings) + snapshot.notices(for: versions)
    return ToolResult(
      results: values,
      sources: SourceName.allCases.compactMap { snapshot.partitions(of: $0).first }.map {
        SourceStamp($0)
      },
      completeness: warnings.isEmpty ? "complete" : "partial", warnings: warnings)
  }

  /// A source's standing: its best partition's status, `unavailable` when it has none, and a
  /// `datasets` entry for each partition of a partitioned source.
  private static func status(of source: SourceName, in snapshot: SourceSnapshot) throws -> Value {
    let partitions = snapshot.partitions(of: source)
    var value: [String: Value] = ["source": .string(source.rawValue)]
    guard let best = partitions.first else {
      value["status"] = "unavailable"
      value["reason"] = snapshot.unavailability(of: source).map(Value.string)
      value["nextVersion"] = try snapshot.next[SourcePartition(source)].map {
        try .encoded(SourceProvenance($0))
      }
      return .object(value)
    }
    value["status"] = .string(best.status.rawValue)
    value["coverage"] =
      partitions.contains { $0.version.parseErrorCount > 0 } ? "partial" : "complete"
    value["version"] = try .encoded(SourceProvenance(best.version))
    value["reason"] = snapshot.unavailability(of: source).map(Value.string)
    value["nextVersion"] = try snapshot.next.values.filter { $0.source == source }
      .min { $0.effectiveFrom < $1.effectiveFrom }.map { try .encoded(SourceProvenance($0)) }
    if source.partitioned {
      value["datasets"] = .array(try partitions.map { try datasetStatus($0, in: snapshot) })
    }
    return .object(value)
  }

  private static func datasetStatus(_ ranked: RankedVersion, in snapshot: SourceSnapshot) throws
    -> Value
  {
    var value: [String: Value] = [
      "dataset": .string(ranked.version.dataset), "status": .string(ranked.status.rawValue),
      "version": try .encoded(SourceProvenance(ranked.version))
    ]
    value["nextVersion"] = try snapshot.next[ranked.version.partition].map {
      try .encoded(SourceProvenance($0))
    }
    return .object(value)
  }
}
