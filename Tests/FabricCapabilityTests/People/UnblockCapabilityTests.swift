import FabricAppRole
import FabricCore
import FabricJSON
import FabricNotify
import FabricPresentation
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// Unblock through the app as it ships (B12 part `ignore`, `ignore_users.md`): Alice blocks Bob, Bob and Carol write in
/// Plans, Alice unblocks Bob, and her Plans then holds what the server holds: Bob's messages from the block in their
/// places among Carol's, with Bob's edit, Carol's reaction and both thread replies, and no notification for any of it.
/// Both servers leave an ignored sender's messages out of `/sync` and `/messages` (tuwunel: messages, reactions and other
/// message-like types; Synapse: every non-state event) and never send them later, so only a refetch after the unblock
/// can bring them; each test first checks that the server withheld them while Bob was blocked.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct UnblockCapabilityTests {
    /// Block and Unblock from the app while Alice reads Lunch: after the unblock Plans shows every message the server
    /// serves Alice, in the server's order, Bob's edit, Carol's reaction and the thread replies on both sides included,
    /// and the refetch posted no notification, not even for Bob's mention of Alice newer than what she read in Plans, which notifies when it arrives live.
    ///
    /// Open: one run on Synapse, among other capability suites, delivered four notifications after the unblock with the
    /// unignore boundary in place (2026-11-13), and eight runs since did not; the failure message names each delivered
    /// notification's sender and text, so the next one says whose messages they were.
    @Test(arguments: HomeserverKind.allCases) func unblockShowsWhatTheyWroteWhileBlockedInPlace(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let world = try await BlockedConversation.make(on: scenario, encryption: .plain)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(world.alice)
            let written = try await world.blockAndWrite(in: app, blocking: .fromTheApp)

            try await app.open(world.lunch)
            let aliceName = try await scenario.server.displayName(of: world.alice.userID, as: world.bob.account)
            let unread = try await world.bob.sendMention(of: world.alice.userID, named: aliceName, saying: "are you there?", to: world.plans)
            try await app.settle("the app at rest in Lunch") { true }
            let notified = try app.deliveredNotifications().count

            // Act
            try await world.unblock(in: app, from: .fromTheApp)
            try await app.settle("the refetch at rest") { true }
            let delivered = try app.deliveredNotifications()
            let notifiedAfter = delivered.count
            try await app.open(world.plans)
            try await app.settle("Bob's messages from the block shown") { app.shownIDs().contains(unread) }

            // Assert
            #expect(written.withheld)
            #expect(notifiedAfter == notified, "delivered after the unblock: \(delivered.map { "\($0.content.subtitle ?? "") | \($0.content.body)" })")
            try await world.expectWhole(in: app, written: written)
        }
    }

    /// The same with the app quit between the unblock and the refetch's page (the page request fails until then): the
    /// relaunched app resumes the recorded refetch and shows the whole conversation.
    @Test(arguments: HomeserverKind.allCases) func aQuitBeforeTheRefetchResumesItAtTheNextLaunch(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let world = try await BlockedConversation.make(on: scenario, encryption: .plain)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(world.alice)
            let written = try await world.blockAndWrite(in: app, blocking: .fromTheApp)
            let refused = try await app.listener.addRule(
                ProxyMatch(method: .get, path: "/messages$", query: ["limit": "100"]),
                .replace(ReplacementResponse(status: 500, body: .json(["errcode": "M_UNKNOWN", "error": "injected"])), forward: .never))
            let mark = try await app.listener.logMark()
            try await world.unblock(in: app, from: .fromTheApp)
            try await app.settle("the refetch's page refused") { await Self.refetchAsked(app, since: mark) }
            let shownAtQuit = app.shownIDs()

            // Act
            try await app.quit()
            try await app.listener.removeRule(refused)
            let again = try await scenario.relaunch(after: app)
            try await again.settle("the account back") { (try? again.session) != nil }
            try await again.open(world.plans)
            try await again.settle("Bob's messages from the block shown") { again.shownIDs().contains(written.bobLast) }

            // Assert
            #expect(written.withheld)
            #expect(!shownAtQuit.contains(written.bobFirst))
            try await world.expectWhole(in: again, written: written)
        }
    }

    /// An encrypted Plans: Bob's messages from the block come back decrypted, since his client shared their keys with
    /// Alice's device while she ignored him (neither server withholds to-device messages from an ignored sender).
    @Test(arguments: HomeserverKind.allCases) func anEncryptedConversationComesBackDecrypted(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let world = try await BlockedConversation.make(on: scenario, encryption: .encrypted)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(world.alice)
            let written = try await world.blockAndWrite(in: app, blocking: .fromTheApp)

            // Act
            try await world.unblock(in: app, from: .fromTheApp)
            try await app.settle("Bob's messages from the block shown") { app.shownIDs().contains(written.bobLast) }

            // Assert
            #expect(written.withheld)
            try await world.expectWhole(in: app, written: written)
        }
    }

    /// Alice blocks and unblocks Bob from another device (her `m.ignored_user_list` written straight at the server): the app
    /// hides his messages, then shows the whole conversation, as for a block made in the app.
    @Test(arguments: HomeserverKind.allCases) func aBlockFromAnotherDeviceEndsTheSame(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let world = try await BlockedConversation.make(on: scenario, encryption: .plain)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(world.alice)
            let written = try await world.blockAndWrite(in: app, blocking: .fromAnotherDevice)

            // Act
            try await world.unblock(in: app, from: .fromAnotherDevice)
            try await app.settle("Bob's messages from the block shown") { app.shownIDs().contains(written.bobLast) }

            // Assert
            #expect(written.withheld)
            try await world.expectWhole(in: app, written: written)
        }
    }

    /// The first sync's snapshot of Plans answered after the Unblock, with the refetch's pages refused until then (the
    /// listener answers every snapshot request 503 until Bob is unblocked, then lets the next one reach the server):
    /// computed after the Unblock, the snapshot carries Bob's messages from the block among Carol's, which the stream
    /// already delivered, and they land where the server's order puts them, in the middle, not after Carol's last. Each
    /// shows once, the refetch that follows adds nothing twice, and none of them notifies. (Carol's messages from the
    /// block may notify once the snapshot lands: they arrived while the room's details were refused.)
    @Test(arguments: HomeserverKind.allCases) func aSnapshotAnsweredAfterTheUnblockPutsTheMessagesInPlace(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let world = try await BlockedConversation.make(on: scenario, encryption: .plain)
            let app = try await scenario.launchApp()
            let initialSyncs = ProxyMatch(method: .get, path: "^/_matrix/client/v3/sync$", since: .absent)
            let held = try await app.listener.addRule(initialSyncs, .hold(name: Self.skeleton, until: .release))
            _ = try await app.signIn(world.alice)
            try await app.listener.removeRule(held)
            let refusedSnapshots = try await app.listener.addRule(initialSyncs, Self.unavailable)
            let skeletons = try await app.listener.release(name: Self.skeleton)
            let written = try await world.blockAndWrite(in: app, blocking: .fromTheApp)
            let refusedPages = try await app.listener.addRule(ProxyMatch(method: .get, path: "/messages$", query: ["limit": "100"]), Self.unavailable)
            let mark = try await app.listener.logMark()
            try await world.unblock(in: app, from: .fromTheApp)
            try await app.settle("the refetch's page refused") { await Self.refetchAsked(app, since: mark) }
            let answeredBeforeTheUnblock = try await Self.initialSyncsAnswered(app)

            // Act
            try await app.listener.removeRule(refusedSnapshots)
            try await Self.pass("Bob's messages placed by the snapshot", in: app, on: scenario) { app.shownIDs().contains(written.bobLast) }
            let placedBySnapshot = app.shownIDs()
            let pagesBeforeSnapshot = try await Self.refetchPagesAnswered(app, since: mark)
            try await app.listener.removeRule(refusedPages)
            try await Self.pass("the refetch's page answered", in: app, on: scenario) { (try? await Self.refetchPagesAnswered(app, since: mark)) ?? 0 > 0 }
            try await app.settle("the refetch at rest") { true }
            let delivered = try app.deliveredNotifications()
            let bobName = try await scenario.server.displayName(of: world.bob.user, as: world.alice)

            // Assert
            let fromBob = delivered.filter { $0.content.subtitle?.contains(bobName) == true }
            let atServer = try await scenario.server.messageEvents(of: world.plans, as: world.alice)
            let messages = atServer.filter { ["m.room.message", "m.room.encrypted"].contains($0.type) && !written.hanging.contains($0.event) }
            #expect(skeletons == 1)
            #expect(written.withheld)
            #expect(answeredBeforeTheUnblock == 1)
            #expect(pagesBeforeSnapshot == 0)
            #expect(placedBySnapshot == messages.map(\.event))
            #expect(fromBob.isEmpty, "Bob's delivered: \(fromBob.map(\.content.body))")
            try await world.expectWhole(in: app, written: written)
        }
    }

    /// Alice is also in six conversations Bob never joined, whose member lists the app holds only in part (lazily loaded,
    /// never opened): the Unblock pages only Plans, and learns that the six are not his by one `/mutual_rooms` list from a
    /// server that says it serves it (v1.19, or MSC2666's stable-path flag), or one member read per room otherwise, never a
    /// page.
    @Test(arguments: HomeserverKind.allCases) func anUnblockPagesOnlyTheConversationsThePersonIsIn(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let world = try await BlockedConversation.make(on: scenario, encryption: .plain)
            let dave = try await scenario.server.registerUser(prefix: "dave")
            let erin = try await scenario.server.registerUser(prefix: "erin")
            var others: [RoomId] = []
            for index in 0..<6 {
                let room = try await world.carol.createRoom(named: "Team \(index)", members: [world.alice, dave, erin])
                _ = try await world.carol.sendText("Carol in team \(index)", to: room)
                others.append(room)
            }
            let app = try await scenario.launchApp()
            _ = try await app.signIn(world.alice)
            let session = try app.session
            try await app.settle("the six conversations listed") {
                let listed = Set(session.listModel.content.items.map(\.id))
                return others.allSatisfy { listed.contains($0) }
            }
            let written = try await world.blockAndWrite(in: app, blocking: .fromTheApp)
            let mark = try await app.listener.logMark()
            let listsShared = try await Self.advertisesMutualRooms(scenario, as: world.alice)

            // Act
            try await world.unblock(in: app, from: .fromTheApp)
            try await app.settle("Bob's messages from the block shown") { app.shownIDs().contains(written.bobLast) }
            try await app.settle("the app at rest") { true }
            let log = try await app.listener.log(since: mark)

            // Assert
            let paths = log.map { $0.path.removingPercentEncoding ?? $0.path }
            let paged = Set(log.filter { $0.path.hasSuffix("/messages") && $0.query["limit"] == "100" }.compactMap { entry in
                ([world.plans, world.lunch] + others).first { (entry.path.removingPercentEncoding ?? entry.path).contains($0.rawValue) }
            })
            let memberReads = paths.filter { $0.contains("/state/m.room.member/\(world.bob.user.rawValue)") }
            let lists = paths.filter { $0.hasSuffix("/mutual_rooms") }
            #expect(written.withheld)
            #expect(paged == [world.plans])
            if listsShared {
                #expect(lists.count == 1)
                #expect(memberReads.isEmpty)
            } else {
                #expect(lists.isEmpty)
                #expect(others.allSatisfy { room in memberReads.contains { $0.contains(room.rawValue) } })
                #expect(memberReads.count <= others.count + 1)
            }
            print("unblock requests on \(server): listed \(listsShared), /mutual_rooms \(lists.count), /versions \(paths.filter { $0.hasSuffix("/versions") }.count), member reads \(memberReads.count), refetched rooms \(paged.count)")
            try await world.expectWhole(in: app, written: written)
        }
    }

    /// Whether the server says to `account` that it serves `/mutual_rooms`: it advertises v1.19 or later, or lists MSC2666's
    /// stable-path flag as true in `unstable_features` (read here from the raw answer, not through the app's route).
    static func advertisesMutualRooms(_ scenario: CapabilityScenario, as account: TestAccount) async throws -> Bool {
        let path = "/_matrix/client/versions"
        let root = try await scenario.server.tenant.request(RawAdminRequest(method: .get, path: path), as: account)
            .requiring(status: 200..<300, path: path).document().root
        let versions = (try? root.decode([String].self, at: "versions")) ?? []
        let flagged = (try? root.member("unstable_features").decode(Bool.self, at: "uk.half-shot.msc2666.query_mutual_rooms.stable")) ?? false
        return flagged || versions.contains { version in
            let parts = version.dropFirst().split(separator: ".").compactMap { Int($0) }
            return version.hasPrefix("v") && parts.count == 2 && (parts[0] > 1 || (parts[0] == 1 && parts[1] >= 19))
        }
    }

    /// The name of the hold on the skeleton.
    private static let skeleton = "skeleton"

    /// 503 without reaching the server: the snapshot's and the refetch's requests are asked again after their backoffs
    /// and spend no attempt.
    private static let unavailable = ProxyFault.replace(
        ReplacementResponse(status: 503, body: .json(["errcode": "M_UNKNOWN", "error": "injected"])), forward: .never)

    /// Moves the clock 30 seconds at a time, at most 120 times (an hour, the longest backoff of either), until `done`:
    /// the snapshot's and the refetch's backoffs after their refused requests, which `settle` never passes.
    static func pass(_ what: String, in app: CapabilityApp, on scenario: CapabilityScenario, until done: () async -> Bool) async throws {
        for _ in 0..<120 {
            try await app.settle("\(what): at rest") { true }
            if await done() {
                return
            }
            try await scenario.server.timeline.advance(by: .seconds(30))
        }
        throw CapabilityFailure.rested(what, report: "not reached within an hour of the clock: \(app.time.report)")
    }

    /// The requests of `/sync` without `since` the server answered 200: the skeleton, then the snapshots.
    static func initialSyncsAnswered(_ app: CapabilityApp) async throws -> Int {
        try await app.listener.log(since: 0).filter { $0.path == "/_matrix/client/v3/sync" && $0.query["since"] == nil && $0.status == 200 }.count
    }

    /// The refetch pages (`/messages`, 100 events) the server answered 200 since `mark`.
    static func refetchPagesAnswered(_ app: CapabilityApp, since mark: Int) async throws -> Int {
        try await app.listener.log(since: mark).filter { $0.path.hasSuffix("/messages") && $0.query["limit"] == "100" && $0.status == 200 }.count
    }

    /// Whether the app asked for a refetch page (`/messages`, 100 events) since `mark`.
    static func refetchAsked(_ app: CapabilityApp, since mark: Int) async -> Bool {
        let log = (try? await app.listener.log(since: mark)) ?? []
        return log.contains { $0.path.hasSuffix("/messages") && $0.query["limit"] == "100" }
    }
}

