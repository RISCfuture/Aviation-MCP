import Foundation
import MCP
import Vapor

/// The HTTP request and JSON-RPC message a tool call is running for, available to code the
/// gateway invokes.
struct ToolCallContext: Sendable {
  /// The context of the tool call running in the current task, if any.
  @TaskLocal static var current: ToolCallContext?

  /// The time kept before ``deadline`` to store what was fetched and answer.
  private static let answerReserve: Duration = .seconds(2)

  /// When a fetch for the current tool call should give up so the call can still answer, if the
  /// call has a deadline.
  static var fetchDeadline: ContinuousClock.Instant? {
    current?.deadline?.advanced(by: .zero - answerReserve)
  }

  /// The `Fly-Request-Id` header, which identifies the request in Fly's logs.
  let flyRequestID: String?
  /// The most UTF-8 bytes of a JSON-RPC ID that logs and reports carry.
  static let jsonrpcIDLimit = 128

  /// The `id` of the JSON-RPC message being handled, without newlines or control characters and
  /// cut to ``jsonrpcIDLimit`` bytes; `nil` if nothing printable remains.
  var jsonrpcID: String?
  /// When the gateway stops waiting for the call and answers with a timeout.
  var deadline: ContinuousClock.Instant?
  /// The request's logger, carrying the Fly request ID as metadata.
  let logger: Logger
}

extension ToolCallContext {
  init(_ request: Vapor.Request, deadline: ContinuousClock.Instant? = nil) {
    let flyRequestID = request.headers.first(name: "Fly-Request-Id")
    var logger = request.logger
    flyRequestID.map { logger[metadataKey: "fly_request_id"] = .string($0) }
    self.init(flyRequestID: flyRequestID, deadline: deadline, logger: logger)
  }

  /// This context for the single JSON-RPC message `body`.
  func handling(_ body: Data?) -> ToolCallContext {
    var context = self
    context.jsonrpcID = body.flatMap(Self.messageID).flatMap {
      Self.printable($0, limit: Self.jsonrpcIDLimit)
    }
    return context
  }

  private static func messageID(_ body: Data) -> String? {
    switch (try? JSONDecoder().decode([String: Value].self, from: body))?["id"] {
    case .string(let id): id
    case .int(let id): String(id)
    default: nil
    }
  }

  /// `text` without newlines or control characters, cut to `limit` UTF-8 bytes; `nil` if nothing
  /// printable remains.
  static func printable(_ text: String, limit: Int) -> String? {
    let visible = text.filter { !$0.isNewline && !$0.unicodeScalars.contains(where: isControl) }
    guard !visible.isEmpty else { return nil }
    return ToolCallLog.truncated(visible, toBytes: limit)
  }

  private static func isControl(_ scalar: Unicode.Scalar) -> Bool {
    scalar.properties.generalCategory == .control
  }
}
