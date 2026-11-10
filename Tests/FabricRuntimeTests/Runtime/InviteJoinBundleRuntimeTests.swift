import FabricAccount
import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
@testable import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import FabricWork
import Testing

/// Accepting an invite through the app lets the inviter's history bundle be imported, through the production composition
/// (EI 1.30; spec "Receiving a key bundle event": a client that accepted an invite from the bundle's sender downloads and
/// imports the bundle, and the import survives a restart; the A81 repairs R171 and R198): the join is submitted through
/// the inbox submitter of the account runtime `ProcessRuntime` started, imported by its importer and run by its intent
/// engine against a `MemoryHomeserver`, whose dated answer records the join with alice's invite, and the runtime's own
/// `e2ee.importBundle` starts the bundle's download. A composition whose join reports nothing, or whose import job is not
/// registered, is seen.
@Suite(.scratchDirectory)
struct InviteJoinBundleRuntimeTests {
    /// Alice invited the account and sent it a bundle before the join; carol, who did not invite it, sent one too. The
    /// join the app sends is accepted and observed (its intent row is gone once the runtime settled) and records alice's
    /// invite at the server's time of the answer; alice's bundle becomes importable and the runtime's import job starts
    /// downloading it, while carol's stays stored.
    @Test func joinThroughTheAppMakesOnlyTheInvitersBundleImportable() async throws {
        // Arrange
        let launch = try await JoinLaunch.start()
        try await launch.invitedWithBundles()

        // Act
        let join = try await launch.join()
        let outcome = try await launch.outcome()
        let downloads = await launch.downloads(reaching: 1, given: outcome)
        await launch.quit()

        // Assert
        #expect(join == nil)
        #expect(downloads == 1)
        #expect(outcome == JoinBundleOutcome(aliceJoin: .joined(at: launch.server.now), carolJoin: .notRecorded, alice: .importing, carol: .stored))
    }

    /// The app quits while the import job is still downloading alice's bundle. After the next launch the recorded join is
    /// still there, the bundle is still importable, and the new runtime's import job downloads it again.
    @Test func joinRecordAndImportSurviveARelaunch() async throws {
        // Arrange
        let first = try await JoinLaunch.start()
        try await first.invitedWithBundles()
        _ = try await first.join()
        _ = await first.downloads(reaching: 1, given: try await first.outcome())
        await first.launch.quit()

        // Act
        let second = try await first.relaunch()
        let outcome = try await second.outcome()
        let downloads = await second.downloads(reaching: 2, given: outcome)
        await second.quit()

        // Assert
        #expect(downloads == 2)
        #expect(outcome == JoinBundleOutcome(aliceJoin: .joined(at: second.server.now), carolJoin: .notRecorded, alice: .importing, carol: .stored))
    }
}

/// One launch of the production `ProcessRuntime` whose requests go to a `MemoryHomeserver` and whose transfers wait on
/// the unit's `SilentHomeserver`, so a bundle download starts and never ends while the test reads the store.
struct JoinLaunch: Sendable {
    /// The room the account is invited to.
    static let room = try! RoomId("!bundle:fabric.test")
    /// The inviter.
    static let alice = try! UserId("@alice:fabric.test")
    /// A member who did not invite the account.
    static let carol = try! UserId("@carol:fabric.test")
    /// The join (`POST /_matrix/client/v3/join/{roomIdOrAlias}`).
    static let joinRequest = RequestPattern(.post, pathPrefix: "/_matrix/client/v3/join/")

    /// The homeserver.
    let server: MemoryHomeserver
    /// The runtime unit.
    let unit: RuntimeUnit
    /// The account.
    let account: RegisteredAccount
    /// The process runtime and the account's runtime.
    let launch: PolicyLaunch

    /// Starts a process runtime that owns a signed-in account.
    static func start() async throws -> JoinLaunch {
        let server = MemoryHomeserver(time: ManualTimeSource())
        let client = ManualTimeSource()
        let unit = try await RuntimeUnit.make(time: client.timeSource, sender: server.sender(time: client.timeSource))
        let account = try await unit.signIn()
        let launch = try await PolicyLaunch.start(unit, account: account)
        return JoinLaunch(server: server, unit: unit, account: account, launch: launch)
    }

    /// Starts the runtime again over the same unit, after `launch` quit.
    func relaunch() async throws -> JoinLaunch {
        JoinLaunch(server: server, unit: unit, account: account, launch: try await PolicyLaunch.start(unit, account: account))
    }

