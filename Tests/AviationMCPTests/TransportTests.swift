import Foundation
import MCP
import Testing
import Vapor
import VaporTesting

@testable import AviationMCP

@Suite
struct `Isolated HTTP requests` {
  @Test
  func `trusts only fresh edge signatures bound to the client address`() {
    let identity = EdgeClientIdentity(secret: "terrain-proxy-test-secret-32-bytes")
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var headers = HTTPHeaders([
      ("X-Aviation-Client-IP", "192.0.2.1"),
      ("X-Aviation-Client-Time", "1800000000"),
      ("X-Aviation-Client-Signature", "uLwsO1Ljka1wmuEc48hVEmpqDsxER7Yw67qSYGgsfss=")
    ])
    #expect(identity.verifiedIP(headers: headers, now: now) == "192.0.2.1")
    #expect(identity.verifiedIP(headers: headers, now: now.addingTimeInterval(61)) == nil)
    #expect(identity.verifiedIP(headers: headers, now: now.addingTimeInterval(-61)) == nil)
    #expect(EdgeClientIdentity(secret: nil).verifiedIP(headers: headers, now: now) == nil)
    headers.replaceOrAdd(name: "X-Aviation-Client-IP", value: "192.0.2.2")
    #expect(identity.verifiedIP(headers: headers, now: now) == nil)
    headers.replaceOrAdd(name: "X-Aviation-Client-Time", value: "nan")
    #expect(identity.verifiedIP(headers: headers, now: now) == nil)
  }

  @Test
  func `keeps concurrent calls with identical IDs isolated`() async throws {
    try await withApp { app in
      let gateway = MCPGateway(
        origins: ["https://aviation.example"],
        timeout: .seconds(2),
        tools: [
          Tool(name: "echo", description: "Echo an input", inputSchema: .object(["type": "object"]))
        ]
      ) { parameters in
        try await Task.sleep(for: .milliseconds(20))
        return CallTool.Result(content: [
          .text(
            text: parameters.arguments?["value"]?.stringValue ?? "missing",
            annotations: nil,
            _meta: nil
          )
        ])
      }
      gateway.register(on: app)
      try await withThrowingTaskGroup(of: Void.self) { group in
        for index in 0..<20 {
          group.addTask {
            try await app.testing().test(.POST, "/mcp") { request in
              request.headers = Self.headers
              request.body = ByteBuffer(
                string: """
                  {"jsonrpc":"2.0","id":1,"method":"tools/call",
                  "params":{"name":"echo","arguments":{"value":"client-\(index)"}}}
                  """
              )
            } afterResponse: { response in
              #expect(response.status == .ok)
              let payload = try JSONDecoder().decode(
                RPCReply.self,
                from: Data(response.body.readableBytesView)
              )
              #expect(payload.id == 1)
              #expect(payload.result.content.first?.text == "client-\(index)")
            }
          }
        }
        try await group.waitForAll()
      }
    }
  }

