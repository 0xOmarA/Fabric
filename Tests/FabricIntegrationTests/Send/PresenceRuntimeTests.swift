import FabricAPI
import FabricCore
import FabricJSON
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// `sync.setPresence` through the production runtime (`ProcessRuntime` over tuwunel; DC 5.6, 12.1 `sync.presence`;
/// PLAN section 0 capability rule): the command the settings write to the account's inbox is imported by the
/// account's owner, whose `sync.presence` intent, registered by the owner's own assembly, publishes the choice as one
/// `PUT /presence/{userId}/status`. The choice also rides on the app's `/sync` as `set_presence`, so tuwunel's answer
/// alone cannot show that the intent ran: the proxy's record of that `PUT` is the oracle of the intent, tuwunel's
/// `GET /presence/{userId}/status` the oracle of what it published.
@Suite(.serialized, .scratchDirectory)
struct PresenceRuntimeTests {
    /// Choosing `unavailable` sends exactly one presence `PUT` with the account's own token, answered 200, leaves no
    /// live `sync.presence` intent behind, and tuwunel then reports the user `unavailable`.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(4)))
    func chosenPresenceSubmittedToTheRuntimeIsPutToTuwunel() async throws {
        try await RuntimeScenario.with(time: .system) { scenario in
            // Arrange
            let device = try await scenario.signIn("presence")
            let runtime = try scenario.processRuntime()
            let running = Task { await runtime.run() }
            let owner = try await scenario.owner(of: device, in: runtime)

            // Act
            _ = try await owner.submitter.submit(try Command(SetPresenceCommand(presence: .unavailable), lane: .independent, origin: .ui))
            let answered = try await scenario.finishedPresencePuts(by: device)
            try await eventually("the presence intent settles", timeout: .seconds(60)) {
                try await owner.readers.read { snapshot throws(StoreFailure) in
                    try snapshot.query(LiveIntentsOfKind.live, PublishPresenceKind.id.rawValue)
                }.value.isEmpty
            }
            let puts = try await scenario.presencePuts(by: device)
            let server = try await scenario.presence(of: device)
            let syncsAfter = try await scenario.proxy.log().filter { $0.path == RuntimeScenario.syncPath && $0.index > (answered.last?.index ?? 0) }
            await runtime.quit(.terminating)
            await running.value

            // Assert
            #expect(answered.map(\.status) == [200])
            #expect(puts.count == 1)
            #expect(server == "unavailable", "the /sync requests after the PUT carried set_presence \(syncsAfter.map { $0.query["set_presence"] ?? "none" })")
        }
    }
}

extension RuntimeScenario {
    /// `device`'s user's presence as tuwunel reports it to that user, read straight from the server.
    func presence(of device: RuntimeDevice) async throws -> String {
        let path = GetPresence(userId: device.user.userID).target
        return try await instance.request(RawAdminRequest(method: .get, path: path), as: device.user)
            .requiring(status: 200..<300, path: path).document().root.decode(String.self, at: "presence")
    }

    /// The `PUT /presence/{userId}/status` requests of `device` that reached the server through the proxy with its own
    /// access token, finished or not.
    func presencePuts(by device: RuntimeDevice) async throws -> [ProxyLogEntry] {
        let path = GetPresence(userId: device.user.userID).target.removingPercentEncoding
        return try await proxy.log().filter {
            $0.method == "PUT" && $0.path.removingPercentEncoding == path && $0.accessToken == device.user.accessToken
        }
    }

    /// The entries of `presencePuts(by:)` once at least one has finished, all of them finished.
    func finishedPresencePuts(by device: RuntimeDevice) async throws -> [ProxyLogEntry] {
        try await eventuallyFinds("a presence PUT reaches tuwunel", timeout: .seconds(60), interval: .milliseconds(50)) {
            let puts = try await presencePuts(by: device)
            return puts.isEmpty || puts.contains { $0.progress != .finished } ? nil : puts
        }
    }
}
