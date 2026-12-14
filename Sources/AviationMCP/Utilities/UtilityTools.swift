import MCP

/// Runs the tools that compute from published data rather than search it.
struct UtilityTools: Sendable {
  let store: AviationStore

  func call(_ tool: ToolDefinition, _ arguments: ToolArguments) async throws -> ToolResult {
    switch tool {
    case .convertCoordinates: try GeometryTools.convert(arguments)
    case .computeGeometry: try await GeometryTools(database: store.database).compute(arguments)
    case .magneticVariation: try await MagneticVariationTool(store: store).call(arguments)
    case .getDaylight: try await DaylightTool(store: store).call(arguments)
    default: throw MCPError.invalidParams("\(tool.rawValue) is not a utility tool")
    }
  }
}