  @Test
  func `shows a tool error and the serialized result in text content`() async throws {
    let failure = ToolResult(
      results: [], completeness: "unavailable",
      error: .object([
        "code": "weather_unavailable", "reason": "No report covers the requested time.",
        "providers": [
          ["provider": "awc", "reason": "Budget exhausted.", "retryAt": "2026-10-31T09:00:00Z"]
        ]
      ]))
    try await withApp { app in
      MCPGateway(
        origins: ["https://aviation.example"], timeout: .seconds(2),
        tools: [Tool(name: "weather", description: "Weather", inputSchema: ["type": "object"])]
      ) { _ in try failure.response() }.register(on: app)
      try await app.testing().test(.POST, "/mcp") { request in
        request.headers = Self.headers
        request.body = ByteBuffer(
          string: """
            {"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"weather"}}
            """
        )
      } afterResponse: { response in
        let reply = try JSONDecoder().decode(
          RPCReply.self, from: Data(response.body.readableBytesView))
        let texts = reply.result.content.map(\.text)
        #expect(
          texts.first == """
            Error weather_unavailable: No report covers the requested time.
            awc: Budget exhausted. Retry after 2026-10-31T09:00:00Z.
            """)
        let serialized = try JSONDecoder().decode(Value.self, from: Data((texts.last ?? "").utf8))
        #expect(serialized.objectValue?["error"]?.objectValue?["code"] == "weather_unavailable")
      }
    }
  }

  @Test
  func `initializes without negotiating unsupported experimental capabilities`() async throws {
    try await withApp { app in
      MCPGateway(origins: [], timeout: .seconds(2), tools: []) { _ in
        CallTool.Result(content: [])
      }.register(on: app)
      try await app.testing().test(.POST, "/mcp") { request in
        request.headers = ["Content-Type": "application/json", "Accept": "application/json"]
        request.body = ByteBuffer(
          string: """
            {"jsonrpc":"2.0","id":"initialization","method":"initialize","params":{
              "protocolVersion":"2025-11-25","clientInfo":{"name":"review-client","version":"1"},
              "capabilities":{"experimental":{"example":{"enabled":true}},"roots":{"listChanged":true}}
            }}
            """
        )
      } afterResponse: { response in
        #expect(response.status == .ok)
        let reply = try JSONDecoder().decode(
          Value.self, from: Data(response.body.readableBytesView))
        #expect(reply.objectValue?["id"] == "initialization")
        #expect(reply.objectValue?["error"] == nil)
        let result = try #require(reply.objectValue?["result"]?.objectValue)
        #expect(result["protocolVersion"] == "2025-11-25")
        #expect(result["capabilities"]?.objectValue?["experimental"] == nil)
      }
    }
  }

  @Test
  func `validates origins protocol and request size`() async throws {
    try await withApp { app in
      MCPGateway(origins: ["https://aviation.example"], timeout: .seconds(2), tools: []) { _ in
        CallTool.Result(content: [])
      }.register(on: app)
      for (header, value, expected) in [
        ("Origin", "https://untrusted.example", HTTPStatus.forbidden),
        ("MCP-Protocol-Version", "invalid", HTTPStatus.badRequest)
      ] {
        try await app.testing().test(.POST, "/mcp") { request in
          request.headers = Self.headers
          request.headers.replaceOrAdd(name: header, value: value)
          request.body = ByteBuffer(
            string: """
              {"jsonrpc":"2.0","id":1,"method":"tools/list"}
              """
          )
        } afterResponse: { response in
          #expect(response.status == expected)
        }
      }
      try await app.testing().test(.POST, "/mcp") { request in
        request.headers = Self.headers
        request.body = ByteBuffer(string: String(repeating: "x", count: 1_048_577))
      } afterResponse: { response in
        #expect(response.status == .payloadTooLarge)
      }
    }
  }

  @Test
  func `answers short JSON-RPC batches only in protocol versions that allow them`() async throws {
    try await withApp { app in
      Self.echoGateway().register(on: app)
      let batch = """
        [{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"echo",
          "arguments":{"value":"first"}}},
         {"jsonrpc":"2.0","method":"notifications/initialized"},
         {"jsonrpc":"2.0","id":2,"method":"tools/list"}]
        """
      try await app.testing().test(.POST, "/mcp") { request in
        request.headers = Self.headers
        request.headers.replaceOrAdd(name: "MCP-Protocol-Version", value: "2025-03-26")
        request.body = ByteBuffer(string: batch)
      } afterResponse: { response in
        #expect(response.status == .ok)
        let replies = try JSONDecoder().decode(
          [Value].self, from: Data(response.body.readableBytesView))
        #expect(replies.map { $0.objectValue?["id"] } == [1, 2])
        let content = replies.first?.objectValue?["result"]?.objectValue?["content"]?.arrayValue
        #expect(content?.first?.objectValue?["text"] == "first")
      }
      let listing = #"{"jsonrpc":"2.0","id":3,"method":"tools/list"}"#
      let oversized = "[" + Array(repeating: listing, count: 11).joined(separator: ",") + "]"
      for (version, body) in [("2025-06-18", batch), ("2025-03-26", oversized)] {
        try await app.testing().test(.POST, "/mcp") { request in
          request.headers = Self.headers
          request.headers.replaceOrAdd(name: "MCP-Protocol-Version", value: version)
          request.body = ByteBuffer(string: body)
        } afterResponse: { response in
          #expect(response.status == .badRequest)
          let reply = try JSONDecoder().decode(
            Value.self, from: Data(response.body.readableBytesView))
          #expect(reply.objectValue?["error"]?.objectValue?["code"] == -32600)
        }
      }
    }
  }

  @Test
  func `bounds a stalled tool call with a timeout`() async throws {
    try await withApp { app in
      MCPGateway(
        origins: ["https://aviation.example"],
        timeout: .milliseconds(50),
        tools: [
          Tool(name: "slow", description: "Slow tool", inputSchema: .object(["type": "object"]))
        ]
      ) { _ in
        try await Task.sleep(for: .seconds(60))
        return CallTool.Result(content: [])
      }.register(on: app)
      try await app.testing().test(.POST, "/mcp") { request in
        request.headers = Self.headers
        request.body = ByteBuffer(
          string: """
            {"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"slow"}}
            """
        )
      } afterResponse: { response in
        #expect(response.status == .gatewayTimeout)
      }
    }
  }

  static var headers: HTTPHeaders {
    [
      "Content-Type": "application/json", "Accept": "application/json",
      "MCP-Protocol-Version": "2025-06-18", "Origin": "https://aviation.example"
    ]
  }

  static func echoGateway() -> MCPGateway {
    MCPGateway(
      origins: ["https://aviation.example"],
      timeout: .seconds(2),
      tools: [
        Tool(name: "echo", description: "Echo an input", inputSchema: .object(["type": "object"]))
      ]
    ) { parameters in
      CallTool.Result(content: [
        .text(
          text: parameters.arguments?["value"]?.stringValue ?? "missing",
          annotations: nil,
          _meta: nil
        )
      ])
    }
  }
}

