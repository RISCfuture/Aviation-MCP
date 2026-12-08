import MCP

extension ToolSchemas {
  /// Renames the aliases agents commonly guess to the tool's canonical argument names, then
  /// checks the result against the tool's schema. Throws if an alias and its canonical name are
  /// both supplied.
  static func validated(_ arguments: ToolArguments, for tool: ToolDefinition) throws
    -> ToolArguments
  {
    let normalized = try normalize(arguments, for: tool)
    try validate(normalized, for: tool)
    return normalized
  }

  private static func normalize(_ arguments: ToolArguments, for tool: ToolDefinition) throws
    -> ToolArguments
  {
    var values = arguments.values
    for (alias, canonical) in tool.argumentAliases {
      guard let value = values.removeValue(forKey: alias) else { continue }
      guard values[canonical] == nil else {
        throw MCPError.invalidParams(
          "\(tool.rawValue) received both \(alias) and \(canonical), which are the same "
            + "argument; pass only \(canonical).")
      }
      values[canonical] = value
    }
    return ToolArguments(values)
  }

  private static func validate(_ arguments: ToolArguments, for tool: ToolDefinition) throws {
    let accepted = tool.parameters
    let unknown = arguments.values.keys.filter { accepted[$0] == nil }.sorted()
    guard unknown.isEmpty else {
      throw MCPError.invalidParams(
        "\(tool.rawValue) does not accept \(unknown.joined(separator: ", ")); "
          + "it accepts \(accepted.keys.sorted().joined(separator: ", "))."
          + recordIDHint(for: unknown, tool: tool))
    }
    for key in tool.requiredParameters where !isSupplied(key, in: arguments, for: tool) {
      throw MCPError.invalidParams("\(tool.rawValue) requires \(key).")
    }
  }

  /// A record_id selects one record by itself, so it stands in for the identifier.
  private static func isSupplied(
    _ key: String, in arguments: ToolArguments, for tool: ToolDefinition
  )
    -> Bool
  {
    arguments.values[key] != nil
      || (key == "identifier" && tool.acceptsRecordID
        && arguments.values["record_id"]?.stringValue != nil)
  }

  private static func recordIDHint(for unknown: [String], tool: ToolDefinition) -> String {
    guard tool.acceptsRecordID, unknown.contains(where: { $0 == "id" || $0.hasSuffix("_id") })
    else { return "" }
    return " To select a record from an earlier result, pass that result's id as record_id."
  }
}

extension ToolDefinition {
  /// Argument names agents guess, mapped to the canonical names the tool accepts. They are not
  /// advertised in the tool's schema.
  var argumentAliases: [String: String] {
    var aliases: [String: String] = [:]
    if acceptsRecordID { aliases["id"] = "record_id" }
    if self == .getAirport { aliases["airport"] = "identifier" }
    return aliases
  }

  var acceptsRecordID: Bool { parameters["record_id"] != nil }
}
