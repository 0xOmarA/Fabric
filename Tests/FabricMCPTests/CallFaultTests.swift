import FabricJSON
import FabricMCP
import FabricMCPRelay
import Testing

extension FabricMCPSuite {
    /// A call the handler answers with a protocol fault (agent access 5.9 step 1, 10.1): an unknown tool is a JSON-RPC
    /// error carrying the request's id, never a tool result, in both eras.
    @Suite struct CallFaultTests {
        /// The handler's fault reaches the client as `error` with its code and the request's id, with no `result`.
        @Test func handlerFaultIsAnErrorResponseWithTheRequestsId() async throws {
            // Arrange
            let handler = FakeHandler { _ in .fault(MCPFault(code: .invalidParams, message: "Unknown tool.")) }

            // Act
            let modernLine = await withServer(RigClient(handler: handler)) { client in
                client.send(modern("7", "tools/call", #""name":"missing""#))
                return await client.nextLine()
            }
            let legacyLine = await withServer(RigClient(handler: handler)) { client in
                client.send(initialize("1", revision: "2025-11-25"))
                _ = await client.nextLine()
                client.send(legacy("8", "tools/call", #"{"name":"missing"}"#))
                return await client.nextLine()
            }

            // Assert
            for (line, id) in [(modernLine, Int64(7)), (legacyLine, Int64(8))] {
                let json = try #require(line).json
                #expect(try json["error"]?["code"]?.int64() == -32602)
                #expect(try json["id"]?.int64() == id)
                #expect(json["result"] == nil)
            }
        }
    }
}
