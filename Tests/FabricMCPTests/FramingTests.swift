import FabricJSON
import FabricMCP
import FabricMCPRelay
import Foundation
import Testing

extension FabricMCPSuite {
    /// AA-T1: framing and bounds per era (agent access 3.7, 10.1).
    @Suite struct FramingTests {
        /// On a modern connection and on a 2025-11-25 session: a line the bridge abandoned for its length, a batch, a
        /// line nested past 64 levels and the two halves of a request cut by a raw newline each get their code with no
        /// `id` member, and the session keeps answering; no answer anywhere carries `"id": null`.
        @Test func framingRejectsEmbeddedNewlinesOverlongLinesAndBatches() async throws {
            // Arrange
            let deep = String(repeating: #"{"a":"#, count: 64) + "1" + String(repeating: "}", count: 64) + "}"
            let deepLine = #"{"jsonrpc":"2.0","x":"# + deep
            let allowed = String(repeating: "[", count: 61) + String(repeating: "]", count: 61)
            let cut = modern("7", "tools/list").split(separator: ",", maxSplits: 1).map(String.init)

            // Act
            let modernLines = try await withServer(RigClient()) { client in
                client.sendAbandoned()
                client.send(#"[{"jsonrpc":"2.0","id":1,"method":"tools/list"}]"#)
                client.send(deepLine)
                client.send(cut[0])
                client.send(cut[1])
                client.send(modern("8", "tools/call", #""name":"alpha","arguments":{"deep":\#(allowed)}"#))
                return try await client.lines(until: { try $0.json["id"].flatMap(RPCID.init(json:)) == .int(8) })
            }
            let legacyLines = try await withServer(RigClient()) { client in
                client.send(initialize("1", revision: "2025-11-25"))
                _ = await client.nextLine()
                client.sendAbandoned()
                client.send(#"[1,2]"#)
                client.send(deepLine)
                client.send(legacy("2", "tools/list"))
                return try await client.lines(until: { try $0.json["id"].flatMap(RPCID.init(json:)) == .int(2) })
            }

            // Assert
            let modernCodes = try modernLines.dropLast().map { try $0.json["error"]?["code"]?.int64() }
            #expect(modernCodes == [-32600, -32600, -32700, -32700, -32700])
            #expect(try modernLines.dropLast().allSatisfy { try $0.json["id"] == nil })
            #expect(try modernLines.last?.json["result"]?["content"] != nil)
            let legacyCodes = try legacyLines.dropLast().map { try $0.json["error"]?["code"]?.int64() }
            #expect(legacyCodes == [-32600, -32600, -32700])
            #expect(try legacyLines.last?.json["result"]?["tools"]?.count == 3)
            #expect((modernLines + legacyLines).allSatisfy { !$0.text.contains(#""id":null"#) })
        }

        /// On a 2025-06-18 session, which has no conformant id-less answer, an unparsable line is dropped with no answer
        /// at all, and an over-long line closes the session with `lineTooLong`.
        @Test func juneSessionDropsUnparsableLinesAndClosesOnAnOverLongOne() async throws {
            // Arrange
            let client = RigClient()

            // Act
            let lines = await withServer(client) { client in
                client.send(initialize("1", revision: "2025-06-18"))
                _ = await client.nextLine()
                client.send("{not json")
                client.send(legacy("2", "ping"))
                let afterGarbage = await client.nextLine()
                client.sendAbandoned()
                let afterLong = await client.nextLine()
                return [afterGarbage, afterLong]
            }

            // Assert
            #expect(try lines[0]?.json["id"].flatMap(RPCID.init(json:)) == .int(2))
            #expect(lines[1] == nil)
            #expect(client.connection.closeReason == .lineTooLong)
        }

        /// String and integer ids come back byte for byte, escapes and 64-bit range included; a `null` id is no id.
        @Test func idsRoundTripExactly() async throws {
            // Arrange
            let stringID = #""a\"bé""#
            let bigID = "9007199254740993"

            // Act
            let lines = await withServer(RigClient()) { client in
                client.send(modern(stringID, "tools/list"))
                client.send(modern(bigID, "tools/list"))
                client.send(#"{"jsonrpc":"2.0","id":null,"method":"tools/list","params":{}}"#)
                return [await client.nextLine(), await client.nextLine(), await client.nextLine()]
            }

            // Assert
            let texts = lines.compactMap { $0?.text }
            #expect(texts.contains { $0.hasPrefix(#"{"jsonrpc":"2.0","id":"# + stringID + #","result""#) })
            #expect(texts.contains { $0.hasPrefix(#"{"jsonrpc":"2.0","id":"# + bigID + #","result""#) })
            #expect(texts.contains { $0.hasPrefix(#"{"jsonrpc":"2.0","error":{"code":-32600"#) })
            #expect(texts.count == 3)
        }

        /// An answer of exactly the 6 MiB outbound bound is written (in chunks); one byte more is refused before it is
        /// written and answered `-31007` instead.
        @Test func outboundBoundPassesAtItsEdgeAndRefusesOneByteMore() async throws {
            // Arrange
            let bound = MCPLimits.standard.outboundLineBytes
            let probe = Wire.result(id: .int(1), Self.callResult(text: ""))
            let edge = bound - probe.count
            let handler = FakeHandler { call in
                let extra = call.name == "over" ? 1 : 0
                return .complete(ToolResultBody(content: [.text(String(repeating: "x", count: edge + extra))], structured: nil, status: .success, meta: [:]))
            }

            // Act
            let lines = await withServer(RigClient(handler: handler)) { client in
                client.send(modern("1", "tools/call", #""name":"edge""#))
                client.send(modern("2", "tools/call", #""name":"over""#))
                return [await client.nextLine(), await client.nextLine()]
            }.sorted { left, right in (left?.text.hasPrefix(#"{"jsonrpc":"2.0","id":1,"#) ?? false) && !(right?.text.hasPrefix(#"{"jsonrpc":"2.0","id":1,"#) ?? false) }

            // Assert
            #expect(lines[0]?.bytes.count == bound)
            #expect(try lines[0]?.json["result"]?["content"] != nil)
            #expect((lines[1]?.bytes.count ?? .max) < 1024)
            #expect(try lines[1]?.json["error"]?["code"]?.int64() == -31007)
        }

        /// The result members of a text-only modern call, for sizing the edge.
        private static func callResult(text: String) -> JSONObject {
            Wire.envelope(
                ["content": [["type": "text", "text": .string(text)]]], era: .modern,
                info: ServerInfo(name: "fabric", title: "Fabric", version: "1.0"), cache: .none)
        }
    }
}
