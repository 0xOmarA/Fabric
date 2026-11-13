import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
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
            let notifiedAfter = try app.deliveredNotifications().count
            try await app.open(world.plans)
            try await app.settle("Bob's messages from the block shown") { app.shownIDs().contains(unread) }

            // Assert
            #expect(written.withheld)
            #expect(notifiedAfter == notified)
            try await world.expectWhole(in: app, written: written)
        }
    }

    /// The rooms' snapshot (the bootstrap's `/sync` without `since`) is answered only after the unblock, and before the
    /// refetch's page: the server answers it with the list as it is then, so it carries Bob's messages from the block,
    /// and the bootstrap is the first to place them. They are old news all the same: no notification is posted for them,
    /// not even for his mention of Alice, and Plans then shows the whole conversation.
    @Test(arguments: HomeserverKind.allCases) func aSnapshotAnsweredAfterTheUnblockPostsNothing(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let world = try await BlockedConversation.make(on: scenario, encryption: .plain)
            let app = try await scenario.launchApp()
            let initial = try await app.listener.addRule(
                ProxyMatch(method: .get, path: "^/_matrix/client/v3/sync$", since: .absent), .hold(name: Self.snapshot, until: .release))
            _ = try await app.signIn(world.alice)
            let skeletons = try await app.listener.release(name: Self.snapshot)
            let written = try await world.blockAndWrite(in: app, blocking: .fromTheApp)
            try await app.open(world.lunch)
            let aliceName = try await scenario.server.displayName(of: world.alice.userID, as: world.bob.account)
            let unread = try await world.bob.sendMention(of: world.alice.userID, named: aliceName, saying: "are you there?", to: world.plans)
            try await app.settle("the app at rest in Lunch") { true }
            let notified = try app.deliveredNotifications().count
            let refetch = try await app.listener.addRule(
                ProxyMatch(method: .get, path: "/messages$", query: ["limit": "100"]), .hold(name: Self.refetch, until: .release))
            try await world.unblock(in: app, from: .fromTheApp)
            let heldAtUnblock = try await app.listener.pending().holds

            // Act
            try await app.listener.removeRule(initial)
            let snapshots = try await app.listener.release(name: Self.snapshot)
            try await app.settle("the snapshot applied") { true }
            let notifiedAfterSnapshot = try app.deliveredNotifications().count
            try await app.listener.removeRule(refetch)
            _ = try await app.listener.release(name: Self.refetch)
            try await app.settle("the refetch at rest") { true }
            let notifiedAfter = try app.deliveredNotifications().count
            try await app.open(world.plans)
            try await app.settle("Bob's messages from the block shown") { app.shownIDs().contains(unread) }

            // Assert
            #expect(skeletons == 1)
            #expect(heldAtUnblock.contains(Self.snapshot))
            #expect(snapshots == 1)
            #expect(written.withheld)
            #expect(notifiedAfterSnapshot == notified)
            #expect(notifiedAfter == notified)
            try await world.expectWhole(in: app, written: written)
        }
    }

    /// The hold on every `/sync` without `since`: the skeleton is let through, the bootstrap's snapshot kept.
    static let snapshot = "initial-sync"
    /// The hold on the refetch's pages.
    static let refetch = "refetch-page"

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

    /// Alice is also in six conversations Bob never joined, whose member lists the app holds only in part (lazily loaded,
    /// never opened): the Unblock pages only Plans, and learns that the six are not his by one `/mutual_rooms` list from a
    /// server that advertises v1.19, or one member read per room otherwise, never a page.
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
            print("unblock requests on \(server): /mutual_rooms \(lists.count), member reads \(memberReads.count), refetched rooms \(paged.count)")
            try await world.expectWhole(in: app, written: written)
        }
    }

    /// Whether the server advertises v1.19 or later to `account`, the version that serves `/mutual_rooms`.
    static func advertisesMutualRooms(_ scenario: CapabilityScenario, as account: TestAccount) async throws -> Bool {
        let path = "/_matrix/client/versions"
        let root = try await scenario.server.tenant.request(RawAdminRequest(method: .get, path: path), as: account)
            .requiring(status: 200..<300, path: path).document().root
        let versions = (try? root.decode([String].self, at: "versions")) ?? []
        return versions.contains { version in
            let parts = version.dropFirst().split(separator: ".").compactMap { Int($0) }
            return version.hasPrefix("v") && parts.count == 2 && (parts[0] > 1 || (parts[0] == 1 && parts[1] >= 19))
        }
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
            await app.act {
                Task { _ = blocked ? await users.ignore(user, capabilities: capabilities) : await users.unignore(user, capabilities: capabilities) }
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