/// Where a block is made.
enum BlockSide {
    /// Block and Unblock in the app (`IgnoredUsersBackend`).
    case fromTheApp
    /// The account's `m.ignored_user_list` written straight at the server, as another device of Alice's writes it.
    case fromAnotherDevice
}

/// Plans (Bob, Carol, Alice) and Lunch (Carol, Alice), with Bob and Carol as nio counterparts.
@MainActor
struct BlockedConversation {
    /// The scenario.
    let scenario: CapabilityScenario
    /// Bob, whom Alice blocks.
    let bob: CapabilityCounterpart
    /// Carol, whom she never blocks.
    let carol: CapabilityCounterpart
    /// Alice, the app's account.
    let alice: TestAccount
    /// The conversation of the three.
    let plans: RoomId
    /// A conversation without Bob, which Alice reads while she unblocks him.
    let lunch: RoomId

    /// The rooms on `scenario`'s server, Plans encrypted as `encryption` says.
    static func make(on scenario: CapabilityScenario, encryption: FabricTestHarness.RoomEncryption) async throws -> BlockedConversation {
        let bob = try await scenario.server.counterpart(prefix: "bob")
        let carol = try await scenario.server.counterpart(prefix: "carol")
        let alice = try await scenario.server.registerUser(prefix: "alice")
        let plans = try await bob.createRoom(named: "Plans", encryption: encryption, members: [alice, carol.account])
        let lunch = try await carol.createRoom(named: "Lunch", members: [alice])
        return BlockedConversation(scenario: scenario, bob: bob, carol: carol, alice: alice, plans: plans, lunch: lunch)
    }

