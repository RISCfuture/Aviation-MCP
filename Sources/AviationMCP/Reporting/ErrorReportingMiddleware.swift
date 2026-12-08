import Vapor

/// Reports defects that become HTTP 5xx responses and logs rejected requests.
struct ErrorReportingMiddleware: AsyncMiddleware {
  let reporter: any ErrorReporter

  func respond(to request: Request, chainingTo next: any AsyncResponder) async throws -> Response {
    let call = ToolCallContext(request)
    let response: Response
    do {
      response = try await next.respond(to: request)
    } catch {
      handle(error, for: request, call: call)
      throw error
    }
    if response.status.code >= 400 {
      var metadata: Logger.Metadata = [
        "status": "\(response.status.code)", "path": "\(request.url.path)"
      ]
      if let reason = Self.rejectionReason(of: response) { metadata["reason"] = "\(reason)" }
      call.logger.notice("request rejected", metadata: metadata)
    }
    return response
  }

  /// The longest `reason` logged for a returned rejection, in UTF-8 bytes.
  private static let reasonLimit = 200

  /// Why a returned response rejected the request: its JSON-RPC `error.message`, or an admission
  /// body's `error` followed by its `budget`. Nil when the body is neither.
  static func rejectionReason(of response: Response) -> String? {
    guard
      let data = response.body.data,
      let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { return nil }
    let reason =
      (body["error"] as? [String: Any])?["message"] as? String
      ?? (body["error"] as? String).map {
        [$0, body["budget"] as? String].compactMap { $0 }.joined(separator: " ")
      }
    return reason.map { ToolCallLog.truncated($0, toBytes: reasonLimit) }
  }

  private func handle(_ error: any Error, for request: Request, call: ToolCallContext) {
    let abort = error as? any AbortError
    let status = abort?.status ?? .internalServerError
    var metadata: Logger.Metadata = ["status": "\(status.code)", "path": "\(request.url.path)"]
    abort.map { metadata["reason"] = "\($0.reason)" }
    call.logger.notice("request rejected", metadata: metadata)
    if status.code >= 500 && DefectClassification.isDefect(error) {
      let context = ["path": request.url.path, "fly_request_id": call.flyRequestID]
      reporter.report(
        error, tags: ["status": "\(status.code)"], context: context.compactMapValues(\.self))
    }
  }
}
