import AppKit
import FabricAPI
import FabricAccount
import FabricCore
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricStrings
import FabricSync
import FabricWork
import FabricTestTime
import Testing

@testable import FabricUI
import FabricTestScratchTesting
import FabricTestViews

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

    /// A search shows its first page and loading more appends the next one; each page's answer cancels its deadline.
    @Test func searchPagesOnAManualClockAndEachPageCancelsItsDeadline() async {
        // Arrange
        let time = ManualTimeSource()
        var script = ScriptedRoomGateways.Script()
        script.search = { _, since in
            since == nil
                ? .page(DirectoryPage(rooms: [Self.summary(1), Self.summary(2)], nextBatch: "next"))
                : .page(DirectoryPage(rooms: [Self.summary(3)], nextBatch: nil))
        }
        let gateways = ScriptedRoomGateways(script)
        let model = DirectoryModel(directory: gateways, time: time.timeSource)

        // Act
        model.search(text: " swift ", server: nil)
        await model.settled()
        await time.settle()
        let first = model.state
        let sleepersAfterFirst = time.sleeperCount
        model.loadMore()
        await model.settled()
        await time.settle()
        let second = model.state

        // Assert
        #expect(first.rooms.map(\.memberCount) == [1, 2])
        #expect(first.hasMore)
        #expect(first.activity == .idle)
        #expect(first.query == DirectoryQuery(text: "swift", server: nil))
        #expect(sleepersAfterFirst == 0)
        #expect(second.rooms.map(\.memberCount) == [1, 2, 3])
        #expect(!second.hasMore)
        #expect(second.activity == .idle)
        #expect(gateways.asked == ["search swift since -", "search swift since next"])
        #expect(time.sleeperCount == 0)
        #expect(model.runningTasks == 0)
    }

    /// Typing searches once typing rests, with no Return (C-8): nothing is asked while the person types, then the typed
    /// text is searched, and a refused search leaves no unfiltered list behind but says why and offers Try Again.
    @Test func typedTextIsSearchedWhenTypingRestsAndARefusalIsSaid() async {
        // Arrange
        let time = ManualTimeSource()
        var script = ScriptedRoomGateways.Script()
        script.search = { query, _ in
            query.text.isEmpty
                ? .page(DirectoryPage(rooms: [Self.summary(1), Self.summary(2)], nextBatch: nil))
                : .failed(.connection(.refused(.forbidden)))
        }
        let gateways = ScriptedRoomGateways(script)
        let model = DirectoryModel(directory: gateways, time: time.timeSource)
        model.search(text: "", server: nil)
        await model.settled()

        // Act
        model.typed("lib")
        model.typed("library")
        await time.advance(by: .milliseconds(200))
        let askedWhileTyping = gateways.asked
        await time.advance(by: DirectoryModel.typingPause)
        await model.settled()
        await time.settle()
        let state = model.state

        // Assert
        #expect(askedWhileTyping == ["search  since -"], "\(askedWhileTyping)")
        #expect(gateways.asked == ["search  since -", "search library since -"], "\(gateways.asked)")
        #expect(state.query == DirectoryQuery(text: "library", server: nil))
        #expect(state.rooms.isEmpty, "\(state.rooms.map(\.memberCount))")
        #expect(state.notice == .failed(.connection(.refused(.forbidden))), "\(String(describing: state.notice))")
        #expect(state.listingRetry != nil)
        #expect(model.runningTasks == 0)
    }

    /// A newer search makes the older one stale: the older page, answered after the newer one was shown, is discarded
    /// and never appears under the newer query.
    @Test func olderDirectorySearchIsDiscardedOnManualClock() async {
        // Arrange
        let release = Gate()
        let time = ManualTimeSource()
        var script = ScriptedRoomGateways.Script()
        script.search = { query, _ in
            if query.text == "old" {
                await release.wait()
                return .page(DirectoryPage(rooms: [Self.summary(1)], nextBatch: nil))
            }
            return .page(DirectoryPage(rooms: [Self.summary(2)], nextBatch: nil))
        }
        let gateways = ScriptedRoomGateways(script)
        let model = DirectoryModel(directory: gateways, time: time.timeSource)
        model.search(text: "old", server: nil)
        await model.awaitHeld(at: release)

        // Act
        model.search(text: "new", server: nil)
        await model.awaitArrival({ await gateways.answers.until(1) }, "the newer search's answer")
        let newer = model.state
        release.open()
        await model.settled()
        await time.settle()

        // Assert
        #expect(newer.query?.text == "new")
        #expect(newer.activity == .idle)
        #expect(newer.rooms.map(\.memberCount) == [2])
        #expect(model.state == newer)
        #expect(model.discardedResults == 1)
        #expect(time.sleeperCount == 0)
        #expect(model.runningTasks == 0)
    }

    /// A failed search names the reason at once; a silent one ends timed out exactly at the limit and its late page is
    /// discarded.
    @Test func failedAndSilentDirectorySearchesEndTypedOnAManualClock() async {
        // Arrange
        let release = Gate()
        let failingTime = ManualTimeSource()
        let time = ManualTimeSource()
        var failing = ScriptedRoomGateways.Script()
        failing.search = { _, _ in .failed(.connection(.offline)) }
        var silent = ScriptedRoomGateways.Script()
        silent.search = { _, _ in
            await release.wait()
            return .page(DirectoryPage(rooms: [], nextBatch: nil))
        }
        let failed = DirectoryModel(directory: ScriptedRoomGateways(failing), time: failingTime.timeSource)
        let timed = DirectoryModel(directory: ScriptedRoomGateways(silent), time: time.timeSource)
        failed.search(text: "x", server: nil)
        timed.search(text: "x", server: nil)
        await timed.awaitHeld(at: release)
        await time.settle()

        // Act
        await failed.settled()
        await failingTime.settle()
        await time.advance(by: DirectoryModel.limit - .seconds(1))
        let beforeLimit = timed.state.notice
        await time.advance(by: .seconds(1))
        let timedOut = timed.state
        release.open()
        await timed.settled()

        // Assert
        #expect(failed.state.notice == .failed(.connection(.offline)))
        #expect(failed.state.activity == .idle)
        #expect(failingTime.sleeperCount == 0)
        #expect(beforeLimit == nil)
        #expect(timedOut.notice == .timedOut)
        #expect(timedOut.activity == .idle)
        #expect(timed.state == timedOut)
        #expect(timed.discardedResults == 1)
        #expect(time.sleeperCount == 0)
    }

    @Test func knownRoomCanBeJoinedWhileSearchIsOutstanding() async {
        // Arrange
        let page = Gate()
        let time = ManualTimeSource()
        let room = Self.summary(1)
        var script = ScriptedRoomGateways.Script()
        script.search = { _, _ in
            await page.wait()
            return .page(DirectoryPage(rooms: [room], nextBatch: nil))
        }
        let gateways = ScriptedRoomGateways(script)
        let model = DirectoryModel(directory: gateways, time: time.timeSource)
        model.search(text: "r", server: nil)
        await model.awaitHeld(at: page)

        // Act
        model.join(room)
        model.join(room)
        let searching = model.state
        page.open()
        await model.settled()

        // Assert
        #expect(searching.activity == .searching)
        #expect(model.offer(for: room) == .joined)
        #expect(model.state.activity == .idle)
        #expect(model.state.rooms.map(\.id) == [room.id])
        #expect(gateways.asked.filter { $0.hasPrefix("join") } == ["join !r1:example.org"])
    }

    @Test func replacingSearchDoesNotCancelOrDuplicatePendingJoin() async {
        // Arrange
        let join = Gate()
        let time = ManualTimeSource()
        let room = Self.summary(1)
        var script = ScriptedRoomGateways.Script()
        script.search = { _, _ in .page(DirectoryPage(rooms: [room], nextBatch: nil)) }
        script.enter = { _, _ in
            await join.wait()
            return .failed(.connection(.refused(.forbidden)))
        }
        let gateways = ScriptedRoomGateways(script)
        let model = DirectoryModel(directory: gateways, time: time.timeSource)
        model.join(room)
        await model.awaitHeld(at: join)

        // Act
        model.search(text: "r", server: nil)
        await model.awaitArrival({ await gateways.answers.until(1) }, "the new listing")
        model.join(room)
        join.open()
        await model.settled()

        // Assert
        #expect(model.state.noticeRoom == room.id)
        #expect(model.state.notice == .failed(.connection(.refused(.forbidden))))
        #expect(model.state.activity == .idle)
        #expect(gateways.asked.filter { $0.hasPrefix("join") } == ["join !r1:example.org"])
    }

    /// Joining a room marks it joined, joining it again is ignored, and a refused join names the reason; every answer
    /// cancels its deadline.
    @Test func directoryJoinMarksTheRoomAndARefusalNamesTheReasonOnAManualClock() async throws {
        // Arrange
        let time = ManualTimeSource()
        var script = ScriptedRoomGateways.Script()
        script.search = { _, _ in .page(DirectoryPage(rooms: [Self.summary(1), Self.summary(2)], nextBatch: nil)) }
        script.enter = { room, _ in room.rawValue == "!r1:example.org" ? .queued : .failed(.connection(.refused(.forbidden))) }
        let gateways = ScriptedRoomGateways(script)
        let model = DirectoryModel(directory: gateways, time: time.timeSource)
        model.search(text: "", server: nil)
        await model.settled()
        let listed = model.state
        try #require(listed.rooms.count == 2)

        // Act
        model.join(listed.rooms[0])
        await model.settled()
        let joined = model.state
        model.join(listed.rooms[0])
        model.join(listed.rooms[1])
        await model.settled()
        await time.settle()
        let refused = model.state

        // Assert
        #expect(joined.joined == [Self.id("!r1:example.org")])
        #expect(joined.activity == .idle)
        #expect(refused.notice == .failed(.connection(.refused(.forbidden))))
        #expect(refused.joined == [Self.id("!r1:example.org")])
        #expect(gateways.asked.filter { $0.hasPrefix("join") } == ["join !r1:example.org", "join !r2:example.org"])
        #expect(time.sleeperCount == 0)
        #expect(model.runningTasks == 0)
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
        let model = DirectoryModel(directory: gateways, capabilities: capabilities, time: ManualTimeSource().timeSource)
        model.search(text: "", server: nil)
        await model.settled()
        return model
    }

    /// A refused restricted join, as the backend reads it.
    nonisolated private static let forbidden = JoinRefusal(intent: .random(), reason: .rejected(try! ErrorCode("M_FORBIDDEN")), guest: .notGuestSpecific)

    /// Each row offers what its join rule gives (the rule the preview pane shares, as DESIGN [C14] words it for a
    /// directory entry): Join for no rule, `public` and `restricted`, Ask to Join for `knock` and for
    /// `knock_restricted` (whose allowed rooms a directory entry never states), and no button for a room that needs an
    /// invitation; a guest, who is not offered knocking, gets the full-account explanation in place of Ask to Join.
    /// Each row's rule action is the preview's for the same rule.
    @Test func rowsOfferWhatTheirJoinRuleGives() async {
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
    @Test func knockRoomsAreKnockedOnWithTheMessage() async {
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
        await model.settled()
        model.knock(worded, message: "  Hi, I'm Sam  ")
        await model.settled()
        let knocked = model.state
        model.knock(worded, message: "again")

        // Assert
        #expect(gateways.asked.filter { !$0.hasPrefix("search") } == ["knock !plain:example.org", "knock !worded:example.org (Hi, I'm Sam)"])
        #expect(knocked.knocked == [plain.id, worded.id])
        #expect(knocked.joined.isEmpty)
        #expect(model.offer(for: worded) == .requestSent)
    }

    /// The rows start from the account's own standing as its store holds it (DESIGN.md 3.16.2): a request made
    /// elsewhere reads "Request sent" with Cancel Request, a ban reads as such with no button, and a room the account is
    /// in reads joined. Cancel Request withdraws the request through the directory and the row offers Ask to Join again.
    @Test func rowsFollowTheStoredStandingAndCancelRequestWithdrawsIt() async {
        // Arrange
        let asked = Self.room("asked", rule: .knock)
        let banned = Self.room("banned", rule: nil)
        let member = Self.room("member", rule: nil)
        var script = ScriptedRoomGateways.Script()
        script.search = { _, _ in .page(DirectoryPage(rooms: [asked, banned, member], nextBatch: nil)) }
        script.standing = { _ in [asked.id: .requestPending, banned.id: .banned, member.id: .joined] }
        let gateways = ScriptedRoomGateways(script)
        let model = await Self.listed([asked, banned, member], through: gateways)
        let before = [asked, banned, member].map(model.offer(for:))
        let page = DirectoryPageController(model: model, server: "example.org")
        let buttons = [asked, banned].map { DirectoryRowsText.buttons(of: $0, offer: model.offer(for: $0), page: page) }

        // Act
        model.cancelRequest(asked)
        await model.settled()
        let after = model.offer(for: asked)
        model.cancelRequest(banned)
        await model.settled()

        // Assert
        #expect(before == [.requestSent, .banned, .joined])
        #expect(buttons == [[FormsCopy.cancelRequest], []])
        #expect(DirectoryRowsText.caption(.banned) == FormsCopy.banned)
        #expect(gateways.asked.filter { !$0.hasPrefix("search") } == ["cancel !asked:example.org"])
        #expect(after == .askToJoin)
    }

    /// A row whose earlier request someone refused (DESIGN.md 3.16.2, [C60]) reads "Your request to join wasn't accepted"
    /// with Ask Again while the room still lets the account ask, and Ask Again sends a new request with its message; a
    /// refused room that turned invite-only gives the needs-an-invitation caption in its place, and a guest the guest
    /// caption.
    @Test func refusedRequestOffersAskAgainWhileTheRoomLetsTheAccountAsk() async {
        // Arrange
        let refused = Self.room("refused", rule: .knock)
        let closed = Self.room("closed", rule: .invite)
        var script = ScriptedRoomGateways.Script()
        script.search = { _, _ in .page(DirectoryPage(rooms: [refused, closed], nextBatch: nil)) }
        script.standing = { _ in [refused.id: .requestRefused, closed.id: .requestRefused] }
        script.enter = { _, action in action == .knock ? .knocked : .joined }
        let gateways = ScriptedRoomGateways(script)
        let model = await Self.listed([refused, closed], through: gateways)
        let offers = [refused, closed].map(model.offer(for:))
        let page = DirectoryPageController(model: model, server: "example.org")
        let buttons = [refused, closed].map { DirectoryRowsText.buttons(of: $0, offer: model.offer(for: $0), page: page) }
        let guest = LiveCapabilities(AccountCapabilities(access: .guest, versions: .unknown(.notYetLoaded)))
        var guestScript = ScriptedRoomGateways.Script()
        guestScript.search = script.search
        guestScript.standing = script.standing
        let guestModel = await Self.listed([refused, closed], through: ScriptedRoomGateways(guestScript), capabilities: guest)

        // Act
        model.knock(refused, message: "Please let me in")
        await model.settled()

        // Assert
        #expect(offers == [.requestNotAccepted, .needsInvitation])
        #expect(offers.map(DirectoryRowsText.caption) == [FormsCopy.requestNotAccepted, FormsCopy.needsInvitation])
        #expect(buttons == [[FormsCopy.askAgain], []])
        #expect(guestModel.offer(for: refused) == .needsFullAccount(.knock))
        #expect(gateways.asked.filter { !$0.hasPrefix("search") } == ["knock !refused:example.org (Please let me in)"])
        #expect(model.offer(for: refused) == .requestSent)
    }

    /// A guest's rows (3.16.2): a knock row reads "Guest accounts can't ask to join" and a room whose chunk says
    /// `guest_can_join` false "This conversation doesn't allow guests", each with Create Account… when the page can open
    /// it; a room that admits guests still offers Join.
    @Test func guestRowsOfferCreateAccountWithTheirCaptions() async {
        // Arrange
        let knock = Self.room("knock", rule: .knock)
        let closed = PublicRoomSummary(
            id: Self.id("!closed:example.org"), name: UserText("closed"), topic: nil, alias: nil, memberCount: 2, worldReadable: false, joinRule: nil,
            guestsCanJoin: false)
        let open = PublicRoomSummary(
            id: Self.id("!open:example.org"), name: UserText("open"), topic: nil, alias: nil, memberCount: 2, worldReadable: false, joinRule: nil,
            guestAccess: .canJoin, guestsCanJoin: true)
        var script = ScriptedRoomGateways.Script()
        script.search = { _, _ in .page(DirectoryPage(rooms: [knock, closed, open], nextBatch: nil)) }
        let guest = LiveCapabilities(AccountCapabilities(access: .guest, versions: .unknown(.notYetLoaded)))
        let model = await Self.listed([knock, closed, open], through: ScriptedRoomGateways(script), capabilities: guest)

        // Act
        let offers = [knock, closed, open].map(model.offer(for:))
        let page = DirectoryPageController(model: model, server: "example.org")
        page.createAccount = {}
        let titles = [knock, closed, open].map { DirectoryRowsText.buttons(of: $0, offer: model.offer(for: $0), page: page) }
        page.createAccount = nil
        let withoutSheet = DirectoryRowsText.buttons(of: knock, offer: model.offer(for: knock), page: page)

        // Assert
        #expect(offers == [.needsFullAccount(.knock), .guestsNotAllowed, .join])
        #expect(offers.map(DirectoryRowsText.caption) == [FormsCopy.guestsCantAsk, FormsCopy.guestsNotAllowed, nil])
        #expect(titles == [[FormsCopy.createAccount], [FormsCopy.createAccount], [FormsCopy.join]])
        #expect(withoutSheet.isEmpty)
    }

    /// A room that needs an invitation is handed to the backend as such, which sends nothing and answers so; the form
    /// says an invitation is needed. Knocking is never offered for it, so asking to join it asks nothing.
    @Test func inviteOnlyRoomsSayAnInvitationIsNeeded() async {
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
        await model.settled()
        let answered = model.state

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
    @Test func refusedRestrictedJoinOffersTheKnock() async {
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
        await model.settled()
        let refused = model.state
        let offered = model.offer(for: room)
        model.knock(room, message: "")
        await model.settled()
        let knocked = model.state
        guest.join(room)
        await guest.settled()
        let guestRefused = guest.state

        // Assert
        #expect(before == .askToJoin)
        #expect(refused.notice == .knockOffered(room.id))
        #expect(offered == .askToJoin)
        #expect(knocked.knocked == [room.id])
        #expect(gateways.asked.filter { !$0.hasPrefix("search") } == ["join !either:example.org", "knock !either:example.org"])
        #expect(guestRefused.notice == .joinRefused(Self.forbidden))
        #expect(guest.offer(for: room) == .needsFullAccount(.knock))
    }


    /// The space explorer lists children page by page and joins one at a time; an already joined child is not joined
    /// again, and every answer cancels its deadline.
    @Test func spaceExplorerPagesAndJoinsOneChildOnAManualClock() async throws {
        // Arrange
        let time = ManualTimeSource()
        var script = ScriptedRoomGateways.Script()
        script.children = { after in
            after == nil
                ? .page(SpaceChildrenPage(children: [Self.child(1), Self.child(2, joined: true)], nextBatch: "more"))
                : .page(SpaceChildrenPage(children: [Self.child(3)], nextBatch: nil))
        }
        let gateways = ScriptedRoomGateways(script)
        let model = SpaceExplorerModel(space: Self.id("!space:example.org"), browser: gateways, time: time.timeSource)

        // Act
        model.load()
        await model.settled()
        let first = model.state
        model.loadMore()
        await model.settled()
        let all = model.state
        try #require(all.children.count == 3)
        model.join(try checked(0, of: all.children, "the space's rooms"))
        await model.settled()
        let joined = model.state
        model.join(try checked(1, of: all.children, "the space's rooms"))
        await model.settled()
        await time.settle()

        // Assert
        #expect(first.children.map(\.memberCount) == [1, 2])
        #expect(all.children.map(\.memberCount) == [1, 2, 3])
        #expect(all.activity == .idle)
        #expect(joined.joined == [Self.id("!c1:example.org")])
        #expect(gateways.asked == ["children after -", "children after more", "join !c1:example.org"])
        #expect(time.sleeperCount == 0)
        #expect(model.runningTasks == 0)
    }

    /// "Join all" asks first, then joins every child not joined yet, one after another, and ends with one report that
    /// names the room that failed; a queued join is kept apart from the answered ones (C-153).
    @Test func joinAllReportsJoinedQueuedAndFailedOnAManualClock() async {
        // Arrange
        let time = ManualTimeSource()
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
        let model = SpaceExplorerModel(space: Self.id("!space:example.org"), browser: gateways, time: time.timeSource)
        model.load()
        await model.settled()
        let listed = model.state

        // Act
        model.joinAll()
        await model.settled()
        let askedBeforeJoin = gateways.asked
        model.confirmJoinAll()
        await model.settled()
        await time.settle()
        let state = model.state

        // Assert
        #expect(listed.children.count == 4)
        #expect(askedBeforeJoin == ["children after -"])
        #expect(state.notice == .joinedAll(JoinAllReport(joined: 1, queued: 1, failed: ["Child 3"])))
        #expect(gateways.asked.filter { $0.hasPrefix("join") } == ["join !c1:example.org", "join !c2:example.org", "join !c3:example.org"])
        #expect(state.joined == [Self.id("!c1:example.org")])
        #expect(state.queued == [Self.id("!c2:example.org")])
        #expect(state.activity == .idle)
        #expect(time.sleeperCount == 0)
        #expect(model.runningTasks == 0)
    }

    /// After Join All, VoiceOver hears a joined row as joined, as the row draws it ("✓ Joined"), and a row whose join is
    /// only queued without it (N28M-9). Mistake: the label kept the unjoined words after the row was drawn Joined.
    @Test func aJoinedRowSaysJoinedToVoiceOver() async throws {
        // Arrange
        let time = ManualTimeSource()
        var script = ScriptedRoomGateways.Script()
        script.children = { _ in .page(SpaceChildrenPage(children: [Self.child(1), Self.child(2)], nextBatch: nil)) }
        script.join = { room in room.rawValue == "!c1:example.org" ? .queued : .joined }
        let model = SpaceExplorerModel(space: Self.id("!space:example.org"), browser: ScriptedRoomGateways(script), time: time.timeSource)
        let page = SpaceBrowserPageController(model: model, spaceName: "Work", topic: nil)
        _ = page.view
        model.load()
        await model.settled()
        page.view.layoutSubtreeIfNeeded()
        let before = try #require(page.roomRows.first { $0.room == "!c2:example.org" }?.accessibilityLabel())

        // Act
        model.joinAll()
        await model.settled()
        model.confirmJoinAll()
        await model.settled()
        await time.settle()
        page.view.layoutSubtreeIfNeeded()
        let queued = try #require(page.roomRows.first { $0.room == "!c1:example.org" }?.accessibilityLabel())
        let joined = try #require(page.roomRows.first { $0.room == "!c2:example.org" }?.accessibilityLabel())

        // Assert
        #expect(!before.contains(FormsCopy.joined), "\(before)")
        #expect(joined.contains(FormsCopy.joined), "\(joined)")
        #expect(!queued.contains(FormsCopy.joined), "\(queued)")
    }

    /// After Join All, a row says Joined only when the server answered its join: a join queued behind the server's
    /// limit says "Will be joined shortly" and offers no Join, as the report under the list counts it (C-153).
    @Test func aQueuedJoinIsNeverDrawnAsJoined() async throws {
        // Arrange
        let time = ManualTimeSource()
        var script = ScriptedRoomGateways.Script()
        script.children = { _ in .page(SpaceChildrenPage(children: [Self.child(1), Self.child(2)], nextBatch: nil)) }
        script.join = { room in room.rawValue == "!c1:example.org" ? .queued : .joined }
        let model = SpaceExplorerModel(space: Self.id("!space:example.org"), browser: ScriptedRoomGateways(script), time: time.timeSource)
        let page = SpaceBrowserPageController(model: model, spaceName: "Work", topic: nil)
        _ = page.view
        model.load()
        await model.settled()

        // Act
        model.joinAll()
        await model.settled()
        model.confirmJoinAll()
        await model.settled()
        await time.settle()
        page.view.layoutSubtreeIfNeeded()
        let queued = try #require(page.roomRows.first { $0.room == "!c1:example.org" })
        let joined = try #require(page.roomRows.first { $0.room == "!c2:example.org" })

        // Assert
        #expect(!queued.metaText.contains(FormsCopy.joined), "\(queued.metaText)")
        #expect(queued.accessibilityLabel()?.contains(FormsCopy.joinQueued) == true, "\(queued.accessibilityLabel() ?? "")")
        #expect(queued.trailingTitles.isEmpty, "\(queued.trailingTitles)")
        #expect(joined.metaText.contains(FormsCopy.joined), "\(joined.metaText)")
        #expect(model.state.notice == .joinedAll(JoinAllReport(joined: 1, queued: 1)))
    }

    /// A subspace's rooms sit under a group of their own named after the subspace, after the space's own group (a deeper
    /// one named with the subspaces above it); the subspace itself stays a row of its parent's group, and collapsing one
    /// group leaves the others drawn (C-155: every child sat under the space's one group, so a subspace's rooms read as
    /// the space's own and the subspace as a plain row).
    /// Mistake: a subspace's rooms under the space's group; no group for a subspace, or one without its parents' names;
    /// collapsing one group hiding another's rooms.
    @Test func aSubspacesRoomsSitUnderAGroupOfTheirOwn() async throws {
        // Arrange
        let space = Self.id("!space:example.org")
        let research = Self.id("!research:example.org")
        let child = { (id: String, name: String, parent: RoomId, isSpace: Bool) in
            SpaceChild(id: Self.id("!\(id):example.org"), name: UserText(name), topic: nil, memberCount: 2, isSpace: isSpace, joined: false, parent: parent)
        }
        let walk = [
            child("general", "General", space, false), child("research", "Research", space, true), child("lab", "Lab", research, false),
            child("papers", "Papers", research, true), child("drafts", "Drafts", Self.id("!papers:example.org"), false), child("random", "Random", space, false),
        ]
        var script = ScriptedRoomGateways.Script()
        script.children = { _ in .page(SpaceChildrenPage(children: walk, nextBatch: nil)) }
        let model = SpaceExplorerModel(space: space, browser: ScriptedRoomGateways(script), time: ManualTimeSource().timeSource)
        let page = SpaceBrowserPageController(model: model, spaceName: "Work", topic: nil)
        _ = page.view
        model.load()
        await model.settled()
        page.view.layoutSubtreeIfNeeded()
        let groups = { page.groupHeaders.map { $0.accessibilityLabel() ?? "" } }
        let rows = { page.roomRows.map(\.room) }

        // Act
        let drawn = (groups: groups(), rows: rows())
        let researchGroup = try #require(page.groupHeaders.dropFirst().first, "\(drawn)")
        researchGroup.onClick?()
        let researchCollapsed = (groups: groups(), rows: rows())

        // Assert
        #expect(drawn.groups == ["Work, expanded", "Research, expanded", "Research › Papers, expanded"], "\(drawn.groups)")
        #expect(drawn.rows == ["!general:example.org", "!research:example.org", "!random:example.org", "!lab:example.org", "!papers:example.org",
                               "!drafts:example.org"], "\(drawn.rows)")
        #expect(researchCollapsed.groups == ["Work, expanded", "Research, collapsed", "Research › Papers, expanded"], "\(researchCollapsed.groups)")
        #expect(researchCollapsed.rows == ["!general:example.org", "!research:example.org", "!random:example.org", "!drafts:example.org"],
                "\(researchCollapsed.rows)")
    }

    /// A person who may add conversations to the space finds Add Conversations… in the browser's footer, also when no
    /// row offers Join and when the space has no conversations yet, and pressing it asks for the space's picker; anyone
    /// else sees no such button, and no footer when nothing can be joined (C-156: the browser offered Remove from Space
    /// but no way to add, and a moderator of a space with nothing to join had no footer at all).
    /// Mistake: the button missing for a moderator, shown to others, hidden with the footer when nothing is joinable, or
    /// pressing it doing nothing.
    @Test func aModeratorFindsAddConversationsInTheFooter() async throws {
        // Arrange
        let space = Self.id("!space:example.org")
        var script = ScriptedRoomGateways.Script()
        script.children = { _ in .page(SpaceChildrenPage(children: [Self.child(1, joined: true)], nextBatch: nil)) }
        let model = SpaceExplorerModel(space: space, browser: ScriptedRoomGateways(script), time: ManualTimeSource().timeSource)
        let page = SpaceBrowserPageController(model: model, spaceName: "Work", topic: nil)
        _ = page.view
        model.load()
        await model.settled()
        var asked = 0
        let footer = { (shown: page.footerShows, add: page.addConversationsButton.map { !$0.isHidden && $0.title == L10n.detailsAddConversations() } ?? false) }

        // Act
        let member = footer()
        page.addConversations = { asked += 1 }
        let moderator = footer()
        page.addConversationsButton?.performClick(nil)

        // Assert
        #expect(!member.shown && !member.add, "\(member)")
        #expect(moderator.shown && moderator.add, "\(moderator)")
        #expect(asked == 1)
    }

    /// Join All's report is marked as what it says: "Joined 2 rooms." with a check mark, never the warning triangle of a
    /// failure; a report naming a room that could not be joined keeps the triangle (N28M-2). Mistake: every report drawn
    /// with the triangle, a success looking like a failure.
    @Test(arguments: [false, true])
    func joinAllsReportIsMarkedAsWhatItSays(oneFails: Bool) async throws {
        // Arrange
        let time = ManualTimeSource()
        var script = ScriptedRoomGateways.Script()
        script.children = { _ in .page(SpaceChildrenPage(children: [Self.child(1), Self.child(2)], nextBatch: nil)) }
        script.join = { room in oneFails && room.rawValue == "!c2:example.org" ? .failed(.connection(.refused(.forbidden))) : .joined }
        let model = SpaceExplorerModel(space: Self.id("!space:example.org"), browser: ScriptedRoomGateways(script), time: time.timeSource)
        let page = SpaceBrowserPageController(model: model, spaceName: "Work", topic: nil)
        _ = page.view
        model.load()
        await model.settled()

        // Act
        model.joinAll()
        await model.settled()
        model.confirmJoinAll()
        await model.settled()
        await time.settle()
        page.view.layoutSubtreeIfNeeded()
        let line = try #require(TestViews.all(FormWeatherLine.self, in: page.view).first)

        // Assert
        #expect(line.symbol == (oneFails ? .exclamationmarkTriangle : .checkmark), "\(line.symbol)")
    }

    /// A failed load keeps the children and names the reason, and nothing is left running.
    @Test func failedSpaceLoadNamesTheReasonOnAManualClock() async {
        // Arrange
        let time = ManualTimeSource()
        var script = ScriptedRoomGateways.Script()
        script.children = { _ in .failed(.connection(.serverUnavailable)) }
        let model = SpaceExplorerModel(space: Self.id("!space:example.org"), browser: ScriptedRoomGateways(script), time: time.timeSource)

        // Act
        model.load()
        await model.settled()
        await time.settle()

        // Assert
        #expect(model.state.notice == .failed(.connection(.serverUnavailable)))
        #expect(model.state.activity == .idle)
        #expect(model.state.children.isEmpty)
        #expect(time.sleeperCount == 0)
        #expect(model.runningTasks == 0)
    }
}