    /// Bob writes before the block, Alice blocks him on `side` with Plans open, then Bob and Carol write while he is blocked:
    /// Bob's message and its edit, Carol's message, Carol's reaction to Bob's message and her reply in his thread, Bob's
    /// reply in Carol's thread and his last message, and Carol's last, which the app shows once it synced past them all.
    /// Bob's and Carol's clients first wait for Alice's device's keys at the server and sync, so in an encrypted Plans
    /// they share every message's key with her device.
    func blockAndWrite(in app: CapabilityApp, blocking side: BlockSide) async throws -> WrittenWhileBlocked {
        let server = scenario.server
        let alice = alice
        let bob = bob
        try await app.settle("Alice's device's keys at the server", untilAsync: {
            (try? await server.devicesWithKeys(of: alice.userID, as: bob.account))?.isEmpty == false
        })
        try await bob.nio.syncOnce()
        try await carol.nio.syncOnce()
        let before = try await bob.sendText("Bob before the block", to: plans)
        try await app.open(plans)
        try await app.settle("Bob's message from before the block shown") { app.shownIDs().contains(before) }
        try await setBlocked(true, in: app, from: side)
        try await app.settle("Bob's message hidden by the block") { !app.shownIDs().contains(before) }
        try await carol.nio.syncOnce()
        let bobFirst = try await bob.sendText("Bob while blocked", to: plans)
        let carolFirst = try await carol.sendText("Carol while Bob is blocked", to: plans)
        let edit = try await bob.edit(bobFirst, to: "Bob while blocked, edited", in: plans)
        let reaction = try await carol.react(to: bobFirst, with: "👍", in: plans)
        let carolInBobsThread = try await carol.replyInThread(of: bobFirst, latest: bobFirst, with: "Carol in Bob's thread", in: plans)
        let bobInCarolsThread = try await bob.replyInThread(of: carolFirst, latest: carolFirst, with: "Bob in Carol's thread", in: plans)
        let bobLast = try await bob.sendText("Bob's last while blocked", to: plans)
        let carolLast = try await carol.sendText("Carol's last while Bob is blocked", to: plans)
        try await app.settle("Carol's last message shown") { app.shownIDs().contains(carolLast) }
        let shown = app.shownIDs()
        return WrittenWhileBlocked(
            before: before, bobFirst: bobFirst, carolFirst: carolFirst, bobLast: bobLast, carolLast: carolLast,
            hanging: [edit, reaction, carolInBobsThread, bobInCarolsThread],
            withheld: shown.contains(carolFirst) && !shown.contains(bobFirst) && !shown.contains(bobLast))
    }

