import FabricAPI
import FabricAccount
import FabricCore
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricSync
import FabricWork
import Testing

@testable import FabricUI

/// The directory and the space explorer: paging, stale results, joining, and "Join all".
@MainActor
struct DirectoryAndSpaceTests {
    /// A directory room.
    nonisolated private static func summary(_ id: Int) -> PublicRoomSummary {
        PublicRoomSummary(
            id: try! RoomId("!r\(id):example.org"), name: UserText("Room \(id)"), topic: nil, alias: nil, memberCount: id, worldReadable: false,
            joinRule: nil)
    }

    /// A child of a space.
    nonisolated private static func child(_ id: Int, joined: Bool = false) -> SpaceChild {
        SpaceChild(id: try! RoomId("!c\(id):example.org"), name: UserText("Child \(id)"), topic: nil, memberCount: id, isSpace: false, joined: joined)
    }

    /// A room id of the scenarios.
    nonisolated private static func id(_ text: String) -> RoomId {
        try! RoomId(text)
    }

    /// A search shows its first page, and loading more appends the next one.
    @Test(.timeLimit(.minutes(1))) func searchShowsItsFirstPageAndLoadMoreAppendsTheNext() async {
        // Arrange
        var script = ScriptedRoomGateways.Script()
        script.search = { _, since in
            since == nil
                ? .page(DirectoryPage(rooms: [Self.summary(1), Self.summary(2)], nextBatch: "next"))
                : .page(DirectoryPage(rooms: [Self.summary(3)], nextBatch: nil))
        }
        let gateways = ScriptedRoomGateways(script)
        let model = DirectoryModel(directory: gateways)

        // Act
        model.search(text: " swift ", server: nil)
        let first = await awaitState(of: model) { $0.activity == .idle && !$0.rooms.isEmpty }
        model.loadMore()
        let second = await awaitState(of: model) { $0.rooms.count == 3 && $0.activity == .idle }

        // Assert
        #expect(first.rooms.map(\.memberCount) == [1, 2])
        #expect(first.hasMore)
        #expect(first.query == DirectoryQuery(text: "swift", server: nil))
        #expect(second.rooms.map(\.memberCount) == [1, 2, 3])
        #expect(!second.hasMore)
        #expect(gateways.asked == ["search swift since -", "search swift since next"])
    }

    /// A newer search makes the older one stale: its late page never appears under the newer query.
    @Test(.timeLimit(.minutes(1))) func olderSearchResultNeverAppearsUnderANewerQuery() async {
        // Arrange
        let release = Gate()
        var script = ScriptedRoomGateways.Script()
        script.search = { query, _ in
            if query.text == "old" {
                await release.wait()
                return .page(DirectoryPage(rooms: [Self.summary(1)], nextBatch: nil))
            }
            return .page(DirectoryPage(rooms: [Self.summary(2)], nextBatch: nil))
        }
        let gateways = ScriptedRoomGateways(script)
        let model = DirectoryModel(directory: gateways)
        model.search(text: "old", server: nil)
        await gateways.waitForCalls(1)

        // Act
        model.search(text: "new", server: nil)
        let state = await awaitState(of: model) { $0.activity == .idle && $0.query?.text == "new" }
        await release.open()
        await yieldUntil { model.discardedResults >= 1 }

        // Assert
        #expect(state.rooms.map(\.memberCount) == [2])
        #expect(model.state.rooms.map(\.memberCount) == [2])
    }

    /// A failed search keeps what was found and names the reason, and a silent one times out.
    @Test(.timeLimit(.minutes(1))) func failedAndSilentSearchesEndTyped() async {
        // Arrange
        let release = Gate()
        let clock = ManualTestClock()
        var failing = ScriptedRoomGateways.Script()
        failing.search = { _, _ in .failed(.connection(.offline)) }
        var silent = ScriptedRoomGateways.Script()
        silent.search = { _, _ in
            await release.wait()
            return .page(DirectoryPage(rooms: [], nextBatch: nil))
        }
        let failed = DirectoryModel(directory: ScriptedRoomGateways(failing))
        let silentGateways = ScriptedRoomGateways(silent)
        let timed = DirectoryModel(directory: silentGateways, clock: clock)
        failed.search(text: "x", server: nil)
        timed.search(text: "x", server: nil)
        await silentGateways.waitForCalls(1)
        await yieldUntil { clock.sleeperCount > 0 }

        // Act
        clock.advance(by: DirectoryModel.limit)
        let failedState = await awaitState(of: failed) { $0.notice != nil }
        let timedState = await awaitState(of: timed) { $0.notice != nil }
        await release.open()

        // Assert
        #expect(failedState.notice == .failed(.connection(.offline)))
        #expect(timedState.notice == .timedOut)
        #expect(timedState.activity == .idle)
    }

