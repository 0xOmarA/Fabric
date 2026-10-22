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

/// `sync.setPresence` through the production runtime (`ProcessRuntime` over tuwunel; DC 5.6, 6.3 step 2, 6.5, 12.1
/// `sync.presence`; PLAN section 0 capability rule): the command the settings write to the account's inbox is imported
/// by the account's owner, whose `sync.presence` intent, registered by the owner's own assembly, publishes the choice
/// as one `PUT /presence/{userId}/status`. The choice also rides on the app's `/sync` requests, bootstrap chunks
/// included, as `set_presence`, so tuwunel's answer alone cannot show that the intent ran: the proxy's record of that
/// `PUT` is the oracle of the intent, tuwunel's `GET /presence/{userId}/status` the oracle of what the user looks like.
///
/// tuwunel sets the requesting device's presence from every `/sync` (F-PN9), and a request carries the choice of the
/// snapshot it was planned from. So each test decides which `/sync` requests reach tuwunel after the choice: the
/// stream's continuations never do (the proxy swallows them), and the skeleton and bootstrap chunks reach it either
/// all before the choice (once the account's sync settled) or only when the test lets them go.
@Suite(.serialized, .scratchDirectory)
struct PresenceRuntimeTests {
    /// Choosing `unavailable` once the account's sync settled sends exactly one presence `PUT` with the account's own
    /// token, answered 200, leaves no live `sync.presence` intent behind, and tuwunel then reports the user
    /// `unavailable`.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(4)))
    func chosenPresenceSubmittedToTheRuntimeIsPutToTuwunel() async throws {
        try await RuntimeScenario.with(time: .system) { scenario in
            // Arrange
            let device = try await scenario.signIn("presence")
            try await scenario.swallowContinuations()
            let runtime = try scenario.processRuntime()
            let running = Task { await runtime.run() }
            let owner = try await scenario.owner(of: device, in: runtime)
            try await scenario.syncSettled(owner)

            // Act
            _ = try await owner.submitter.submit(try Command(SetPresenceCommand(presence: .unavailable), lane: .independent, origin: .ui))
            let answered = try await scenario.finishedPresencePuts(by: device)
            try await scenario.presenceIntentSettled(owner)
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

    /// A bootstrap chunk the app plans after the user chose `unavailable`, and which reaches tuwunel after the choice
    /// was published, carries `set_presence=unavailable`, so tuwunel still reports the user `unavailable` once it
    /// answered. A chunk that sent a fixed `offline` turned the user offline until the next poll.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(4)))
    func bootstrapChunkAfterTheChoiceKeepsItAtTuwunel() async throws {
        try await RuntimeScenario.with(time: .system, proxyClock: .virtual) { scenario in
            // Arrange
            let device = try await scenario.signIn("presence")
            try await scenario.swallowContinuations()
            _ = try await scenario.proxy.addRule(RuntimeScenario.initialSync, .delay(Self.held, at: .request))
            let runtime = try scenario.processRuntime()
            let running = Task { await runtime.run() }
            let owner = try await scenario.owner(of: device, in: runtime)
            try await eventually("the skeleton waits at the proxy", timeout: .seconds(60)) { try await scenario.proxy.pending().waitingMilliseconds.count == 1 }
            _ = try await owner.submitter.submit(try Command(SetPresenceCommand(presence: .unavailable), lane: .independent, origin: .ui))
            _ = try await scenario.finishedPresencePuts(by: device)
            try await scenario.presenceIntentSettled(owner)
            let chunkFilter = SyncFilter.snapshot(try await scenario.joinedRooms(of: device)).text

            // Act
            try await scenario.proxy.advanceClock(by: Self.held)
            try await eventually("the bootstrap chunk waits at the proxy", timeout: .seconds(60)) {
                guard try await scenario.proxy.pending().waitingMilliseconds.count == 1 else {
                    return false
                }
                return try await scenario.proxy.log().contains { $0.query["filter"] == chunkFilter }
            }
            try await scenario.proxy.advanceClock(by: Self.held)
            let chunk = try await eventuallyFinds("the bootstrap chunk is answered", timeout: .seconds(60)) {
                try await scenario.proxy.log().first { $0.query["filter"] == chunkFilter && $0.progress == .finished }
            }
            let server = try await scenario.presence(of: device)
            await runtime.quit(.terminating)
            await running.value

            // Assert
            #expect(chunk.status == 200)
            #expect(chunk.query["set_presence"] == "unavailable")
            #expect(server == "unavailable")
        }
    }

    /// How long the proxy holds a skeleton or bootstrap chunk on its virtual clock: until the test advances it.
    private static let held = Duration.seconds(60)
}

extension RuntimeScenario {
    /// The proxy match of a `/sync` without `since`: the skeleton and the bootstrap chunks.
    static let initialSync = ProxyMatch(path: "^" + NSRegularExpression.escapedPattern(for: syncPath) + "$", since: .absent)

    /// Makes the proxy swallow every `/sync` continuation: none reaches tuwunel, so none sets the device's presence,
    /// and the stream waits on the first one.
    func swallowContinuations() async throws {
        _ = try await proxy.addRule(Self.continuation, .blackHole)
    }

    /// Waits until no `/sync` of the account reaches tuwunel any more: the stream waits on a swallowed continuation
    /// (`swallowContinuations`), which it sends only after the skeleton committed, every skeleton and chunk request
    /// was answered and the bootstrap plan has no room left to fetch.
    func syncSettled(_ owner: AccountRuntime) async throws {
        try await eventually("the account's sync settles", timeout: .seconds(120), interval: .milliseconds(50)) {
            guard try await proxy.pending().blackHoles >= 1,
                try await proxy.log().allSatisfy({ $0.path != Self.syncPath || $0.query["since"] != nil || $0.progress == .finished })
            else {
                return false
            }
            return try await owner.readers.read { snapshot throws(StoreFailure) in
                let pending = try BootstrapPlanStore.pending(limit: 1, in: snapshot)
                let inFlight = try BootstrapPlanStore.hasInFlight(in: snapshot)
                return pending.isEmpty && !inFlight
            }.value
        }
    }

    /// Waits until `owner` has no live `sync.presence` intent left.
    func presenceIntentSettled(_ owner: AccountRuntime) async throws {
        try await eventually("the presence intent settles", timeout: .seconds(60)) {
            try await owner.readers.read { snapshot throws(StoreFailure) in
                try snapshot.query(LiveIntentsOfKind.live, PublishPresenceKind.id.rawValue)
            }.value.isEmpty
        }
    }

    /// The rooms `device`'s user has joined, as tuwunel lists them.
    func joinedRooms(of device: RuntimeDevice) async throws -> [RoomId] {
        let path = "/_matrix/client/v3/joined_rooms"
        return try await instance.request(RawAdminRequest(method: .get, path: path), as: device.user)
            .requiring(status: 200..<300, path: path).document().root.decode([String].self, at: "joined_rooms").map { try RoomId($0) }
    }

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