    /// Unblocks Bob on `side` and settles until the app's list no longer holds him.
    func unblock(in app: CapabilityApp, from side: BlockSide) async throws {
        try await setBlocked(false, in: app, from: side)
    }

    /// Blocks or unblocks Bob on `side`, then settles until the app's ignored users say so (sync echoed the list).
    private func setBlocked(_ blocked: Bool, in app: CapabilityApp, from side: BlockSide) async throws {
        let session = try app.session
        let users = session.surface.ignoredUsers
        switch side {
        case .fromTheApp:
            let capabilities = session.capabilities.current
            let user = bob.user
            // A tracked root of the app's activity, as the Block control's task is: a plain `Task` started inside `act` would
            // inherit a mark whose slot ends with `act`, so the clock could count the app at rest before the change was
            // even submitted, and the settle below would end early ("came to rest before Bob unblocked").
            app.time.activity.root("capability.block") {
                _ = blocked ? await users.ignore(user, capabilities: capabilities) : await users.unignore(user, capabilities: capabilities)
            }
        case .fromAnotherDevice:
            let path = "/_matrix/client/v3/user/\(alice.userID.rawValue.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? alice.userID.rawValue)/account_data/m.ignored_user_list"
            let ignored: JSONValue = blocked ? .object(JSONObject(members: [JSONObject.Member(key: JSONKey(bob.user.rawValue), value: [:])])) : [:]
            _ = try await scenario.server.tenant.request(RawAdminRequest(method: .put, path: path, body: ["ignored_users": ignored]), as: alice)
                .requiring(status: 200..<300, path: path)
        }
        let user = bob.user
        try await app.settle(blocked ? "Bob blocked" : "Bob unblocked") { (try? await users.isIgnored(user)) == blocked }
    }

