import MCP

/// Runs the tools that compute from published data rather than search it.
struct UtilityTools: Sendable {
  let store: AviationStore
  let weather: WeatherService

  func call(_ tool: ToolDefinition, _ arguments: ToolArguments) async throws -> ToolResult {
    switch tool {
    case .convertCoordinates: try GeometryTools.convert(arguments)
    case .computeGeometry: try await GeometryTools(database: store.database).compute(arguments)
    case .magneticVariation: try await MagneticVariationTool(store: store).call(arguments)
    case .getDaylight: try await DaylightTool(store: store).call(arguments)
    case .runwayWind: try await RunwayWindTool(store: store, weather: weather).call(arguments)
    case .atmosphere: try await AtmosphereTool(store: store, weather: weather).call(arguments)
    case .holdingEntry: try await HoldingEntryTool(store: store).call(arguments)
    case .coldTemperatureCorrection:
      try await ColdTemperatureTool(store: store, weather: weather).call(arguments)
    default: throw MCPError.invalidParams("\(tool.rawValue) is not a utility tool")
    }
  }
}