extension `Isolated HTTP requests` {
  @Test
  func `rejects an unsupported protocol version with the versions it supports`() async throws {
    try await withApp { app in
      MCPGateway(origins: ["https://aviation.example"], timeout: .seconds(2), tools: []) { _ in
        CallTool.Result(content: [])
      }.register(on: app)
      let listing = #"{"jsonrpc":"2.0","id":7,"method":"tools/list"}"#
      for body in [listing, "[\(listing)]"] {
        try await app.testing().test(.POST, "/mcp") { request in
          request.headers = Self.headers
          request.headers.replaceOrAdd(name: "MCP-Protocol-Version", value: "2026-07-28")
          request.body = ByteBuffer(string: body)
        } afterResponse: { response in
          #expect(response.status == .badRequest)
          let reply = try JSONDecoder().decode(
            Value.self, from: Data(response.body.readableBytesView))
          #expect(reply.objectValue?["id"] == (body == listing ? 7 : .null))
          let error = reply.objectValue?["error"]?.objectValue
          #expect(error?["code"] == -32022)
          #expect(error?["data"]?.objectValue?["requested"] == "2026-07-28")
          #expect(
            error?["data"]?.objectValue?["supported"]
              == ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"])
        }
      }
      try await app.testing().test(.POST, "/mcp") { request in
        request.headers = Self.headers
        request.headers.replaceOrAdd(name: "MCP-Protocol-Version", value: "2025-11-25")
        request.body = ByteBuffer(string: listing)
      } afterResponse: { response in
        #expect(response.status == .ok)
      }
      try await app.testing().test(.POST, "/mcp") { request in
        request.headers = Self.headers
        request.headers.replaceOrAdd(name: "MCP-Protocol-Version", value: "2026-07-28")
        request.body = ByteBuffer(
          string: """
            {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2026-07-28",\
            "clientInfo":{"name":"c","version":"1"},"capabilities":{}}}
            """)
      } afterResponse: { response in
        #expect(response.status == .ok)
      }
    }
  }

