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
    nonisolated private static func summary(_ id: Int) -> RoomPreviewSummary {
        RoomPreviewSummary(
            id: try! RoomId("!r\(id):example.org"), name: UserText("Room \(id)"), topic: nil, alias: nil, joinedMembers: Int64(id), worldReadable: false,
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
        let time = ManualTimeSource()
        var script = ScriptedRoomGateways.Script()
        script.search = { _, since in
            since == nil
                ? .page(PublicRoomsPage(rooms: [Self.summary(1), Self.summary(2)], next: "next"))
                : .page(PublicRoomsPage(rooms: [Self.summary(3)], next: nil))
        }
        let gateways = ScriptedRoomGateways(script)
        let model = DirectoryModel(directory: gateways, time: time.timeSource)

        model.search(text: " swift ")
        await model.settled()
        await time.settle()
        let first = model.state
        let sleepersAfterFirst = time.sleeperCount
        model.loadMore()
        await model.settled()
        await time.settle()
        let second = model.state

        #expect(first.rooms.map(\.joinedMembers) == [1, 2])
        #expect(first.nextBatch != nil)
        #expect(first.activity == .idle)
        #expect(first.query == "swift")
        #expect(sleepersAfterFirst == 0)
        #expect(second.rooms.map(\.joinedMembers) == [1, 2, 3])
        #expect(second.nextBatch == nil)
        #expect(second.activity == .idle)
        #expect(gateways.asked == ["search swift since -", "search swift since next"])
        #expect(time.sleeperCount == 0)
    }

    /// Typing searches once typing rests, with no Return (C-8): nothing is asked while the person types, then the typed
    /// text is searched, and a refused search leaves no unfiltered list behind but says why and offers Try Again.
    @Test func typedTextIsSearchedWhenTypingRestsAndARefusalIsSaid() async {
        let time = ManualTimeSource()
        var script = ScriptedRoomGateways.Script()
        script.search = { query, _ in
            query.isEmpty
                ? .page(PublicRoomsPage(rooms: [Self.summary(1), Self.summary(2)], next: nil))
                : .failed(.connection(.refused(.forbidden)))
        }
        let gateways = ScriptedRoomGateways(script)
        let model = DirectoryModel(directory: gateways, time: time.timeSource)
        model.search(text: "")
        await model.settled()

        model.typed("lib")
        model.typed("library")
        await time.advance(by: .milliseconds(200))
        let askedWhileTyping = gateways.asked
        await time.advance(by: DirectoryModel.typingPause)
        await model.settled()
        await time.settle()
        let state = model.state

        #expect(askedWhileTyping == ["search  since -"], "\(askedWhileTyping)")
        #expect(gateways.asked == ["search  since -", "search library since -"], "\(gateways.asked)")
        #expect(state.query == "library")
        #expect(state.rooms.isEmpty, "\(state.rooms.map(\.joinedMembers))")
        #expect(state.notice == .failed(.connection(.refused(.forbidden))), "\(String(describing: state.notice))")
        #expect(state.listingRetry != nil)
    }

    /// A newer search makes the older one stale: the older page, answered after the newer one was shown, is discarded
    /// and never appears under the newer query.
    @Test func olderDirectorySearchIsDiscardedOnManualClock() async {
        let release = Gate()
        let time = ManualTimeSource()
        var script = ScriptedRoomGateways.Script()
        script.search = { query, _ in
            if query == "old" {
                await release.wait()
                return .page(PublicRoomsPage(rooms: [Self.summary(1)], next: nil))
            }
            return .page(PublicRoomsPage(rooms: [Self.summary(2)], next: nil))
        }
        let gateways = ScriptedRoomGateways(script)
        let model = DirectoryModel(directory: gateways, time: time.timeSource)
        model.search(text: "old")
        await model.awaitHeld(at: release)

        model.search(text: "new")
        await model.awaitArrival({ await gateways.answers.wait(atLeast: 1) }, "the newer search's answer")
        let newer = model.state
        release.open()
        await model.settled()
        await time.settle()

        #expect(newer.query == "new")
        #expect(newer.activity == .idle)
        #expect(newer.rooms.map(\.joinedMembers) == [2])
        #expect(model.state == newer)
        #expect(time.sleeperCount == 0)
    }

    /// A failed search names the reason at once; a silent one ends timed out exactly at the limit and its late page is
    /// discarded.
    @Test func failedAndSilentDirectorySearchesEndTypedOnAManualClock() async {
        let release = Gate()
        let failingTime = ManualTimeSource()
        let time = ManualTimeSource()
        var failing = ScriptedRoomGateways.Script()
        failing.search = { _, _ in .failed(.connection(.offline)) }
        var silent = ScriptedRoomGateways.Script()
        silent.search = { _, _ in
            await release.wait()
            return .page(PublicRoomsPage(rooms: [], next: nil))
        }
        let failed = DirectoryModel(directory: ScriptedRoomGateways(failing), time: failingTime.timeSource)
        let timed = DirectoryModel(directory: ScriptedRoomGateways(silent), time: time.timeSource)
        failed.search(text: "x")
        timed.search(text: "x")
        await timed.awaitHeld(at: release)
        await time.settle()

        await failed.settled()
        await failingTime.settle()
        await time.advance(by: DirectoryModel.limit - .seconds(1))
        let beforeLimit = timed.state.notice
        await time.advance(by: .seconds(1))
        let timedOut = timed.state
        release.open()
        await timed.settled()

        #expect(failed.state.notice == .failed(.connection(.offline)))
        #expect(failed.state.activity == .idle)
        #expect(failingTime.sleeperCount == 0)
        #expect(beforeLimit == nil)
        #expect(timedOut.notice == .timedOut)
        #expect(timedOut.activity == .idle)
        #expect(timed.state == timedOut)
        #expect(time.sleeperCount == 0)
    }

    @Test func knownRoomCanBeJoinedWhileSearchIsOutstanding() async {
        let page = Gate()
        let time = ManualTimeSource()
        let room = Self.summary(1)
        var script = ScriptedRoomGateways.Script()
        script.search = { _, _ in
            await page.wait()
            return .page(PublicRoomsPage(rooms: [room], next: nil))
        }
        let gateways = ScriptedRoomGateways(script)
        let model = DirectoryModel(directory: gateways, time: time.timeSource)
        model.search(text: "r")
        await model.awaitHeld(at: page)

        model.join(room)
        model.join(room)
        let searching = model.state
        page.open()
        await model.settled()

        #expect(searching.activity == .searching)
        #expect(model.offer(for: room) == .joined)
        #expect(model.state.activity == .idle)
        #expect(model.state.rooms.map(\.id) == [room.id])
        #expect(gateways.asked.filter { $0.hasPrefix("join") } == ["join !r1:example.org"])
    }

    @Test func replacingSearchDoesNotCancelOrDuplicatePendingJoin() async {
        let join = Gate()
        let time = ManualTimeSource()
        let room = Self.summary(1)
        var script = ScriptedRoomGateways.Script()
        script.search = { _, _ in .page(PublicRoomsPage(rooms: [room], next: nil)) }
        script.enter = { _ in
            await join.wait()
            return .failed(.connection(.refused(.forbidden)))
        }
        let gateways = ScriptedRoomGateways(script)
        let model = DirectoryModel(directory: gateways, time: time.timeSource)
        model.join(room)
        await model.awaitHeld(at: join)

        model.search(text: "r")
        await model.awaitArrival({ await gateways.answers.wait(atLeast: 1) }, "the new listing")
        model.join(room)
        join.open()
        await model.settled()

        #expect(model.state.noticeRoom == room.id)
        #expect(model.state.notice == .failed(.connection(.refused(.forbidden))))
        #expect(model.state.activity == .idle)
        #expect(gateways.asked.filter { $0.hasPrefix("join") } == ["join !r1:example.org"])
    }

    /// A queued join suppresses duplicate requests without claiming membership.
    /// A refusal in another room still names the reason and cancels its deadline.
    @Test func directoryJoinMarksTheRoomAndARefusalNamesTheReasonOnAManualClock() async throws {
        let time = ManualTimeSource()
        var script = ScriptedRoomGateways.Script()
        script.search = { _, _ in .page(PublicRoomsPage(rooms: [Self.summary(1), Self.summary(2)], next: nil)) }
        script.enter = { room in room.rawValue == "!r1:example.org" ? .queued : .failed(.connection(.refused(.forbidden))) }
        let gateways = ScriptedRoomGateways(script)
        let model = DirectoryModel(directory: gateways, time: time.timeSource)
        model.search(text: "")
        await model.settled()
        let listed = model.state
        try #require(listed.rooms.count == 2)

        model.join(listed.rooms[0])
        await model.settled()
        let joined = model.state
        model.join(listed.rooms[0])
        model.join(listed.rooms[1])
        await model.settled()
        await time.settle()
        let refused = model.state

        #expect(joined.standing[listed.rooms[0].id] == .joinQueued)
        #expect(joined.activity == .idle)
        #expect(refused.notice == .failed(.connection(.refused(.forbidden))))
        #expect(refused.standing[listed.rooms[0].id] == .joinQueued)
        #expect(model.offer(for: listed.rooms[0]) == .joinQueued)
        model.updateMembership(joined: [listed.rooms[0].id], left: [])
        #expect(model.offer(for: listed.rooms[0]) == .joined)
        model.updateMembership(joined: [], left: [listed.rooms[0].id])
        #expect(model.offer(for: listed.rooms[0]) == .join)
        #expect(gateways.asked.filter { $0.hasPrefix("join") } == ["join !r1:example.org", "join !r2:example.org"])
        #expect(time.sleeperCount == 0)
    }

    nonisolated private static func room(_ name: String, rule: JoinRule?) -> RoomPreviewSummary {
        RoomPreviewSummary(
            id: try! RoomId("!\(name):example.org"), name: UserText(name), topic: nil, alias: nil, joinedMembers: 2, worldReadable: false, guestsCanJoin: true, joinRule: rule)
    }

    /// The model of a directory listing `rooms` through `gateways`, for an account of `capabilities`, once listed.
    private static func listed(
        _ rooms: [RoomPreviewSummary], through gateways: ScriptedRoomGateways, capabilities: LiveCapabilities = LiveCapabilities(.member)
    ) async -> DirectoryModel {
        let model = DirectoryModel(directory: gateways, capabilities: capabilities, time: ManualTimeSource().timeSource)
        model.search(text: "")
        await model.settled()
        return model
    }

    /// Each row offers what its join rule gives (the rule the preview pane shares, as DESIGN [C14] words it for a
    /// directory entry): Join for no rule, `public` and `restricted`, Ask to Join for `knock` and for
    /// `knock_restricted` (whose allowed rooms a directory entry never states), and no button for a room that needs an
    /// invitation; a guest, who is not offered knocking, gets the full-account explanation in place of Ask to Join.
    /// Each row's rule action is the preview's for the same rule.
    @Test func rowsOfferWhatTheirJoinRuleGives() async {
        let rules: [JoinRule?] = [nil, .public, .knock, .restricted, .knockRestricted, .invite, .private, .unknown("org.example.future")]
        let rooms = rules.enumerated().map { Self.room("rule\($0.offset)", rule: $0.element) }
        var script = ScriptedRoomGateways.Script()
        script.search = { _, _ in .page(PublicRoomsPage(rooms: rooms, next: nil)) }
        let member = await Self.listed(rooms, through: ScriptedRoomGateways(script))
        let guest = await Self.listed(
            rooms, through: ScriptedRoomGateways(script),
            capabilities: LiveCapabilities(AccountCapabilities(access: .guest, versions: .known(SupportedVersions(versions: ["v1.19"])))))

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

        #expect(memberOffers == [.join, .join, .askToJoin, .join, .askToJoin, .needsInvitation, .needsInvitation, .needsInvitation])
        #expect(
            guestOffers == [.join, .join, .needsFullAccount(.knock), .join, .needsFullAccount(.knock), .needsInvitation, .needsInvitation, .needsInvitation])
        #expect(previews == rooms.map { RoomPreviewAction($0.joinAction) })
    }

    /// A guest can only join a room known to admit guests.
    @Test func guestOffersReflectTheRoomsAccess() async {
        let knock = Self.room("knock", rule: .knock)
        let closed = RoomPreviewSummary(
            id: Self.id("!closed:example.org"), name: UserText("closed"), topic: nil, alias: nil, joinedMembers: 2, worldReadable: false, guestsCanJoin: false, joinRule: nil)
        let open = RoomPreviewSummary(
            id: Self.id("!open:example.org"), name: UserText("open"), topic: nil, alias: nil, joinedMembers: 2, worldReadable: false, guestsCanJoin: true, joinRule: nil)
        var script = ScriptedRoomGateways.Script()
        script.search = { _, _ in .page(PublicRoomsPage(rooms: [knock, closed, open], next: nil)) }
        let guest = LiveCapabilities(AccountCapabilities(access: .guest, versions: .unknown(.notYetLoaded)))
        let model = await Self.listed([knock, closed, open], through: ScriptedRoomGateways(script), capabilities: guest)

        let offers = [knock, closed, open].map(model.offer(for:))

        #expect(offers == [.needsFullAccount(.knock), .guestsNotAllowed, .join])
        #expect(offers.map(\.caption) == [FormsCopy.guestsCantAsk, FormsCopy.guestsNotAllowed, nil])
    }

    /// The space explorer lists children page by page and joins one at a time; an already joined child is not joined
    /// again, and every answer cancels its deadline.
    @Test func spaceExplorerPagesAndJoinsOneChildOnAManualClock() async throws {
        let time = ManualTimeSource()
        var script = ScriptedRoomGateways.Script()
        script.children = { after in
            after == nil
                ? .page(SpaceChildrenPage(children: [Self.child(1), Self.child(2, joined: true)], nextBatch: "more"))
                : .page(SpaceChildrenPage(children: [Self.child(3)], nextBatch: nil))
        }
        let gateways = ScriptedRoomGateways(script)
        let model = SpaceExplorerModel(space: Self.id("!space:example.org"), browser: gateways, time: time.timeSource)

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

        #expect(first.children.map(\.memberCount) == [1, 2])
        #expect(all.children.map(\.memberCount) == [1, 2, 3])
        #expect(all.activity == .idle)
        #expect(joined.joined == [Self.id("!c1:example.org")])
        #expect(gateways.asked == ["children after -", "children after more", "join !c1:example.org"])
        #expect(time.sleeperCount == 0)
    }

    /// "Join all" asks first, then joins every child not joined yet, one after another, and ends with one report that
    /// names the room that failed; a queued join is kept apart from the answered ones (C-153).
    @Test func joinAllReportsJoinedQueuedAndFailedOnAManualClock() async {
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

        model.joinAll()
        await model.settled()
        let askedBeforeJoin = gateways.asked
        model.confirmJoinAll()
        await model.settled()
        await time.settle()
        let state = model.state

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

        model.joinAll()
        await model.settled()
        model.confirmJoinAll()
        await model.settled()
        await time.settle()
        page.view.layoutSubtreeIfNeeded()
        let queued = try #require(page.roomRows.first { $0.room == "!c1:example.org" }?.accessibilityLabel())
        let joined = try #require(page.roomRows.first { $0.room == "!c2:example.org" }?.accessibilityLabel())

        #expect(!before.contains(FormsCopy.joined), "\(before)")
        #expect(joined.contains(FormsCopy.joined), "\(joined)")
        #expect(!queued.contains(FormsCopy.joined), "\(queued)")
    }

    /// After Join All, a row says Joined only when the server answered its join: a join queued behind the server's
    /// limit says "Will be joined shortly" and offers no Join, as the report under the list counts it (C-153).
    @Test func aQueuedJoinIsNeverDrawnAsJoined() async throws {
        let time = ManualTimeSource()
        var script = ScriptedRoomGateways.Script()
        script.children = { _ in .page(SpaceChildrenPage(children: [Self.child(1), Self.child(2)], nextBatch: nil)) }
        script.join = { room in room.rawValue == "!c1:example.org" ? .queued : .joined }
        let model = SpaceExplorerModel(space: Self.id("!space:example.org"), browser: ScriptedRoomGateways(script), time: time.timeSource)
        let page = SpaceBrowserPageController(model: model, spaceName: "Work", topic: nil)
        _ = page.view
        model.load()
        await model.settled()

        model.joinAll()
        await model.settled()
        model.confirmJoinAll()
        await model.settled()
        await time.settle()
        page.view.layoutSubtreeIfNeeded()
        let queued = try #require(page.roomRows.first { $0.room == "!c1:example.org" })
        let joined = try #require(page.roomRows.first { $0.room == "!c2:example.org" })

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

        let drawn = (groups: groups(), rows: rows())
        let researchGroup = try #require(page.groupHeaders.dropFirst().first, "\(drawn)")
        researchGroup.onClick?()
        let researchCollapsed = (groups: groups(), rows: rows())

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

        let member = footer()
        page.addConversations = { asked += 1 }
        let moderator = footer()
        page.addConversationsButton?.performClick(nil)

        #expect(!member.shown && !member.add, "\(member)")
        #expect(moderator.shown && moderator.add, "\(moderator)")
        #expect(asked == 1)
    }

    /// Join All's report is marked as what it says: "Joined 2 rooms." with a check mark, never the warning triangle of a
    /// failure; a report naming a room that could not be joined keeps the triangle (N28M-2). Mistake: every report drawn
    /// with the triangle, a success looking like a failure.
    @Test(arguments: [false, true])
    func joinAllsReportIsMarkedAsWhatItSays(oneFails: Bool) async throws {
        let time = ManualTimeSource()
        var script = ScriptedRoomGateways.Script()
        script.children = { _ in .page(SpaceChildrenPage(children: [Self.child(1), Self.child(2)], nextBatch: nil)) }
        script.join = { room in oneFails && room.rawValue == "!c2:example.org" ? .failed(.connection(.refused(.forbidden))) : .joined }
        let model = SpaceExplorerModel(space: Self.id("!space:example.org"), browser: ScriptedRoomGateways(script), time: time.timeSource)
        let page = SpaceBrowserPageController(model: model, spaceName: "Work", topic: nil)
        _ = page.view
        model.load()
        await model.settled()

        model.joinAll()
        await model.settled()
        model.confirmJoinAll()
        await model.settled()
        await time.settle()
        page.view.layoutSubtreeIfNeeded()
        let line = try #require(TestViews.all(FormWeatherLine.self, in: page.view).first)

        #expect(line.symbol == (oneFails ? .exclamationmarkTriangle : .checkmark), "\(line.symbol)")
    }

    /// A failed load keeps the children and names the reason, and nothing is left running.
    @Test func failedSpaceLoadNamesTheReasonOnAManualClock() async {
        let time = ManualTimeSource()
        var script = ScriptedRoomGateways.Script()
        script.children = { _ in .failed(.connection(.serverUnavailable)) }
        let model = SpaceExplorerModel(space: Self.id("!space:example.org"), browser: ScriptedRoomGateways(script), time: time.timeSource)

        model.load()
        await model.settled()
        await time.settle()

        #expect(model.state.notice == .failed(.connection(.serverUnavailable)))
        #expect(model.state.activity == .idle)
        #expect(model.state.children.isEmpty)
        #expect(time.sleeperCount == 0)
        #expect(model.runningTasks == 0)
    }
}
