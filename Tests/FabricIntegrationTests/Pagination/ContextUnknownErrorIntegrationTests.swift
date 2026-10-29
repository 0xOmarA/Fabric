import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// A permalink whose `/context` the server answers `404 M_UNKNOWN` (Synapse's "Not a known room"; client-server-api
/// `_index.md`, "Standard error response": with `M_UNKNOWN` the status decides), through the production coordinator,
/// URLSession transport and the owner's `ContextLoader` against tuwunel behind the fault proxy.
@Suite(.serialized, .scratchDirectory, .reservedServerSlots(1), .timeLimit(.minutes(5)))
struct ContextUnknownErrorIntegrationTests {
    /// The focused view reports the event as not found, the state its placeholder names, rather than a request
    /// failure it would offer to retry.
    @Test func contextAnswered404UnknownIsNotFound() async throws {
        try await HistoryFixture.with(suite: "a09-context404") { fixture in
            // Arrange
            let room = try await fixture.net.createRoom(name: "context 404")
            let event = try EventId(try await fixture.net.sendText("asked for by permalink", to: room))
            try await fixture.net.proxy.addRule(
                ProxyMatch(path: "/context/"),
                .replace(ReplacementResponse(status: 404, body: .json(["errcode": "M_UNKNOWN", "error": "Not a known room"])), forward: .never))
            let loader = ContextLoader(
                sender: fixture.net.coordinator, account: fixture.net.account, readers: fixture.readers, writer: fixture.writer,
                settlement: FetchedEventSettlement(account: fixture.alice, payloads: NoStoredPayloads()), time: fixture.time)

            // Act
            let result = await loader.focus(on: event, in: room, trace: .random())

            // Assert
            #expect(result == .notFound)
            #expect(try await fixture.net.proxy.finishedLog { $0.path.contains("/context/") }.map(\.status) == [404])
        }
    }
}