    /// The app's Plans against the server: the conversation's messages are the server's room messages, in its order, less
    /// the events that hang on others (the edit, the reaction, the thread replies); Bob's message shows its edit and
    /// Carol's reaction, and each thread root counts its one reply.
    func expectWhole(in app: CapabilityApp, written: WrittenWhileBlocked) async throws {
        let atServer = try await scenario.server.messageEvents(of: plans, as: alice)
        let messages = atServer.filter { ["m.room.message", "m.room.encrypted"].contains($0.type) && !written.hanging.contains($0.event) }
        let shown = try app.shownMessages()
        let bobFirst = shown.first { $0.event == written.bobFirst }
        #expect(shown.map(\.event) == messages.map(\.event))
        #expect(messages.map(\.event).contains(written.bobFirst))
        #expect(bobFirst?.text == "Bob while blocked, edited")
        #expect(ReactCapabilityTests.reactions(on: written.bobFirst, in: app).map { "\($0.key) \($0.count)" } == ["👍 1"])
        #expect(ThreadCapabilityTests.replies(of: written.bobFirst, in: app) == .exact(1))
        #expect(ThreadCapabilityTests.replies(of: written.carolFirst, in: app) == .exact(1))
    }
}

/// What Bob and Carol wrote around the block.
struct WrittenWhileBlocked {
    /// Bob's message before the block.
    let before: EventId
    /// Bob's first message during the block.
    let bobFirst: EventId
    /// Carol's first message during the block.
    let carolFirst: EventId
    /// Bob's last message during the block.
    let bobLast: EventId
    /// Carol's last message during the block.
    let carolLast: EventId
    /// The events that hang on others: Bob's edit, Carol's reaction, the two thread replies.
    let hanging: Set<EventId>
    /// Whether the app showed Carol's messages and none of Bob's from the block while he was blocked: the server
    /// withheld them.
    let withheld: Bool
}

extension CapabilityApp {
    /// The events of the shown timeline's message rows, in order.
    func shownIDs() -> [EventId] {
        ((try? shownMessages()) ?? []).map(\.event)
    }
}
