import FabricAPI
import FabricAccount
import FabricCore
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// Typing and presence through the production runtime (DC 6.4 "Ephemeral", ES 3.1 `presence.yaml`; spec
/// `presence.md`, `typing_notifications.md`): the lease's one `EphemeralState` reaches the account's relay, which the
/// app's views read, and the relay goes empty when the lease ends. The homeserver answers `/sync` and presence reads
/// only when the test releases them.
@Suite(.scratchDirectory)
struct EphemeralRuntimeTests {
    /// Bob, another user.
    static let bob = "@bob:fabric.test"

    /// Bob's presence in a `/sync` response reaches the account's relay, waking its observer; once the lease ends the
    /// relay is empty again and wakes.
    @Test func presenceFromSyncReachesTheAppComposition() async throws {
        // Arrange
        let owned = try await OwnedAccount.start()
        var wakes = owned.relay.changes().makeAsyncIterator()
        await owned.server.requests(atLeast: 1, of: .sync)

        // Act
        owned.server.releaseSync(
            #"{"next_batch":"s1","presence":{"events":[{"type":"m.presence","sender":"\#(Self.bob)","content":{"presence":"unavailable","status_msg":"away"}}]},"rooms":{"join":{}}}"#)
        let woke = await wakes.next() != nil
        let report = owned.relay.snapshot().presence[try UserId(Self.bob)]
        await owned.end()
        let afterTheLease = owned.relay.snapshot()

        // Assert
        #expect(woke)
        #expect(report?.state == "unavailable")
        #expect(report?.statusMessage == "away")
        #expect(afterTheLease.presence.isEmpty)
    }

    /// The watchdog restarts a silent sync loop (a new engine run over the lease's parts): the presence an earlier
    /// response reported is still in the relay, since the lease keeps one map for every run.
    @Test func ephemeralStateSurvivesASyncLoopRestart() async throws {
        // Arrange
        let owned = try await OwnedAccount.start()
        await owned.server.requests(atLeast: 1, of: .sync)
        owned.server.releaseSync(
            #"{"next_batch":"s1","presence":{"events":[{"type":"m.presence","sender":"\#(Self.bob)","content":{"presence":"online"}}]},"rooms":{"join":{}}}"#)
        await owned.server.requests(atLeast: 2, of: .sync)
        let watchdog = try #require(await owned.runtime.coordinator.runtime(of: owned.account.key)).watchdog
        let generation = watchdog.restartGeneration

        // Act
        await owned.time.advance(by: .seconds(3_600))
        await watchdog.restartRequested(since: generation)
        await owned.server.requests(atLeast: 3, of: .sync)
        let report = owned.relay.snapshot().presence[try UserId(Self.bob)]
        await owned.end()

        // Assert
        #expect(report?.state == "online")
    }

    /// Bob's typing in a joined room reaches the relay, the source of the room's `TypingModel`.
    @Test func typingFromSyncReachesTheAppComposition() async throws {
        // Arrange
        let owned = try await OwnedAccount.start()
        var wakes = owned.relay.changes().makeAsyncIterator()
        await owned.server.requests(atLeast: 1, of: .sync)
        let room = "!typing:fabric.test"
        let state = #"{"event_id":"$create","type":"m.room.create","state_key":"","sender":"\#(Self.bob)","origin_server_ts":1000,"content":{"room_version":"11"}},{"event_id":"$join","type":"m.room.member","state_key":"@alice:fabric.test","sender":"@alice:fabric.test","origin_server_ts":1000,"content":{"membership":"join"}}"#

        // Act
        owned.server.releaseSync(
            #"{"next_batch":"s1","rooms":{"join":{"\#(room)":{"state_after":{"events":[\#(state)]},"timeline":{"events":[],"limited":false,"prev_batch":"p"},"ephemeral":{"events":[{"type":"m.typing","content":{"user_ids":["\#(Self.bob)"]}}]}}}}}"#)
        let woke = await wakes.next() != nil
        let typing = owned.relay.snapshot().typing[try RoomId(room)]
        await owned.end()

        // Assert
        #expect(woke)
        #expect(typing == [try UserId(Self.bob)])
    }

    /// An on-demand presence read through the account's runtime answers from `GET /presence/{userId}/status` and its
    /// answer shows through the relay, last-active time and status message included.
    @Test func presenceReadThroughTheRuntimeReachesTheRelay() async throws {
        // Arrange
        let owned = try await OwnedAccount.start()
        let reads = AccountPresenceReads(account: owned.account.key, coordinator: owned.runtime.coordinator)
        let bob = try UserId(Self.bob)
        let reading = Task { await reads.refresh(bob) }
        await owned.server.requests(atLeast: 1, of: .presence)

        // Act
        owned.server.answerPresence(#"{"presence":"online","last_active_ago":60000,"status_msg":"in a meeting"}"#)
        let outcome = await reading.value
        let report = owned.relay.snapshot().presence[bob]
        await owned.end()

        // Assert
        #expect(outcome == .read(.merged))
        #expect(report?.state == "online")
        #expect(report?.statusMessage == "in a meeting")
        #expect(report.map { if case .at = $0.lastActive { true } else { false } } == true)
    }
}

/// An app process owning one signed-in account over a `GatedHomeserver`.
struct OwnedAccount {
    /// The unit.
    let unit: RuntimeUnit
    /// The homeserver.
    let server: GatedHomeserver
    /// The account.
    let account: RegisteredAccount
    /// The process runtime.
    let runtime: ProcessRuntime
    /// Its run.
    let running: Task<Void, Never>
    /// The account's relay.
    let relay: AccountEphemeral
    /// The process's clocks (the watchdog measures the suspending one) and the activity its tasks run in.
    let time: ManualTimeSource

    /// Starts the process as a tracked task of a manual time source, its requests going to the gated homeserver through
    /// `routing` (the server itself unless a test puts another in front), and returns once it owns the account.
    static func start(routing: (GatedHomeserver) -> any RequestSender = { $0 }) async throws -> OwnedAccount {
        let time = ManualTimeSource()
        let server = GatedHomeserver(time: time.timeSource)
        let unit = try await RuntimeUnit.make(role: .app, time: time.timeSource, sender: routing(server))
        let account = try await unit.signIn()
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        let runtime = try unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: account.key)
        let running = time.activity.root("test.process") { await runtime.run() }
        _ = await recorder.waitForOwning()
        return OwnedAccount(
            unit: unit, server: server, account: account, runtime: runtime, running: running, relay: unit.environment.ephemeral.relay(for: account.key),
            time: time)
    }

    /// Quits the process and waits for its run to end.
    func end() async {
        await runtime.quit(.terminating)
        await running.value
    }
}
