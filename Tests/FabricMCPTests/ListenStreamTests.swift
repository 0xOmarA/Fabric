import FabricJSON
import FabricMCP
import FabricMCPRelay
import Foundation
import Testing

extension FabricMCPSuite {
    /// AA-T7: listen streams (agent access 3.3, 3.6, 12.2).
    @Suite struct ListenStreamTests {
        /// A listen request's params asking for list changes and `count` URIs starting at `first`.
        private static func listen(_ id: Int, uris count: Int, first: Int = 0, lists: Bool) -> String {
            let uris = (first..<(first + count)).map { #""fabric://n/\#($0)""# }.joined(separator: ",")
            let filter = lists ? #""toolsListChanged":true,"#: ""
            return modern(String(id), "subscriptions/listen", #""notifications":{\#(filter)"resourceSubscriptions":[\#(uris)]}"#)
        }

        /// The `subscriptionId` a notification or result carries.
        private static func subscription(_ line: ServerLine?) throws -> Int64? {
            let json = try line?.json
            let meta = json?["params"]?["_meta"] ?? json?["result"]?["_meta"]
            return try meta?["io.modelcontextprotocol/subscriptionId"]?.int64()
        }

        /// Each stream is acknowledged first with its own first 32 URIs, whatever other streams the connection holds;
        /// a stream never carries a kind it did not ask for; every message carries its own `subscriptionId`; teardown is
        /// a successful result and `notifications/cancelled`, both with the id; a fifth stream is refused.
        @Test func listenStreamsAcknowledgeFirstAndSendOnlyWhatWasAsked() async throws {
            // Arrange
            let handler = FakeHandler()

            // Act
            let observed = await withServer(RigClient(handler: handler)) { client in
                client.send(Self.listen(1, uris: 20, lists: false))
                let ackA = await client.nextLine()
                client.send(Self.listen(2, uris: 40, first: 100, lists: true))
                let ackB = await client.nextLine()
                client.send(Self.listen(3, uris: 0, lists: true))
                _ = await client.nextLine()
                client.send(Self.listen(4, uris: 1, lists: false))
                _ = await client.nextLine()
                client.send(Self.listen(5, uris: 1, lists: false))
                let fifth = await client.nextLine()
                while handler.recordedInterests.count < 4 {
                    await Task.yield()
                }
                handler.announce(.resourceUpdated(uri: "fabric://n/5"))
                handler.announce(.resourceUpdated(uri: "fabric://n/131"))
                handler.announce(.resourceUpdated(uri: "fabric://n/132"))
                handler.announce(.listChanged(.tools))
                let pushes = [await client.nextLine(), await client.nextLine(), await client.nextLine(), await client.nextLine()]
                client.send(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":1}}"#)
                let teardown = [await client.nextLine(), await client.nextLine()]
                client.send(modern("9", "tools/list"))
                _ = await client.nextLine()
                return (ackA, ackB, fifth, pushes, teardown, client.frames)
            }

            // Assert
            let (ackA, ackB, fifth, pushes, teardown, frames) = observed
            #expect(try ackA?.json["method"]?.string() == "notifications/subscriptions/acknowledged")
            #expect(try ackA?.json["params"]?["notifications"]?["resourceSubscriptions"]?.count == 20)
            #expect(try ackB?.json["params"]?["notifications"]?["resourceSubscriptions"]?.count == 32)
            #expect(try Self.subscription(ackA) == 1 && Self.subscription(ackB) == 2)
            #expect(try fifth?.json["error"]?["code"]?.int64() == -32602)
            let pushed = try pushes.map { line in [try line?.json["method"]?.string() ?? "", String(try Self.subscription(line) ?? 0)] }
            #expect(pushed.contains(["notifications/resources/updated", "1"]))
            #expect(pushed.contains(["notifications/resources/updated", "2"]))
            #expect(pushed.filter { $0 == ["notifications/tools/list_changed", "2"] }.count == 1)
            #expect(pushed.filter { $0 == ["notifications/tools/list_changed", "3"] }.count == 1)
            #expect(try teardown[0]?.json["result"]?["resultType"]?.string() == "complete")
            #expect(try Self.subscription(teardown[0]) == 1)
            #expect(try teardown[1]?.json["method"]?.string() == "notifications/cancelled")
            #expect(try Self.subscription(teardown[1]) == 1)
            #expect(frames.contains(.release(seq: LineSequence(1))))
            #expect(frames.contains { if case .retain(LineSequence(2), _, _) = $0 { true } else { false } })
        }

        /// After a reconnect a replayed listen request reopens under its own id with no second acknowledgement and
        /// keeps exactly its acknowledged set; it announces one update per restored URI and the list change it asked
        /// for; a replay whose note differs from its honoured count ends gracefully instead.
        @Test func replayedStreamKeepsItsAcknowledgedSet() async throws {
            // Arrange
            let handler = FakeHandler()
            let request = Self.listen(7, uris: 40, first: 0, lists: true)
            let firstNote = await withServer(RigClient(handler: handler)) { client in
                client.send(request)
                _ = await client.nextLine()
                return client.frames.compactMap { frame -> RelayNote? in
                    if case .retain(_, _, let note) = frame { note } else { nil }
                }.first
            }
            let resumed = RigClient(handler: handler)
            let stale = RigClient(handler: handler)

            // Act
            let restored = try await withServer(resumed) { client in
                client.replay(LineSequence(1), request, note: firstNote)
                return try await client.lines { line in try line.json["method"]?.string() == "notifications/tools/list_changed" }
            }
            let ended = try await withServer(stale) { client in
                client.replay(LineSequence(1), request, note: try RelayNote(bytes: Data([0, 40])))
                return [await client.nextLine(), await client.nextLine()]
            }

            // Assert
            let methods = try restored.map { try $0.json["method"]?.string() }
            #expect(!methods.contains("notifications/subscriptions/acknowledged"))
            #expect(methods.filter { $0 == "notifications/resources/updated" }.count == 32)
            #expect(try restored.allSatisfy { try Self.subscription($0) == 7 })
            #expect(handler.recordedInterests.last.map { interest in
                if case .only(let uris) = interest.resources { uris.count == 32 } else { false }
            } == true)
            #expect(try ended[0]?.json["result"] != nil && Self.subscription(ended[0]) == 7)
            #expect(try ended[1]?.json["method"]?.string() == "notifications/cancelled")
        }
    }
}