  @Test(arguments: [
    ("*/*", HTTPResponseStatus.ok), ("application/*;q=0.8", .ok), ("text/html", .notAcceptable),
    ("*/*; q=0.00", .notAcceptable)
  ])
  func `accepts wildcard Accept ranges that cover JSON`(
    accept: String, status: HTTPResponseStatus
  ) async throws {
    try await withApp { app in
      MCPGateway(origins: ["https://aviation.example"], timeout: .seconds(2), tools: []) { _ in
        CallTool.Result(content: [])
      }.register(on: app)
      try await app.testing().test(.POST, "/mcp") { request in
        request.headers = Self.headers
        request.headers.replaceOrAdd(name: "Accept", value: accept)
        request.body = ByteBuffer(string: #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#)
      } afterResponse: { response in
        #expect(response.status == status)
      }
    }
  }

  @Test
  func `exposes the Fly request and JSON-RPC IDs to tool calls`() async throws {
    try await withApp { app in
      Self.requestIDGateway().register(on: app)
      try await app.testing().test(.POST, "/mcp") { request in
        request.headers = Self.headers
        request.headers.replaceOrAdd(name: "Fly-Request-Id", value: "01TEST")
        request.body = ByteBuffer(string: Self.call(id: 1))
      } afterResponse: { response in
        let reply = try JSONDecoder().decode(
          RPCReply.self, from: Data(response.body.readableBytesView))
        #expect(reply.result.content.first?.text == "01TEST/1")
      }
      try await app.testing().test(.POST, "/mcp") { request in
        request.headers = Self.headers
        request.headers.replaceOrAdd(name: "MCP-Protocol-Version", value: "2025-03-26")
        request.headers.replaceOrAdd(name: "Fly-Request-Id", value: "01TEST")
        request.body = ByteBuffer(string: "[\(Self.call(id: 1)),\(Self.call(id: 2))]")
      } afterResponse: { response in
        let replies = try JSONDecoder().decode(
          [RPCReply].self, from: Data(response.body.readableBytesView))
        #expect(replies.map { $0.result.content.first?.text } == ["01TEST/1", "01TEST/2"])
      }
    }
  }

  @Test
  func `reports 5xx errors but not deliberate timeouts or client errors`() async throws {
    try await withApp { app in
      let recorder = RecordingErrorReporter()
      app.middleware.use(ErrorReportingMiddleware(reporter: recorder))
      app.get("fail") { _ -> String in throw Abort(.internalServerError) }
      app.get("timeout") { _ -> String in throw Abort(.gatewayTimeout) }
      app.get("malformed") { _ -> String in
        throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "x"))
      }
      try await app.testing().test(.GET, "fail", headers: ["Fly-Request-Id": "01FAIL"]) {
        #expect($0.status == .internalServerError)
      }
      try await app.testing().test(.GET, "timeout") { #expect($0.status == .gatewayTimeout) }
      try await app.testing().test(.GET, "malformed") { #expect($0.status == .badRequest) }
      #expect(recorder.reports.count == 1)
      #expect(recorder.reports.first?.context["fly_request_id"] == "01FAIL")
    }
  }

  static func call(id: Int) -> String {
    #"{"jsonrpc":"2.0","id":\#(id),"method":"tools/call","params":{"name":"echo","arguments":{}}}"#
  }

  static func requestIDGateway() -> MCPGateway {
    MCPGateway(
      origins: ["https://aviation.example"], timeout: .seconds(2),
      tools: [
        Tool(name: "echo", description: "Echo an input", inputSchema: .object(["type": "object"]))
      ]
    ) { _ in
      let context = ToolCallContext.current
      let ids = [context?.flyRequestID, context?.jsonrpcID].map { $0 ?? "missing" }
      return CallTool.Result(content: [
        .text(text: ids.joined(separator: "/"), annotations: nil, _meta: nil)
      ])
    }
  }
}

private struct RPCReply: Decodable {
  let id: Int
  let result: RPCResult

}

private struct RPCResult: Decodable {
  let content: [RPCText]
}

private struct RPCText: Decodable {
  let text: String
}