    /// Joining a room marks it joined, joining twice is ignored, and a refused join names the reason.
    @Test(.timeLimit(.minutes(1))) func joiningMarksTheRoomAndARefusedJoinNamesTheReason() async {
        // Arrange
        var script = ScriptedRoomGateways.Script()
        script.search = { _, _ in .page(DirectoryPage(rooms: [Self.summary(1), Self.summary(2)], nextBatch: nil)) }
        script.enter = { room, _ in room.rawValue == "!r1:example.org" ? .queued : .failed(.connection(.refused(.forbidden))) }
        let gateways = ScriptedRoomGateways(script)
        let model = DirectoryModel(directory: gateways)
        model.search(text: "", server: nil)
        let listed = await awaitState(of: model) { $0.activity == .idle && $0.rooms.count == 2 }

        // Act
        model.join(listed.rooms[0])
        let joined = await awaitState(of: model) { $0.joined.count == 1 && $0.activity == .idle }
        model.join(listed.rooms[0])
        model.join(listed.rooms[1])
        let refused = await awaitState(of: model) { $0.notice != nil }

        // Assert
        #expect(joined.joined == [Self.id("!r1:example.org")])
        #expect(refused.notice == .failed(.connection(.refused(.forbidden))))
        #expect(refused.joined == [Self.id("!r1:example.org")])
        #expect(gateways.asked.filter { $0.hasPrefix("join") } == ["join !r1:example.org", "join !r2:example.org"])
    }

    /// A directory room of `rule`.
    nonisolated private static func room(_ name: String, rule: JoinRule?) -> PublicRoomSummary {
        PublicRoomSummary(
            id: try! RoomId("!\(name):example.org"), name: UserText(name), topic: nil, alias: nil, memberCount: 2, worldReadable: false, joinRule: rule)
    }

    /// The model of a directory listing `rooms` through `gateways`, for an account of `capabilities`, once listed.
    private static func listed(
        _ rooms: [PublicRoomSummary], through gateways: ScriptedRoomGateways, capabilities: LiveCapabilities = LiveCapabilities(.member)
    ) async -> DirectoryModel {
        let model = DirectoryModel(directory: gateways, capabilities: capabilities)
        model.search(text: "", server: nil)
        _ = await awaitState(of: model) { $0.activity == .idle && $0.rooms.count == rooms.count }
        return model
    }

    /// A refused restricted join, as the backend reads it.
    nonisolated private static let forbidden = JoinRefusal(intent: .random(), reason: .rejected(try! ErrorCode("M_FORBIDDEN")), guest: .notGuestSpecific)

