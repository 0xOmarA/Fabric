import FabricJSON
import FabricMCP
import FabricMCPRelay
import Foundation
import Testing

extension FabricMCPSuite {
    /// The agent side of the relay's rules (agent access 3.3, 3.5, 8.7): every line is acknowledged once before it is
    /// acted on, the `--claude-channel` connection serves the legacy era only, and the peer is measured once.
    @Suite struct ConnectionDisciplineTests {
        /// Each inbound line gets exactly one of `retain`, `onDrop` or `received`, the kind its role calls for, before
        /// the frame that answers it; a request with a drop answer is answered by a line that settles it, and every
        /// other answer settles nothing.
        @Test func everyLineIsAcknowledgedOnceBeforeItsAnswer() async throws {
            // Arrange
            let client = RigClient()
            let lines: [String] = [
                initialize("1", revision: "2025-11-25"),
                #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
                legacy("3", "tools/list"),
                modern("4", "tools/call", #""name":"alpha""#),
                legacy("5", "ping"),
                modern("6", "no/such/method"),
                modern("7", "subscriptions/listen", #""notifications":{"toolsListChanged":true}"#),
                legacy("8", "resources/subscribe", "{\"uri\":\"fabric://accounts\"}"),
                "{not json",
                #"{"jsonrpc":"2.0","id":99,"result":{}}"#,
                legacy("11", "ping"),
            ]
            let answered: Set<RPCID> = [.int(1), .int(3), .int(4), .int(5), .int(6), .int(8), .int(11)]

            // Act
            try await withServer(client) { client in
                for line in lines {
                    client.send(line)
                }
                var seen: Set<RPCID> = []
                var idless = 0
                _ = try await client.lines { line in
                    if let id = try line.json["id"].flatMap(RPCID.init(json:)) {
                        seen.insert(id)
                    } else if try line.json["error"] != nil {
                        idless += 1
                    }
                    return seen.isSuperset(of: answered) && idless == 1
                }
            }

            // Assert
            let frames = client.frames
            var acknowledgements: [LineSequence: [String]] = [:]
            var acknowledgedAt: [LineSequence: Int] = [:]
            var answers: [RPCID: AnswerFrame] = [:]
            for (index, frame) in frames.enumerated() {
                switch frame {
                case .retain(let seq, _, _): acknowledgements[seq, default: []].append("retain"); acknowledgedAt[seq] = index
                case .onDrop(let seq, _): acknowledgements[seq, default: []].append("onDrop"); acknowledgedAt[seq] = index
                case .received(let seq): acknowledgements[seq, default: []].append("received"); acknowledgedAt[seq] = index
                case .line(let bytes, let settles):
                    if let id = answeredID(bytes) {
                        answers[id] = AnswerFrame(index: index, settles: settles)
                    }
                case .lineChunk, .lineEnd, .release, .onGiveUp, .settled, .statFile, .readFile, .close: break
                }
            }
            let expected: [UInt64: String] = [
                1: "retain", 2: "received", 3: "onDrop", 4: "onDrop", 5: "received", 6: "received", 7: "retain", 8: "retain",
                9: "received", 10: "received", 11: "received",
            ]
            for (number, kind) in expected {
                #expect(acknowledgements[LineSequence(number)] == [kind], "line \(number)")
            }
            for number in [1, 3, 4, 5, 6, 8, 11] as [UInt64] {
                let answer = answers[.int(Int64(number))]
                #expect((acknowledgedAt[LineSequence(number)] ?? .max) < (answer?.index ?? .min), "line \(number) answered before it was acknowledged")
                let settles: LineSequence? = number == 3 || number == 4 ? LineSequence(number) : nil
                #expect(answer?.settles == settles, "line \(number)")
            }
        }

        /// A `--claude-channel` connection answers `server/discover` with `-32601` and a modern request with `-32600`, so
        /// Claude Code falls back to `initialize`, whose capabilities declare `claude/channel` (never its permission
        /// variant) and then serves the legacy session; a standard connection declares no channel. The server performs
        /// requests concurrently, so the test holds the `initialize` answer until the later `tools/list` answer is out,
        /// and collects until every asserted id is in rather than relying on any answer order.
        @Test func claudeChannelConnectionServesTheLegacyEraOnly() async throws {
            // Arrange
            let hold = DescribeHold(passing: 1)
            let channel = RigClient(handler: FakeHandler(describeHold: hold), mode: .claudeChannel)
            let standard = RigClient()
            let asserted: Set<RPCID> = [.int(1), .int(2), .int(3), .int(4)]

            // Act
            let channelLines = try await withServer(channel) { client in
                client.send(modern("1", "server/discover"))
                client.send(modern("2", "tools/list"))
                client.send(initialize("3", revision: "2025-11-25"))
                client.send(legacy("4", "tools/list"))
                var seen: Set<RPCID> = []
                return try await client.lines { line in
                    if let id = try line.json["id"].flatMap(RPCID.init(json:)) {
                        seen.insert(id)
                        if id == .int(4) {
                            hold.release()
                        }
                    }
                    return seen.isSuperset(of: asserted)
                }
            }
            let standardInitialize = try await withServer(standard) { client in
                client.send(initialize("1", revision: "2025-11-25"))
                return try await client.lines(until: { try $0.json["id"].flatMap(RPCID.init(json:)) == .int(1) })
            }

            // Assert
            let byID = try Dictionary(uniqueKeysWithValues: channelLines.compactMap { line -> (RPCID, ServerLine)? in
                guard let id = try line.json["id"].flatMap(RPCID.init(json:)) else { return nil }
                return (id, line)
            })
            let answerOrder = try channelLines.compactMap { try $0.json["id"].flatMap(RPCID.init(json:)) }
            #expect((answerOrder.firstIndex(of: .int(4)) ?? .max) < (answerOrder.firstIndex(of: .int(3)) ?? .min), "initialize was not held")
            #expect(try byID[.int(1)]?.json["error"]?["code"]?.int64() == -32601)
            #expect(try byID[.int(2)]?.json["error"]?["code"]?.int64() == -32600)
            let capabilities = try byID[.int(3)]?.json["result"]?["capabilities"]
            #expect(keys(capabilities?["experimental"]) == ["claude/channel"])
            #expect(try byID[.int(4)]?.json["result"]?["tools"]?.count == 3)
            let standardCapabilities = try standardInitialize.last?.json["result"]?["capabilities"]
            #expect(standardCapabilities?["tools"] != nil)
            #expect(standardCapabilities?["experimental"] == nil)
        }

        /// A second hello on a measured connection closes it as unidentifiable without measuring again, so it cannot
        /// change the connection's mode or relay identity, and nothing sent after it is served.
        @Test func secondHelloClosesTheConnectionWithoutMeasuringAgain() async throws {
            // Arrange
            let client = RigClient()
            let forged = BridgeHello(mode: .claudeChannel, parent: 1, relay: RelayIdentity.random(), resumed: true)

            // Act
            let (before, after) = try await withServer(client) { client in
                client.send(modern("1", "tools/list"))
                let before = try await client.lines(until: { try $0.json["id"].flatMap(RPCID.init(json:)) == .int(1) })
                client.connection.push(.hello(forged))
                client.send(modern("2", "server/discover"))
                let after = await client.nextLine()
                return (before, after)
            }

            // Assert
            #expect(try before.last?.json["result"]?["tools"]?.count == 3)
            #expect(after == nil)
            #expect(client.connection.closeReason == .unidentifiable)
            #expect(client.connection.measured.map(\.mode) == [.standard])
        }
    }
}

/// The id of a response line; `nil` for a notification, a request or an id-less error.
private func answeredID(_ bytes: Data) -> RPCID? {
    guard let root = try? JSONDocument.parse(Array(bytes)).root, root["method"] == nil, let id = root["id"] else {
        return nil
    }
    return RPCID(json: id)
}

/// Where an answer was in the frames, and what it settled.
private struct AnswerFrame {
    /// Its position.
    let index: Int
    /// The request it settled.
    let settles: LineSequence?
}
