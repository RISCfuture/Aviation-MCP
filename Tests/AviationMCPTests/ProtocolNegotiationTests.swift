import Foundation
import MCP
import Testing
import Vapor
import VaporTesting

@testable import AviationMCP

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
}