    /// Each row offers what its join rule gives (the rule the preview pane shares, as DESIGN [C14] words it for a
    /// directory entry): Join for no rule, `public` and `restricted`, Ask to Join for `knock` and for
    /// `knock_restricted` (whose allowed rooms a directory entry never states), and no button for a room that needs an
    /// invitation; a guest, who is not offered knocking, gets the full-account explanation in place of Ask to Join.
    /// Each row's rule action is the preview's for the same rule.
    @Test(.timeLimit(.minutes(1))) func rowsOfferWhatTheirJoinRuleGives() async {
        // Arrange
        let rules: [JoinRule?] = [nil, .public, .knock, .restricted, .knockRestricted, .invite, .private, .unknown("org.example.future")]
        let rooms = rules.enumerated().map { Self.room("rule\($0.offset)", rule: $0.element) }
        var script = ScriptedRoomGateways.Script()
        script.search = { _, _ in .page(DirectoryPage(rooms: rooms, nextBatch: nil)) }
        let member = await Self.listed(rooms, through: ScriptedRoomGateways(script))
        let guest = await Self.listed(
            rooms, through: ScriptedRoomGateways(script),
            capabilities: LiveCapabilities(AccountCapabilities(access: .guest, versions: .known(SupportedVersions(versions: ["v1.19"])))))

        // Act
        let memberOffers = rooms.map { member.offer(for: $0) }
        let guestOffers = rooms.map { guest.offer(for: $0) }
        let previews = rooms.map { room in
            UnjoinedRoomPreview(
                summary: RoomPreviewSummary(
                    id: room.id, name: nil, topic: nil, alias: nil, joinedMembers: 2, worldReadable: false, guestsCanJoin: false, avatar: nil,
                    joinRule: room.joinRule, allowedRooms: [], roomType: nil, roomVersion: "11", membership: nil),
                content: .notPeekable
            ).action
        }

        // Assert
        #expect(memberOffers == [.join, .join, .askToJoin, .join, .askToJoin, .needsInvitation, .needsInvitation, .needsInvitation])
        #expect(
            guestOffers == [.join, .join, .needsFullAccount(.knock), .join, .needsFullAccount(.knock), .needsInvitation, .needsInvitation, .needsInvitation])
        #expect(previews == rooms.map { RoomPreviewAction($0.joinAction) })
    }

    /// Joining a knock room from the directory knocks instead of joining, and Ask to Join sends the trimmed message as
    /// the reason; the room then reads Request sent and is not asked again.
    @Test(.timeLimit(.minutes(1))) func knockRoomsAreKnockedOnWithTheMessage() async {
        // Arrange
        let plain = Self.room("plain", rule: .knock)
        let worded = Self.room("worded", rule: .knock)
        var script = ScriptedRoomGateways.Script()
        script.search = { _, _ in .page(DirectoryPage(rooms: [plain, worded], nextBatch: nil)) }
        script.enter = { _, _ in .knocked }
        let gateways = ScriptedRoomGateways(script)
        let model = await Self.listed([plain, worded], through: gateways)

        // Act
        model.join(plain)
        _ = await awaitState(of: model) { $0.knocked.count == 1 && $0.activity == .idle }
        model.knock(worded, message: "  Hi, I'm Sam  ")
        let knocked = await awaitState(of: model) { $0.knocked.count == 2 && $0.activity == .idle }
        model.knock(worded, message: "again")

        // Assert
        #expect(gateways.asked.filter { !$0.hasPrefix("search") } == ["knock !plain:example.org", "knock !worded:example.org (Hi, I'm Sam)"])
        #expect(knocked.knocked == [plain.id, worded.id])
        #expect(knocked.joined.isEmpty)
        #expect(model.offer(for: worded) == .requestSent)
    }

    /// A room that needs an invitation is handed to the backend as such, which sends nothing and answers so; the form
    /// says an invitation is needed. Knocking is never offered for it, so asking to join it asks nothing.
    @Test(.timeLimit(.minutes(1))) func inviteOnlyRoomsSayAnInvitationIsNeeded() async {
        // Arrange
        let closed = Self.room("closed", rule: .invite)
        var script = ScriptedRoomGateways.Script()
        script.search = { _, _ in .page(DirectoryPage(rooms: [closed], nextBatch: nil)) }
        script.enter = { _, action in action == .needsInvitation ? .needsInvitation : .joined }
        let gateways = ScriptedRoomGateways(script)
        let model = await Self.listed([closed], through: gateways)

        // Act
        model.knock(closed, message: "please")
        let afterKnock = gateways.asked.count
        model.join(closed)
        let answered = await awaitState(of: model) { $0.notice != nil }

        // Assert
        #expect(afterKnock == 1)
        #expect(gateways.asked.filter { !$0.hasPrefix("search") } == ["invitation !closed:example.org"])
        #expect(answered.notice == .needsInvitation)
        #expect(answered.joined.isEmpty)
        #expect(answered.knocked.isEmpty)
    }

    /// Joining a `knock_restricted` room applies its restricted rule; when the server refuses that join, the form says
    /// the user can ask instead, the row still offers Ask to Join, and asking knocks. A guest, who is not offered
    /// knocking, sees the refusal instead.
    @Test(.timeLimit(.minutes(1))) func refusedRestrictedJoinOffersTheKnock() async {
        // Arrange
        let room = Self.room("either", rule: .knockRestricted)
        var script = ScriptedRoomGateways.Script()
        script.search = { _, _ in .page(DirectoryPage(rooms: [room], nextBatch: nil)) }
        script.enter = { _, action in action == .knock ? .knocked : .knockOffered(Self.forbidden) }
        let gateways = ScriptedRoomGateways(script)
        let guestGateways = ScriptedRoomGateways(script)
        let model = await Self.listed([room], through: gateways)
        let guest = await Self.listed(
            [room], through: guestGateways,
            capabilities: LiveCapabilities(AccountCapabilities(access: .guest, versions: .known(SupportedVersions(versions: ["v1.19"])))))

        // Act
        let before = model.offer(for: room)
        model.join(room)
        let refused = await awaitState(of: model) { $0.notice != nil }
        let offered = model.offer(for: room)
        model.knock(room, message: "")
        let knocked = await awaitState(of: model) { !$0.knocked.isEmpty }
        guest.join(room)
        let guestRefused = await awaitState(of: guest) { $0.notice != nil }

        // Assert
        #expect(before == .askToJoin)
        #expect(refused.notice == .knockOffered(room.id))
        #expect(offered == .askToJoin)
        #expect(knocked.knocked == [room.id])
        #expect(gateways.asked.filter { !$0.hasPrefix("search") } == ["join !either:example.org", "knock !either:example.org"])
        #expect(guestRefused.notice == .joinRefused(Self.forbidden))
        #expect(guest.offer(for: room) == .needsFullAccount(.knock))
    }

    /// The space explorer lists children page by page and joins them one at a time.
    @Test(.timeLimit(.minutes(1))) func spaceExplorerPagesAndJoinsOneChild() async {
        // Arrange
        var script = ScriptedRoomGateways.Script()
        script.children = { after in
            after == nil
                ? .page(SpaceChildrenPage(children: [Self.child(1), Self.child(2, joined: true)], nextBatch: "more"))
                : .page(SpaceChildrenPage(children: [Self.child(3)], nextBatch: nil))
        }
        let gateways = ScriptedRoomGateways(script)
        let model = SpaceExplorerModel(space: Self.id("!space:example.org"), browser: gateways)

        // Act
        model.load()
        _ = await awaitState(of: model) { $0.activity == .idle && !$0.children.isEmpty }
        model.loadMore()
        let all = await awaitState(of: model) { $0.children.count == 3 && $0.activity == .idle }
        model.join(all.children[0])
        let joined = await awaitState(of: model) { $0.joined.count == 1 && $0.activity == .idle }
        model.join(all.children[1])

        // Assert
        #expect(all.children.map(\.memberCount) == [1, 2, 3])
        #expect(joined.joined == [Self.id("!c1:example.org")])
        #expect(gateways.asked.filter { $0.hasPrefix("join") } == ["join !c1:example.org"])
    }

    /// "Join all" joins every child not joined yet, one after another, and ends with one report.
    @Test(.timeLimit(.minutes(1))) func joinAllEndsWithOneReportCountingJoinedQueuedAndFailed() async {
        // Arrange
        var script = ScriptedRoomGateways.Script()
        script.children = { _ in
            .page(SpaceChildrenPage(children: [Self.child(1), Self.child(2), Self.child(3), Self.child(4, joined: true)], nextBatch: nil))
        }
        script.join = { room in
            switch room.rawValue {
            case "!c1:example.org": .joined
            case "!c2:example.org": .queued
            default: .failed(.connection(.rateLimited(retryAfter: .seconds(30))))
            }
        }
        let gateways = ScriptedRoomGateways(script)
        let model = SpaceExplorerModel(space: Self.id("!space:example.org"), browser: gateways)
        model.load()
        _ = await awaitState(of: model) { $0.activity == .idle && $0.children.count == 4 }

        // Act
        model.joinAll()
        let state = await awaitState(of: model) { if case .joinedAll? = $0.notice { true } else { false } }

        // Assert
        #expect(state.notice == .joinedAll(JoinAllReport(joined: 1, queued: 1, failed: [Self.id("!c3:example.org")], unfinished: 0)))
        #expect(gateways.asked.filter { $0.hasPrefix("join") } == ["join !c1:example.org", "join !c2:example.org", "join !c3:example.org"])
        #expect(state.joined == [Self.id("!c1:example.org"), Self.id("!c2:example.org")])
        #expect(state.activity == .idle)
    }

    /// A failed or silent load keeps the children and names the reason.
    @Test(.timeLimit(.minutes(1))) func failedSpaceLoadNamesTheReason() async {
        // Arrange
        var script = ScriptedRoomGateways.Script()
        script.children = { _ in .failed(.connection(.serverUnavailable)) }
        let model = SpaceExplorerModel(space: Self.id("!space:example.org"), browser: ScriptedRoomGateways(script))

        // Act
        model.load()
        let state = await awaitState(of: model) { $0.notice != nil }

        // Assert
        #expect(state.notice == .failed(.connection(.serverUnavailable)))
        #expect(state.activity == .idle)
    }
}
