import Foundation
import MCP

struct ToolArguments: Sendable {
  let values: [String: Value]

  init(_ values: [String: Value]? = nil) {
    self.values = values ?? [:]
  }

  func string(_ name: String, required: Bool = false) throws -> String? {
    guard let value = values[name] else {
      if required { throw MCPError.invalidParams("Missing \(name)") }
      return nil
    }
    guard let text = value.stringValue, !text.isEmpty, text.utf8.count <= 16_384 else {
      throw MCPError.invalidParams("\(name) must be a nonempty bounded string")
    }
    return text
  }

  func number(_ name: String, default fallback: Double? = nil, range: ClosedRange<Double>) throws
    -> Double?
  {
    guard let value = values[name] else { return fallback }
    let number = Self.number(value)
    guard let number, number.isFinite else {
      throw MCPError.invalidParams("\(name) must be a finite number")
    }
    guard range.contains(number) else {
      throw MCPError.invalidParams(
        "\(name) must be between \(Self.format(range.lowerBound)) and "
          + "\(Self.format(range.upperBound)); got \(Self.format(number))")
    }
    return number
  }

  /// Parses the argument `name` as an array of `[longitude, latitude]` pairs.
  ///
  /// - Parameters:
  ///   - name: The argument holding the pairs.
  ///   - count: The allowed number of pairs.
  /// - Returns: The validated pairs, unchanged.
  /// - Throws: `MCPError.invalidParams` naming the argument when the count is out of bounds, an
  ///   element is not a pair, or a coordinate is out of range. A pair that looks like
  ///   `[latitude, longitude]` gets a message saying so.
  func coordinatePairs(_ name: String, count: ClosedRange<Int>) throws -> [Value] {
    guard let points = values[name]?.arrayValue, count.contains(points.count) else {
      throw MCPError.invalidParams(
        "\(name) must contain \(count.lowerBound) to \(count.upperBound) "
          + "[longitude, latitude] pairs")
    }
    for point in points {
      guard let pair = point.arrayValue, pair.count == 2 else {
        throw MCPError.invalidParams("\(name) must contain only [longitude, latitude] pairs")
      }
      try Self.rejectSwappedPair(pair, in: name)
      _ = try ToolArguments(["longitude": pair[0], "latitude": pair[1]]).coordinate()
    }
    return points
  }

  private static func rejectSwappedPair(_ pair: [Value], in name: String) throws {
    guard let first = number(pair[0]), let second = number(pair[1]), abs(first) <= 90,
      abs(second) > 90
    else { return }
    throw MCPError.invalidParams(
      "\(name) pair [\(format(first)), \(format(second))] looks like [latitude, longitude]; "
        + "pairs must be [longitude, latitude]")
  }

  private static func number(_ value: Value) -> Double? {
    value.doubleValue ?? value.intValue.map(Double.init)
  }

  private static func format(_ number: Double) -> String {
    number.formatted(
      .number.grouping(.never).precision(.fractionLength(0...6)).locale(
        Locale(identifier: "en_US_POSIX")))
  }

  func instant(_ name: String, default fallback: Date? = nil) throws -> Date? {
    guard let text = try string(name) else { return fallback }
    guard let date = ISO8601Timestamp.parse(text) else {
      throw MCPError.invalidParams("\(name) must be an ISO 8601 date with a timezone")
    }
    return date
  }

  func limit() throws -> Int {
    let value = try number("limit", default: 50, range: 1...200) ?? 50
    guard value.rounded() == value else { throw MCPError.invalidParams("limit must be an integer") }
    return Int(value)
  }

  func boolean(_ name: String) throws -> Bool? {
    guard let raw = values[name] else { return nil }
    guard let value = raw.boolValue else {
      throw MCPError.invalidParams("\(name) must be a boolean")
    }
    return value
  }

  func coordinate() throws -> (latitude: Double, longitude: Double)? {
    let latitude = try number("latitude", range: -90...90)
    let longitude = try number("longitude", range: -180...180)
    if latitude == nil && longitude == nil { return nil }
    guard let latitude, let longitude else {
      throw MCPError.invalidParams("Both latitude and longitude are required")
    }
    return (latitude, longitude)
  }

  func strings(_ name: String) throws -> [String]? {
    guard let raw = values[name] else { return nil }
    guard let array = raw.arrayValue, array.count <= 20 else {
      throw MCPError.invalidParams("\(name) must be a bounded array")
    }
    return try array.map {
      guard let value = $0.stringValue else {
        throw MCPError.invalidParams("\(name) must contain strings")
      }
      return value
    }
  }
}

/// Well-formed arguments that name something the published data doesn't contain.
struct ToolInputError: LocalizedError {
  let reason: String

  var errorDescription: String? { "The tool arguments could not be satisfied." }
  var failureReason: String? { reason }
}

extension Value {
  static func encoded(_ value: some Encodable) throws -> Self {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    return try JSONDecoder().decode(Self.self, from: encoder.encode(value))
  }
}