    /// Applies alice's invite of the account to the room, as the stream delivers it, and stores a bundle of the room from
    /// alice and one from carol, both received an hour before the server's time now.
    func invitedWithBundles() async throws {
        let me = await launch.owner.context.user
        let stripped = [
            #"{"type":"m.room.member","state_key":"\#(me.rawValue)","sender":"\#(Self.alice.rawValue)","content":{"membership":"invite"}}"#,
            #"{"type":"m.room.create","state_key":"","sender":"\#(Self.alice.rawValue)","content":{"room_version":"11"}}"#,
        ]
        let events = try stripped.map { text in Decoded<StrippedStateEvent>.decode(from: try JSONDocument.parse(Array(text.utf8)).root) }
        let delta = RoomDelta(
            room: Self.room, section: .invite(StrippedRoomState(events: events)), state: .after(StateBlock(events: []), scope: .delta),
            timeline: TimelineBatch(events: [], limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20)), receipts: [],
            accountData: [], hints: .none)
        let file = try Self.bundleFile()
        let receivedAt = server.now.advanced(by: .seconds(-3_600))
        let ingest = RoomStateIngest(account: me)
        try await launch.write { txn throws(StoreFailure) in
            try IdentityBindingStore.confirmGate(in: &txn)
            try txn.isolated(.room(delta.room)) { txn throws(StoreFailure) in
                _ = try ingest.apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
            let room = try txn.intern(Self.room)
            for sender in [Self.alice, Self.carol] {
                try PendingBundleStore.store(room: room, inviter: try txn.intern(sender), file: file, receivedAt: receivedAt, in: &txn)
            }
        }
    }

    /// Submits the join as the window's Accept does (`RoomCommands.command` on the room's serial lane, origin `ui`)
    /// through the account's inbox submitter, runs the runtime's importer, lets the server accept the join, and returns
    /// the join intent's state once the runtime settled after the answer: the recording applies the own join, which
    /// observes the intent at once, so a join the server accepted has no row left (nil) and one still pending or
    /// refused is read as it stands.
    func join() async throws -> IntentState? {
        let command = try Command(MembershipCommand(room: Self.room, action: .join(via: [])), lane: .serial(.room(Self.room)), origin: .ui)
        let receipt = try await launch.owner.submitter.submit(command)
        let importer = await launch.owner.owner.importer
        _ = try await importer.importPending()
        _ = await server.awaitRequest(Self.joinRequest)
        _ = server.answer(Self.joinRequest, with: .ok(["room_id": .string(Self.room.rawValue)]))
        await unit.environment.time.activity.quiescent()
        let invites = InviteLaunch(server: server, launch: launch, time: unit.environment.time)
        return try await invites.state(of: IntentID(receipt.id))
    }

    /// The recorded joins of alice and carol and the states of their bundles.
    func outcome() async throws -> JoinBundleOutcome {
        try await launch.write { txn throws(StoreFailure) in
            let room = try txn.intern(Self.room)
            return JoinBundleOutcome(
                aliceJoin: try BundleJoinWindows.join(Self.room, inviter: Self.alice, in: txn),
                carolJoin: try BundleJoinWindows.join(Self.room, inviter: Self.carol, in: txn),
                alice: try PendingBundleStore.bundle(room: room, inviter: try txn.intern(Self.alice), in: txn)?.state,
                carol: try PendingBundleStore.bundle(room: room, inviter: try txn.intern(Self.carol), in: txn)?.state)
        }
    }

    /// The downloads started so far, once the `count`-th has started when `outcome` holds alice's bundle importable (the
    /// import job downloads it); with no importable bundle there is nothing to wait for and the count is read at once.
    func downloads(reaching count: Int, given outcome: JoinBundleOutcome) async -> Int {
        if outcome.alice == .importing {
            await unit.server.waitForDownloads(count)
        }
        return unit.server.downloads
    }

    /// Quits the runtime, then stops the server, so no request stays parked.
    func quit() async {
        await launch.quit()
        server.shutDown()
    }

    /// A well-formed `EncryptedFile` of a bundle at `mxc://fabric.test/bundle`, so the import job downloads it.
    private static func bundleFile() throws -> [UInt8] {
        var encryptor = try AttachmentEncryptor()
        _ = try encryptor.encrypt(Array(#"{"room_keys":[]}"#.utf8))
        return EncryptedFileCoding.file(for: encryptor.finish(), at: try MxcUri("mxc://fabric.test/bundle")).jsonValue().encoded()
    }
}

/// What the store holds for alice's and carol's bundles after the join.
struct JoinBundleOutcome: Sendable, Equatable {
    /// Alice's recorded join.
    let aliceJoin: RecordedJoin
    /// Carol's recorded join.
    let carolJoin: RecordedJoin
    /// Alice's bundle's state.
    let alice: BundleState?
    /// Carol's bundle's state.
    let carol: BundleState?
}
