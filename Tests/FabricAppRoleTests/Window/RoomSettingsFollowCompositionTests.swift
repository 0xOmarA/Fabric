import AppKit
import FabricAPI
import FabricAccount
@testable import FabricAppRole
import FabricCore
import FabricNotify
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import FabricTestTime
import Testing

/// Following a Room Settings edit through the production composition (W14.10; CR-W12-100): `sync.editSharedDocument`
/// deletes a succeeded row, and so does a cancel, so the follower tells them apart by the edit's echo row
/// (`shared_document_pending`), which only the kind's settlement deletes, once the edit is known to have been imported
/// (a read found it, or its tombstone shows it); or the document's echo ends it, an event that sync delivered after the
/// edit was recorded. Each test leaves exactly one way open to end the follow and reads the end the store shows at once
/// (`endNow(of:by:)`), so a broken way fails the test instead of leaving it waiting. The scene's wire answers what each
/// test scripts and nothing else; the same edits run against tuwunel in `PowerLevelAndServerACLCapabilityTests`.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RoomSettingsFollowCompositionTests {
    /// Power levels in which the account is an admin.
    static let ownPower = SceneState(type: "m.room.power_levels", content: #"{"users":{"@alice:fabric.test":100,"@me:fabric.test":100}}"#)

    /// A power-level edit cancelled before its request left (the scene's wire answers nothing, so it waits at its first
    /// read) ends withdrawn, though no read of the follower ever found its row: its echo stays in the store.
    @Test func cancelledPowerLevelEditEndsWithdrawnByItsEcho() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, crowdedIn: [0], state: [0: [Self.ownPower]])
        await open.waitUntilOwned()
        let surface = open.session.surface
        let settings = surface.admin.roomSettings
        let outcome = await settings.setLevel(.user(RoomSettingsAdminCompositionTests.carol), to: try PowerLevel(50), in: open.rooms[0])
        guard case .queued(let change) = outcome else {
            Issue.record("the promotion was \(outcome)")
            await open.close()
            return
        }
        try await Self.untilImported(change.intent, in: open)
        let runtime = try #require(await surface.owner.runtime())
        let control = IntentControl(kinds: runtime.kinds)

        // Act
        let cancelled = try await surface.owner.write { txn throws(StoreFailure) in try control.cancel(change.intent, in: &txn) }
        let end = await settings.follow(change)
        await open.close()

        // Assert
        #expect(cancelled == .cancelled)
        #expect(end == .withdrawn)
    }

    /// A power-level edit recorded as a process that does not own the account records it (`quietSettings(of:)`), so the
    /// owner imports it in the one pass the test wakes it for, after the lease's own two passes ran (a directory listing
    /// recorded before the launch shows them): no later pass prunes its tombstone. The server takes the `PUT`, `/sync` never echoes the levels, and the
    /// follow starts once the edit settled (its row and echo row gone), so no read finds its row and no event is its
    /// echo: the tombstone alone shows that it was imported, and the follow ends accepted by it.
    @Test func editSettledBeforeItsFollowEndsAcceptedByItsTombstoneAlone() async throws {
        // Arrange
        let room = try RoomId("!room0:fabric.test")
        let probe = try Command(RoomAdminCommand(.setDirectoryVisibility(room, .listed)), lane: .independent, origin: .ui)
        let open = try await OpenWindow.launch(rooms: 1, crowdedIn: [0], state: [0: [Self.ownPower]]) { scene, account in
            Self.script(scene.transport, echo: .never)
            scene.transport.answer(.put, Self.listingPath, status: 200, body: "{}")
            scene.transport.answer(.get, Self.listingPath, status: 200, body: #"{"visibility":"public"}"#)
            _ = try await Self.quietCommands(in: scene, account: account.key).submit(probe)
        }
        await open.waitUntilOwned()
        try await Self.untilTheLeasesImportPassesRan(probe: probe, in: open)
        let settings = open.session.surface.admin.roomSettings
        let quiet = try await Self.quietSettings(of: open)
        let outcome = await quiet.setLevel(.user(RoomSettingsAdminCompositionTests.carol), to: try PowerLevel(50), in: room)
        guard case .queued(let change) = outcome else {
            Issue.record("the promotion was \(outcome)")
            await open.close()
            return
        }
        let runtime = try #require(await open.session.surface.owner.runtime())
        runtime.commandsSubmitted()
        try await Self.untilSettled(change.intent, writtenAt: Self.levelsPath, in: open)
        let tombstones = try await Self.tombstones(of: change.intent, in: open)
        let echoes = try await Self.arrivals(of: Self.writtenLevels, in: open)

        // Act
        let end = await Self.endNow(of: change, by: settings)
        await open.close()

        // Assert
        #expect(tombstones == 1)
        #expect(echoes.isEmpty)
        #expect(end == .accepted)
    }

    /// A power-level edit whose tombstone a later command's import pruned before the follow: the server takes the `PUT`,
    /// and the next incremental `/sync` echoes the levels with Carol at 50. That poll comes when the scene's clock wakes
    /// sync from its non-advancing guard (after three empty polls following the skeleton it sleeps 1 s, the clock's only
    /// sleeper of that lead), so the skeleton and every poll before the edit carried nothing. A directory listing
    /// recorded once the edit settled is then imported, in a pass that no longer finds the edit's inbox row. No read
    /// finds the edit's row and nothing shows its import, so the echo alone, an event sync delivered after the edit was
    /// recorded, ends the follow accepted.
    @Test func editWhoseTombstoneALaterImportPrunedEndsAcceptedBySyncsEchoAlone() async throws {
        // Arrange
        let clock = ManualTimeSource()
        let open = try await OpenWindow.launch(rooms: 1, crowdedIn: [0], state: [0: [Self.ownPower]], time: clock, syncJitter: .none) { scene, _ in
            Self.script(scene.transport, echo: .inEveryLaterSync)
        }
        await open.waitUntilOwned()
        let transport = open.scene.transport
        await transport.waitForRequests(4, .get, prefix: Self.syncPath)
        await open.scene.waitForSleeper(ahead: Self.nonAdvancingGuard)
        let settings = open.session.surface.admin.roomSettings
        let room = open.rooms[0]
        let outcome = await settings.setLevel(.user(RoomSettingsAdminCompositionTests.carol), to: try PowerLevel(50), in: room)
        guard case .queued(let change) = outcome else {
            Issue.record("the promotion was \(outcome)")
            await open.close()
            return
        }
        try await Self.untilSettled(change.intent, writtenAt: Self.levelsPath, in: open)
        let pollsWhileAsleep = transport.requests(.get, Self.syncPath).count
        await clock.advance(by: Self.nonAdvancingGuard)
        try await Self.untilStored(Self.writtenLevels, in: open)
        let listing = await settings.setDirectoryVisibility(.listed, of: room)
        guard case .queued(let later) = listing else {
            Issue.record("the listing was \(listing)")
            await open.close()
            return
        }
        try await Self.untilImported(later.intent, in: open)
        let tombstones = try await Self.tombstones(of: change.intent, in: open)
        let echoes = try await Self.arrivals(of: Self.writtenLevels, in: open)
        let secondSync = transport.requests(.get, Self.syncPath).dropFirst().first?.query("since")

        // Act
        let end = await Self.endNow(of: change, by: settings)
        await open.close()

        // Assert
        #expect(pollsWhileAsleep == 4)
        #expect(secondSync == "s-levels")
        #expect(tombstones == 0)
        #expect(echoes.count == 1)
        #expect(echoes.allSatisfy { [Arrival.liveSync.rawValue, Arrival.catchUpSync.rawValue].contains($0) })
        #expect(end == .accepted)
    }

    /// An unblock of `evil.example` waits (the server never answers its first read) while the user scrolls up: the
    /// `/messages` page brings the room's server ACL from before the block, which lacks `evil.example` in `deny`, an
    /// older event whose NID is newer than every event stored when the unblock was recorded. It arrived by pagination,
    /// not by sync, so it is not the unblock's echo: the follow does not end on it.
    @Test func olderACLEventPagedInAfterAnUnblockNeverEndsItsFollow() async throws {
        // Arrange
        let blocked = SceneState(type: "m.room.server_acl", content: #"{"allow":["*"],"deny":["evil.example"]}"#)
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [Self.ownPower, blocked]]) { scene, account in
            let live = SceneMessage.text("$acl-live:fabric.test", in: try RoomId("!room0:fabric.test"), body: "live", at: 1_700_000_300_000)
            try await scene.sync([live], in: account.key, history: .gapAbove("acl-p0"))
            scene.transport.answer(.get, Self.syncPath, status: 200, body: #"{"next_batch":"s-acl"}"#)
            scene.transport.answer(.get, Self.messagesPath, status: 200, body: Self.pageBeforeTheBlock)
        }
        await open.waitUntilOwned()
        let settings = open.session.surface.admin.roomSettings
        let room = open.rooms[0]
        let outcome = await settings.editServerACL(.remove(.deny, try ACLPattern("evil.example")), in: room)
        guard case .queued(let change) = outcome else {
            Issue.record("the unblock was \(outcome)")
            await open.close()
            return
        }
        try await Self.untilImported(change.intent, in: open)
        let gap = try #require(try await Self.mainGaps(of: room, in: open).first)
        _ = await open.session.surface.pagination.paginate(.visibleGap(gap, targetVisibleItems: try VisibleItemTarget(1)))
        let paged = try await Self.arrivals(of: Self.aclBeforeTheBlock, in: open)

        // Act
        let end = await Self.endNow(of: change, by: settings)
        await open.close()

        // Assert
        #expect(paged == [Arrival.pagination.rawValue])
        #expect(end == .stoppedWaiting)
    }

    /// Removing the room's policy server (`m.room.policy` with empty content, a `sync.setState` write) recorded as a
    /// process that does not own the account records it, so the owner imports it in the one pass the test wakes it for,
    /// after the lease's own two passes ran: no later pass prunes its tombstone. The server takes the `PUT` and `/sync`
    /// never echoes it, so the write waits for its observation until the scene's clock passes its deadline; the read-back
    /// then finds the empty content and the kind deletes its succeeded row. The follow starts after that, so no read finds
    /// its row and no event is its echo: the tombstone alone shows that it was imported, and the follow ends accepted by it.
    @Test func policyServerRemovalSettledBeforeItsFollowEndsAcceptedByItsTombstoneAlone() async throws {
        // Arrange
        let clock = ManualTimeSource()
        let room = try RoomId("!room0:fabric.test")
        let probe = try Command(RoomAdminCommand(.setDirectoryVisibility(room, .listed)), lane: .independent, origin: .ui)
        let open = try await OpenWindow.launch(
            rooms: 1, state: [0: [Self.ownPower, Self.namedPolicyServer]], time: clock, syncJitter: .none
        ) { scene, account in
            Self.scriptPolicy(scene.transport, in: room, written: "{}", echo: .never)
            scene.transport.answer(.put, Self.listingPath, status: 200, body: "{}")
            scene.transport.answer(.get, Self.listingPath, status: 200, body: #"{"visibility":"public"}"#)
            _ = try await Self.quietCommands(in: scene, account: account.key).submit(probe)
        }
        await open.waitUntilOwned()
        try await Self.untilTheLeasesImportPassesRan(probe: probe, in: open)
        let settings = open.session.surface.admin.roomSettings
        let quiet = try await Self.quietSettings(of: open)
        let outcome = await quiet.removePolicyServer(in: room)
        guard case .queued(let change) = outcome else {
            Issue.record("the removal was \(outcome)")
            await open.close()
            return
        }
        let runtime = try #require(await open.session.surface.owner.runtime())
        runtime.commandsSubmitted()
        try await Self.untilAwaitingObservation(change.intent, writtenAt: Self.policyPath(of: room), in: open)
        await open.scene.waitForSleeper(ahead: Self.observationDeadline)
        await clock.advance(by: Self.observationDeadline)
        try await Self.untilSettled(change.intent, writtenAt: Self.policyPath(of: room), in: open)
        let tombstones = try await Self.tombstones(of: change.intent, in: open)
        let echoes = try await Self.arrivals(of: Self.writtenPolicy, in: open)
        let readBacks = open.scene.transport.requests(.get, Self.policyPath(of: room)).count

        // Act
        let end = await Self.endNow(of: change, by: settings)
        await open.close()

        // Assert
        #expect(tombstones == 1)
        #expect(echoes.isEmpty)
        #expect(readBacks == 1)
        #expect(end == .accepted)
    }

    /// Naming a policy server (`m.room.policy` with its `via` and key, a `sync.setState` write) whose tombstone a later
    /// command's import pruned before the follow: the server takes the `PUT`, and the next incremental `/sync` echoes the
    /// event with the written content, its members in another order. That poll comes when the scene's clock wakes sync
    /// from its non-advancing guard (1 s, the clock's only sleeper of that lead), so the skeleton and every poll before
    /// the write carried nothing; the stored echo is the write's observation, and the kind deletes its succeeded row. A
    /// directory listing recorded then is imported in a pass that no longer finds the write's inbox row. No read finds
    /// the write's row and nothing shows its import, so the echo alone, an event sync delivered after the write was
    /// recorded, ends the follow accepted.
    @Test func policyServerNamedWhoseTombstoneALaterImportPrunedEndsAcceptedBySyncsEchoAlone() async throws {
        // Arrange
        let clock = ManualTimeSource()
        let guarded = try RoomId("!guarded:fabric.test")
        let open = try await OpenWindow.launch(rooms: 1, time: clock, syncJitter: .none) { scene, account in
            try await scene.join(
                [SceneRoom(room: guarded, name: "Guarded", others: [try UserId("@bot:policy.example")], state: [Self.ownPower])], in: account.key)
            Self.scriptPolicy(scene.transport, in: guarded, written: Self.policyContent, echo: .inEveryLaterSync(Self.policyEchoContent))
        }
        await open.waitUntilOwned()
        let transport = open.scene.transport
        await transport.waitForRequests(4, .get, prefix: Self.syncPath)
        await open.scene.waitForSleeper(ahead: Self.nonAdvancingGuard)
        let settings = open.session.surface.admin.roomSettings
        let offer = PolicyServerOffer(server: try ServerName("policy.example"), ed25519Key: "KEY")
        let outcome = await settings.setPolicyServer(offer, in: guarded)
        guard case .queued(let change) = outcome else {
            Issue.record("naming the policy server was \(outcome)")
            await open.close()
            return
        }
        try await Self.untilAwaitingObservation(change.intent, writtenAt: Self.policyPath(of: guarded), in: open)
        let pollsWhileAsleep = transport.requests(.get, Self.syncPath).count
        await clock.advance(by: Self.nonAdvancingGuard)
        try await Self.untilSettled(change.intent, writtenAt: Self.policyPath(of: guarded), in: open)
        let listing = await settings.setDirectoryVisibility(.listed, of: guarded)
        guard case .queued(let later) = listing else {
            Issue.record("the listing was \(listing)")
            await open.close()
            return
        }
        try await Self.untilImported(later.intent, in: open)
        let tombstones = try await Self.tombstones(of: change.intent, in: open)
        let echoes = try await Self.arrivals(of: Self.writtenPolicy, in: open)
        let readBacks = transport.requests(.get, Self.policyPath(of: guarded)).count

        // Act
        let end = await Self.endNow(of: change, by: settings)
        await open.close()

        // Assert
        #expect(pollsWhileAsleep == 4)
        #expect(tombstones == 0)
        #expect(echoes.count == 1)
        #expect(echoes.allSatisfy { [Arrival.liveSync.rawValue, Arrival.catchUpSync.rawValue].contains($0) })
        #expect(readBacks == 0)
        #expect(end == .accepted)
    }

    // MARK: Support

    /// The path of the account's `/sync`.
    static let syncPath = "/_matrix/client/v3/sync"

    /// The path of the room's power levels.
    static let levelsPath = "/_matrix/client/v3/rooms/!room0:fabric.test/state/m.room.power_levels/"

    /// How long sync sleeps after its third consecutive empty poll with the same `next_batch` (DC 6.3 step 6).
    static let nonAdvancingGuard = Duration.seconds(1)

    /// The path of the room's directory listing.
    static let listingPath = "/_matrix/client/v3/directory/list/room/!room0:fabric.test"

    /// The path of the room's `/messages`.
    static let messagesPath = "/_matrix/client/v3/rooms/!room0:fabric.test/messages"

    /// The event the server answers the levels' write with.
    static let writtenLevels = "$levels-written:fabric.test"

    /// The server ACL event from before `evil.example` was blocked.
    static let aclBeforeTheBlock = "$acl-before-block:fabric.test"

    /// The levels with Carol at 50, as the server holds them once the edit is written.
    static let levelsWithCarol = #"{"users":{"@alice:fabric.test":100,"@me:fabric.test":100,"@carol:fabric.test":50}}"#

    /// The `/messages` page that fills the gap above the room's live end: the server ACL from before the block, with no
    /// `end`, so the page reaches the room's start.
    static let pageBeforeTheBlock =
        #"{"start":"acl-p0","chunk":[{"event_id":"\#(aclBeforeTheBlock)","room_id":"!room0:fabric.test","type":"m.room.server_acl","state_key":"","sender":"@alice:fabric.test","origin_server_ts":1700000000500,"content":{"allow":["*"],"deny":[]}}]}"#

    /// Whether the scripted `/sync` echoes the levels' write.
    enum LevelsEcho {
        /// Every `/sync` that starts after the write did carries it in the room's timeline.
        case inEveryLaterSync
        /// No `/sync` carries it.
        case never
    }

    /// Scripts the server: an empty `/sync`, so the account is online, and the room's power levels, without Carol until
    /// the write starts and with her at 50 from then on; the write succeeds, and `echo` says whether later syncs carry it.
    static func script(_ transport: HeldTransport, echo: LevelsEcho) {
        transport.answer(.get, syncPath, status: 200, body: #"{"next_batch":"s-levels"}"#)
        transport.answer(.get, levelsPath, status: 200, body: #"{"users":{"@alice:fabric.test":100,"@me:fabric.test":100}}"#)
        transport.answer(.put, levelsPath, status: 200, body: #"{"event_id":"\#(writtenLevels)"}"#)
        transport.answer(.get, levelsPath, status: 200, body: levelsWithCarol, onceStarted: .put, levelsPath)
        switch echo {
        case .inEveryLaterSync:
            let event =
                #"{"event_id":"\#(writtenLevels)","type":"m.room.power_levels","state_key":"","sender":"@me:fabric.test","origin_server_ts":1700000500000,"content":\#(levelsWithCarol)}"#
            transport.answer(
                .get, syncPath, status: 200,
                body: #"{"next_batch":"s-levels-written","rooms":{"join":{"!room0:fabric.test":{"timeline":{"events":[\#(event)],"limited":false}}}}}"#,
                onceStarted: .put, levelsPath)
        case .never:
            break
        }
    }

    /// How long a `sync.setState` write waits for its observation before it reads the key back (`SetStateKind`).
    static let observationDeadline = Duration.seconds(10)

    /// The event the server answers a policy-server write with.
    static let writtenPolicy = "$policy-written:fabric.test"

    /// The content naming `policy.example` as the policy server, as `PolicyServerDiscovery.designation` writes it.
    static let policyContent = #"{"via":"policy.example","public_keys":{"ed25519":"KEY"}}"#

    /// `policyContent` as the server echoes it, its members in another order.
    static let policyEchoContent = #"{"public_keys":{"ed25519":"KEY"},"via":"policy.example"}"#

    /// The room's policy server before it is removed.
    static let namedPolicyServer = SceneState(type: "m.room.policy", content: policyContent)

    /// The path of `room`'s `m.room.policy`.
    static func policyPath(of room: RoomId) -> String {
        "/_matrix/client/v3/rooms/\(room.rawValue)/state/m.room.policy/"
    }

    /// Whether the scripted `/sync` echoes a policy-server write.
    enum PolicyEcho {
        /// Every `/sync` that starts after the write did carries it in the room's timeline with this content.
        case inEveryLaterSync(String)
        /// No `/sync` carries it.
        case never
    }

    /// Scripts the server for a policy-server write in `room`: an empty `/sync`, so the account is online; the write
    /// succeeds, the key reads back as `written` from then on, and `echo` says whether later syncs carry it.
    static func scriptPolicy(_ transport: HeldTransport, in room: RoomId, written: String, echo: PolicyEcho) {
        let path = policyPath(of: room)
        transport.answer(.get, syncPath, status: 200, body: #"{"next_batch":"s-policy"}"#)
        transport.answer(.put, path, status: 200, body: #"{"event_id":"\#(writtenPolicy)"}"#)
        transport.answer(.get, path, status: 200, body: written, onceStarted: .put, path)
        switch echo {
        case .inEveryLaterSync(let content):
            let event =
                #"{"event_id":"\#(writtenPolicy)","type":"m.room.policy","state_key":"","sender":"@me:fabric.test","origin_server_ts":1700000500000,"content":\#(content)}"#
            transport.answer(
                .get, syncPath, status: 200,
                body: #"{"next_batch":"s-policy-written","rooms":{"join":{"\#(room.rawValue)":{"timeline":{"events":[\#(event)],"limited":false}}}}}"#,
                onceStarted: .put, path)
        case .never:
            break
        }
    }

    /// How `change` ends on what the store holds now, without waiting for a commit that might end it: the follow runs as
    /// a tracked task until it ended or parked for the window's next commit (`Activity.quiescent()`) and is then
    /// cancelled, so a follow the store cannot end yet answers `stoppedWaiting`.
    static func endNow(of change: QueuedAdminChange, by settings: RoomSettingsAdmin) async -> CommandEnd {
        let activity = Activity.tracked()
        let follow = activity.root("test.roomSettingsFollow") { await settings.follow(change) }
        await activity.quiescent()
        follow.cancel()
        return await follow.value
    }

    /// A submitter of `account`'s commands as a process of the scene's build without the lease. It writes through its
    /// own inbox and wakes no importer. The owner's next pass comes at the start of the lease or when the test
    /// calls `AccountRuntime.commandsSubmitted()`.
    static func quietCommands(in scene: AppScene, account: AccountKey) async throws -> InboxCommandSubmitter {
        let inbox = try await InboxWriter.open(
            StoreLocation(root: scene.paths, account: account).paths, profile: .host, sealing: scene.custodian.sealingKey(for: account),
            modules: try SchemaModuleSet.inbox)
        return InboxCommandSubmitter(
            inbox: inbox, account: account, role: .app, signals: LocalOnlySignals(), localImports: ImportTrigger(),
            stamping: CommandStamping(build: scene.system.build.bytes, clock: nil))
    }

    /// The window's Room Settings backend recording through `quietCommands(in:account:)`.
    static func quietSettings(of open: OpenWindow) async throws -> RoomSettingsAdmin {
        let settings = open.session.surface.admin.roomSettings
        return RoomSettingsAdmin(
            user: settings.user, commands: try await quietCommands(in: open.scene, account: open.account.key), readers: settings.readers,
            follower: settings.follower, directory: settings.directory, sender: settings.sender)
    }

    /// Returns once the lease's own import passes ran (`AccountRuntime.importPassEnds` counts both): `probe`, recorded
    /// before the launch, was imported by the first, and the second, which found the inbox without its row, pruned its
    /// tombstone. With nothing else recorded since, the importer then waits for its next wakeup. The wait for the two
    /// passes is the scene's, so a runtime whose `importPassEnds` stops counting the lease's passes fails the test once
    /// the scene rests. The store is read once both passes ended, so an import that left no row of the probe, or a second
    /// pass that left its tombstone, fails the test at once. The probe's row is the one `RoomAdminKind` keeps once it succeeded (`keepForDisplay`), so whatever
    /// the probe's request did meanwhile, its row is there.
    static func untilTheLeasesImportPassesRan(probe: Command, in open: OpenWindow) async throws {
        let runtime = try #require(await open.session.surface.owner.runtime())
        let passes = runtime.importPassEnds
        await open.scene.settle { passes.generation >= 2 }
        let intent = IntentID(probe.id)
        let (stored, tombstones) = try await open.scene.read(open.account.key) { snapshot throws(StoreFailure) -> (Bool, Int64) in
            let header = try IntentRecords.header(of: intent, in: snapshot)
            let tombstones = try snapshot.query(CommandTombstones.ofCommand, intent.bytes).first ?? 0
            guard case .found = header else {
                return (false, tombstones)
            }
            return (true, tombstones)
        }
        try #require(stored, "the lease's first import pass left no row of the probe")
        try #require(tombstones == 0, "the lease's second import pass left the probe's tombstone")
    }

    /// Returns once the write `intent` settled: its request to `path` was sent, and neither its row nor an echo row of it
    /// is stored (which before the request would also hold before its import), read now and after each commit of the
    /// window's feed. Every other end fails the test at once instead of leaving it waiting for a settlement that cannot
    /// come: a row that parked, was kept succeeded, failed or was cancelled, no row while its echo row stays (the write
    /// was withdrawn), and no row of an imported command whose request never left.
    static func untilSettled(_ intent: IntentID, writtenAt path: String, in open: OpenWindow) async throws {
        let standing = try await Self.standing(of: intent, writtenAt: path, in: open, waitingIn: [.pending, .awaitingObservation])
        try #require(standing == .settled)
    }

    /// Returns once the write `intent` waits for its observation (the server took its `PUT` to `path`), read now and
    /// after each commit of the window's feed. Every other end fails the test at once instead of leaving it waiting for
    /// a state that cannot come: a row that parked, succeeded, failed or was cancelled, no row once the `PUT` was sent
    /// (the kind settled the write, or it was withdrawn, without waiting for its observation), and no row of an imported
    /// command whose `PUT` never left.
    static func untilAwaitingObservation(_ intent: IntentID, writtenAt path: String, in open: OpenWindow) async throws {
        let standing = try await Self.standing(of: intent, writtenAt: path, in: open, waitingIn: [.pending])
        try #require(standing == .row(.awaitingObservation))
    }

    /// The first standing of the write `intent` outside `waiting`, read now and after each commit of the window's feed:
    /// its row in another state; once its request to `path` was sent, no row, with or without its echo row; and before
    /// that request, no row once the owner imported the command without storing one or ended its row without sending
    /// (`importStanding(of:readers:inbox:)`, the request checked again after it). No row while the command waits in the
    /// inbox ends nothing.
    static func standing(of intent: IntentID, writtenAt path: String, in open: OpenWindow, waitingIn waiting: Set<IntentState>) async throws
        -> WriteStanding?
    {
        let readers = try open.scene.readers(of: open.account.key)
        let inbox = try await Self.inbox(of: open)
        let transport = open.scene.transport
        return await open.scene.committed(feed: open.session.surface.feed) { () async -> WriteStanding? in
            let sent = !transport.requests(.put, path).isEmpty
            let read = try? await readers.read { snapshot throws(StoreFailure) -> WriteStanding? in
                switch try IntentRecords.header(of: intent, in: snapshot) {
                case .found(let header):
                    return waiting.contains(header.state) ? nil : .row(header.state)
                case .noRow:
                    guard sent else {
                        return .unsent
                    }
                    return try SharedDocumentPending.holdsEcho(of: intent, in: snapshot) ? .withdrawn : .settled
                }
            }.value
            guard read == .unsent else {
                return read
            }
            guard await Self.importStanding(of: intent, readers: readers, inbox: inbox) == false, transport.requests(.put, path).isEmpty else {
                return nil
            }
            return .unsent
        }
    }

    /// Returns once the store holds `intent`, read now and after each commit of the window's feed: the command is in the
    /// inbox once its producer returned, so the owner's import always comes. An import that left no row of it fails the
    /// test at once instead of leaving it waiting for a row that cannot come (`importStanding(of:readers:inbox:)`).
    static func untilImported(_ intent: IntentID, in open: OpenWindow) async throws {
        let readers = try open.scene.readers(of: open.account.key)
        let inbox = try await Self.inbox(of: open)
        let imported = await open.scene.committed(feed: open.session.surface.feed) { () async -> Bool? in
            await Self.importStanding(of: intent, readers: readers, inbox: inbox)
        }
        try #require(imported == true)
    }

    /// Where the import of the command `intent` was recorded by stands, its producer having left it in the account's
    /// inbox: `true` once the store holds its intent; `false` once the store shows it imported without one, by its
    /// tombstone without its row, or by the inbox no longer holding it (the importer deletes a row only after the
    /// commit that imported it, and prunes the tombstone only on a later pass that found the inbox without it) while a
    /// read of the store after the inbox's still finds no row; `nil` while it waits in the inbox.
    static func importStanding(of intent: IntentID, readers: ReaderPool, inbox: InboxWriter) async -> Bool? {
        let stored = try? await readers.read { snapshot throws(StoreFailure) -> Bool? in
            guard case .found = try IntentRecords.header(of: intent, in: snapshot) else {
                return try (snapshot.query(CommandTombstones.ofCommand, intent.bytes).first ?? 0) > 0 ? false : nil
            }
            return true
        }.value
        if let stored {
            return stored
        }
        guard let entries = try? await inbox.entries(limit: 10_000), !entries.contains(where: { Self.command(of: $0) == intent.bytes }) else {
            return nil
        }
        return try? await readers.read { snapshot throws(StoreFailure) -> Bool in
            guard case .found = try IntentRecords.header(of: intent, in: snapshot) else {
                return false
            }
            return true
        }.value
    }

    /// The command ID of an inbox row, readable or not.
    static func command(of entry: InboxEntry) -> [UInt8] {
        switch entry {
        case .readable(let row): row.id.bytes
        case .unreadable(_, let id, _): id.bytes
        }
    }

    /// The account's inbox, opened as a process that does not own the account opens it.
    static func inbox(of open: OpenWindow) async throws -> InboxWriter {
        try await InboxWriter.open(
            StoreLocation(root: open.scene.paths, account: open.account.key).paths, profile: .host,
            sealing: open.scene.custodian.sealingKey(for: open.account.key), modules: try SchemaModuleSet.inbox)
    }

    /// Returns once the store holds the event `event`, read now and after each commit of the window's feed.
    static func untilStored(_ event: String, in open: OpenWindow) async throws {
        let readers = try open.scene.readers(of: open.account.key)
        let stored = await open.scene.committed(feed: open.session.surface.feed) { () async -> Bool? in
            let arrivals = try? await readers.read { snapshot throws(StoreFailure) in try snapshot.query(EventArrivalQuery.ofEvent, event) }.value
            return arrivals?.isEmpty == false ? true : nil
        }
        try #require(stored != nil)
    }

    /// The first arrival of the stored event `event`: one element when the store holds it, none otherwise.
    static func arrivals(of event: String, in open: OpenWindow) async throws -> [Int64] {
        try await open.scene.read(open.account.key) { snapshot throws(StoreFailure) in try snapshot.query(EventArrivalQuery.ofEvent, event) }
    }

    /// The number of `imported_command` tombstones of the command whose intent is `intent`.
    static func tombstones(of intent: IntentID, in open: OpenWindow) async throws -> Int64 {
        try await open.scene.read(open.account.key) { snapshot throws(StoreFailure) in
            try snapshot.query(CommandTombstones.ofCommand, intent.bytes).first ?? 0
        }
    }

    /// The gaps of `room`'s main timeline, in timeline order.
    static func mainGaps(of room: RoomId, in open: OpenWindow) async throws -> [GapID] {
        let rows = try await open.scene.read(open.account.key) { snapshot throws(StoreFailure) in
            try snapshot.query(MainTimelineGaps.ofRoom, room.rawValue)
        }
        return try rows.map { try GapID($0) }
    }
}

/// Where a write stood when a wait for it ended.
enum WriteStanding: Sendable, Equatable {
    /// Its request was sent and neither its row nor an echo row of it is stored.
    case settled
    /// Its request was sent and its row is gone, but its echo row stays: it was withdrawn.
    case withdrawn
    /// Its row is in this state.
    case row(IntentState)
    /// Its command was imported, but no row of it is stored and its request was never sent: the import stored none, or
    /// the row ended without the request.
    case unsent
}

/// The `imported_command` tombstones of one command.
private enum CommandTombstones: StoreQuery {
    /// By command ID.
    case ofCommand

    /// The command ID.
    typealias Bindings = [UInt8]
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM imported_command WHERE command_id = ?" }
    /// `work`.
    var module: SchemaModuleID { SchemaModuleID("work") }
}

/// The gap IDs of a room's main timeline.
private enum MainTimelineGaps: StoreQuery {
    /// By room ID.
    case ofRoom

    /// The room ID.
    typealias Bindings = String
    /// The gap ID.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        """
        SELECT i.gap_id FROM timeline_item AS i
        JOIN timeline_sequence AS s ON s.sequence_id = i.sequence_id
        JOIN room_ref AS r ON r.room_nid = s.room_nid
        WHERE r.room_id = ?1 AND s.role = 1 AND i.gap_id IS NOT NULL ORDER BY i.order_key
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
