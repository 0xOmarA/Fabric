import AppKit
import FabricAPI
@testable import FabricAppRole
import FabricComponents
import FabricCore
import FabricPresentation
import FabricStrings
import FabricTestScratchTesting
import FabricTestTime
import FabricTestViews
import FabricUI
import Testing

@MainActor
@Suite(.serialized, .scratchDirectory)
struct RoomBrowserCompositionTests {
    @Test(arguments: [SidebarLink.draftsAndSent, .threads])
    func leavingAReplyKeepsBothPanesTogetherUntilTheListIsReady(_ page: SidebarLink) async throws {
        let open = try await ThreadCardCompositionTests.launch()
        try await ThreadCardCompositionTests.openFromRepliesBar(open)
        let controller = open.window
        let window = try #require(controller.window as? ShellWindow)
        let reply = try #require(controller.threadCard.composer)
        await open.scene.settle { reply.draftRestored }
        reply.textView.insertText("The first proof", replacementRange: reply.textView.selectedRange())
        controller.openSidebarLink(page)
        try #require(controller.roomBrowser?.waiting != nil)
        #expect(controller.split.isRightCardShown)
        #expect(controller.sideCard.view.isAccessibilityHidden())
        #expect(window.firstResponder !== reply.textView)
        controller.perform(.back)
        window.sendEvent(try ComposerFocusRealWindowTests.key("s", window, code: 1))
        await open.commandsSettled()
        #expect(!controller.sideCard.view.isAccessibilityHidden())
        #expect(controller.threadCard.composer?.textView.string == "The first proofs")
        #expect(controller.pane.composer?.textView.string == "")
        await open.close()
    }

    /// A sidebar page temporarily covers both the room and its thread.
    /// The next word belongs in the editor that was in use before the detour.
    @Test(arguments: [SidebarLink.draftsAndSent, .directories, .threads], [false, true])
    func backFromASidebarPageContinuesInTheSameEditor(page: SidebarLink, replying: Bool) async throws {
        let open = try await ThreadCardCompositionTests.launch()
        try await ThreadCardCompositionTests.openFromRepliesBar(open)
        let controller = open.window
        let window = try #require(controller.window as? ShellWindow)
        let main = try #require(controller.pane.composer)
        let reply = try #require(controller.threadCard.composer)
        await open.scene.settle { main.draftRestored && reply.draftRestored }
        let thread = try #require(reply.draftKey)
        let field = (replying ? reply : main).textView
        try #require(window.makeFirstResponder(field))
        field.insertText("ct", replacementRange: field.selectedRange())
        field.setSelectedRange(NSRange(location: 1, length: 0))
        controller.openSidebarLink(page)
        await open.commandsSettled()
        try #require(controller.visiblePagePlace?.link == page)
        controller.perform(.back)
        window.sendEvent(try ComposerFocusRealWindowTests.key("a", window, code: 0))
        await open.commandsSettled()
        let restored = controller.threadCard.composer
        #expect(restored?.draftKey == thread)
        #expect(restored?.textView.string == (replying ? "cat" : ""))
        #expect(controller.pane.composer?.textView.string == (replying ? "" : "cat"))
        #expect(window.firstResponder === (replying ? restored : controller.pane.composer)?.textView)
        await open.close()
    }

    /// The public room and its lookup and membership endpoints.
    private static let id = "!directory:fabric.test"
    /// The default directory endpoint.
    private static let listingPath = "/_matrix/client/v3/publicRooms"
    /// The stable summary endpoint.
    private static let summaryPath = "/_matrix/client/v1/room_summary/" + id
    /// The unstable summary endpoint allowed by the test server.
    private static let unstablePath = "/_matrix/client/unstable/im.nheko.summary/summary/" + id
    /// The join request counted by the tests.
    private static let joinPath = "/_matrix/client/v3/join/" + id
    /// The knock request counted by the tests.
    private static let knockPath = "/_matrix/client/v3/knock/" + id
    private static let syncPath = "/_matrix/client/v3/sync"
    /// The sync that records the account's join, as the server sends it after the join request.
    private static let joinedSync: String = {
        let me = AppScene.me.rawValue
        let create = #"{"event_id":"$directory-create:fabric.test","type":"m.room.create","state_key":"","sender":"@alice:fabric.test","origin_server_ts":1700000500000,"content":{"room_version":"10"}}"#
        let name = #"{"event_id":"$directory-name:fabric.test","type":"m.room.name","state_key":"","sender":"@alice:fabric.test","origin_server_ts":1700000500001,"content":{"name":"Directory Room"}}"#
        let rule = #"{"event_id":"$directory-rule:fabric.test","type":"m.room.join_rules","state_key":"","sender":"@alice:fabric.test","origin_server_ts":1700000500002,"content":{"join_rule":"public"}}"#
        let alice = #"{"event_id":"$directory-alice:fabric.test","type":"m.room.member","state_key":"@alice:fabric.test","sender":"@alice:fabric.test","origin_server_ts":1700000500003,"content":{"membership":"join"}}"#
        let own = #"{"event_id":"$directory-me:fabric.test","type":"m.room.member","state_key":"\#(me)","sender":"\#(me)","origin_server_ts":1700000500004,"content":{"membership":"join"}}"#
        return #"{"next_batch":"s-joined","rooms":{"join":{"\#(id)":{"state":{"events":[\#(create),\#(name),\#(rule),\#(alice)]},"timeline":{"events":[\#(own)],"limited":false}}}}}"#
    }()

    /// Mistake: Directories' first open mounting People with an empty grid while its own read runs, instead of the
    /// people read as the session started, or, before that read ends, with neither people nor skeleton cards.
    @Test func directoriesFirstOpenShowsThePeopleReadAtTheStartOrSkeletons() async throws {
        let open = try await Self.launch(crowdedIn: [0])
        let session = try #require(open.window.session)
        await open.scene.settle { session.knownPeople != nil }

        open.window.presentDirectory(tab: .people)
        let directory = try #require(open.window.directoryPage)
        _ = directory.view
        let shownAtOnce = directory.people.people.map(\.user)
        let skeletonWithSeed = directory.people.showsLoading
        await open.scene.settle { true }
        let shownAfterRead = directory.people.people.map(\.user)
        open.window.closeRoomBrowser()
        session.directoryPage = nil
        session.knownPeople = nil
        open.window.presentDirectory(tab: .people)
        let unseeded = try #require(open.window.directoryPage)
        _ = unseeded.view
        let skeletonWithoutSeed = unseeded.people.showsLoading && unseeded.people.people.isEmpty
        await open.scene.settle { !unseeded.people.people.isEmpty }
        let skeletonAfterRead = unseeded.people.showsLoading
        await open.close()

        #expect(!shownAtOnce.isEmpty && shownAtOnce == shownAfterRead, "\(shownAtOnce) then \(shownAfterRead)")
        #expect(!skeletonWithSeed)
        #expect(skeletonWithoutSeed)
        #expect(!skeletonAfterRead)
    }

    /// Keep all two hundred keyboard and VoiceOver targets while drawing portraits for the viewport only.
    @Test func peopleKeepTheirTargetsAndRecyclePortraitsThroughFiltering() async throws {
        let open = try await Self.launch(crowdedIn: [0])
        let window = try #require(open.window.window)
        open.window.presentDirectory(tab: .people)
        let page = try #require(open.window.directoryPage)
        let grid = page.people
        await open.scene.settle { grid.people.count >= 2 }
        _ = await open.scene.rest()
        let people = try (0..<200).map { try SearchPerson(user: UserId("@person\($0):fabric.test"), name: "Person \($0)") }
        let document = try #require(grid.scroll.documentView)
        func pictures() -> [PersonPictureView] {
            window.layoutIfNeeded()
            return TestViews.descendants(of: document).compactMap { $0 as? PersonPictureView }
        }

        grid.show(people, own: AppScene.me, presence: { _ in nil })
        let first = pictures()
        let labels = Self.accessibilityLabels(in: document)
        let last = try #require(people.last)
        let moved = grid.focus(last.user)
        let end = pictures()
        let focused = grid.focusedPerson
        grid.show([], own: AppScene.me, presence: { _ in nil })
        let cleared = pictures()
        let released = end.allSatisfy { $0.artworkIdentity == nil }
        grid.show(people, own: AppScene.me, presence: { _ in nil })
        let back = grid.focusFirst()
        let restored = pictures()
        let redrawn = restored.allSatisfy { $0.artworkIdentity != nil }
        await open.close()

        #expect(labels.contains("\(last.name), \(last.user.rawValue)"))
        #expect(!first.isEmpty && first.count < people.count / 2)
        #expect(moved && focused == last.user)
        #expect(!end.isEmpty && end.count < people.count / 2)
        #expect(end.contains { picture in first.contains { $0 === picture } })
        #expect(cleared.isEmpty && released)
        #expect(back && restored.count == first.count && redrawn)
    }

    @Test func longAddressesRemainVisuallyDistinctTogetherAndAfterFiltering() async throws {
        let open = try await Self.launch(crowdedIn: [0])
        let window = try #require(open.window.window)
        SearchWindowTests.resize(window, to: NSSize(width: 470, height: 480))
        open.window.presentDirectory(tab: .people)
        let directory = try #require(open.window.directoryPage)
        await open.scene.settle { !directory.people.people.isEmpty }
        _ = await open.scene.rest()
        let grid = directory.people
        let document = try #require(grid.scroll.documentView)
        let people = try ["digital", "print"].map { suffix in
            SearchPerson(user: try UserId("@operations.team.communication.international.publications.regional.office.\(suffix):example.org"), name: "Jules Jackson")
        }
        // Compare only the first card's address line. Portraits and the
        // accessibility labels could differ even when the visible IDs did not.
        func firstLine(in choices: [SearchPerson]) throws -> Data {
            grid.show(choices, own: AppScene.me, presence: { _ in nil })
            window.layoutIfNeeded()
            document.layoutSubtreeIfNeeded()
            let first = try #require(choices.first)
            let card = try #require(document.subviews.first { $0.accessibilityLabel()?.contains(first.user.rawValue) == true })
            let line = NSRect(x: 76, y: card.bounds.midY, width: card.bounds.width - 92, height: 22)
            let rep = try #require(card.bitmapImageRepForCachingDisplay(in: line))
            card.cacheDisplay(in: line, to: rep)
            return try #require(rep.tiffRepresentation)
        }
        let together = try firstLine(in: people)
        let reversed = try firstLine(in: Array(people.reversed()))
        let digital = try firstLine(in: [people[0]])
        let printTeam = try firstLine(in: [people[1]])
        await open.close()
        #expect(together != reversed)
        #expect(digital != printTeam)
    }

    @Test func peopleKeysFollowThePersonAcrossReorderingAndReturnToSearch() async throws {
        let open = try await Self.launch(crowdedIn: [0])
        let window = try #require(open.window.window)
        open.window.presentDirectory(tab: .people)
        let directory = try #require(open.window.directoryPage)
        await open.scene.settle { directory.people.people.count >= 2 }
        _ = await open.scene.rest()
        window.layoutIfNeeded()
        let people = directory.people.people
        let next = try #require(people.dropFirst().first)
        var opened: UserId?
        directory.people.open = { opened = $0.user }
        let field = directory.peopleField
        let editor = try #require(field.field.currentEditor() as? NSTextView)

        let moved = field.control(field.field, textView: editor, doCommandBy: #selector(NSResponder.moveDown(_:)))
        let right = try ComposerFocusRealWindowTests.key("\u{F703}", window, modifiers: .function, code: 124)
        let enter = try ComposerFocusRealWindowTests.key("\r", window, code: 36)
        window.sendEvent(right)
        let focused = directory.people.focusedPerson == next.user
        var reordered = people
        reordered.swapAt(0, 1)
        directory.people.show(reordered, own: AppScene.me, presence: { _ in nil })
        window.sendEvent(enter)
        Self.pressEscape(in: window)
        let returned = field.field.currentEditor() != nil && open.window.directoryPage === directory
        await open.close()

        #expect(moved && focused)
        #expect(opened == next.user)
        #expect(returned)
    }

    @Test func typingAfterMovingIntoPeopleRefinesTheQueryAndSelectAllStartsOver() async throws {
        let open = try await Self.launch(crowdedIn: [0])
        let window = try #require(open.window.window)
        open.window.presentDirectory(tab: .people)
        let directory = try #require(open.window.directoryPage)
        let field = directory.peopleField
        field.text = "al"
        field.onChange?("al")
        await open.scene.settle { directory.people.people.map(\.user) == [AppScene.alice] }

        let down = try #require(field.onDown)

        #expect(down())
        window.sendEvent(try ComposerFocusRealWindowTests.key("i", window, code: 34))
        let refined = field.text
        await open.scene.settle { directory.people.people.map(\.user) == [AppScene.alice] && down() }
        window.firstResponder?.selectAll(nil)
        window.sendEvent(try ComposerFocusRealWindowTests.key("b", window, code: 11))
        let replaced = field.text
        await open.close()

        #expect(refined == "ali")
        #expect(replaced == "b")
    }

    @Test func openingADirectoryProfileKeepsTheCardWhileItRefreshes() async throws {
        let open = try await Self.launch(crowdedIn: [0])
        open.window.presentDirectory(tab: .people)
        let directory = try #require(open.window.directoryPage)
        directory.peopleField.text = "alice"
        directory.peopleField.onChange?("alice")
        await open.scene.settle { directory.people.people.map(\.user) == [AppScene.alice] }
        let listed = try #require(directory.people.people.first)
        let profile = "/_matrix/client/v3/profile/" + listed.user.rawValue
        let requests = open.scene.transport.count(.get, profile)
        open.scene.transport.hold(.get, profile)

        directory.peopleField.onReturn?()
        let first = open.window.details.panelPerson
        await open.scene.settle { open.scene.transport.count(.get, profile) > requests }
        open.scene.transport.answerOnce(.get, profile, status: 200, body: #"{"displayname":"Alice Updated"}"#)
        await open.scene.settle { open.window.details.panelPerson?.name == "Alice Updated" }
        let refreshed = open.window.details.panelPerson
        await open.close()

        #expect(first?.user == listed.user)
        #expect(first?.name == listed.name)
        #expect(first?.photo == listed.photo)
        #expect(refreshed?.name == "Alice Updated")
        #expect(refreshed?.photo == nil)
    }

    @Test func escapeClosesADirectoryProfileBeforeClearingTheQuery() async throws {
        let open = try await Self.launch(crowdedIn: [0])
        let window = try #require(open.window.window)
        open.window.presentDirectory(tab: .people)
        let directory = try #require(open.window.directoryPage)
        directory.peopleField.text = "alice"
        directory.peopleField.onChange?("alice")
        let profile = "/_matrix/client/v3/profile/" + AppScene.alice.rawValue
        open.scene.transport.answer(.get, profile, status: 200, body: #"{"displayname":"Alice"}"#)

        // Return can precede the local search result.
        directory.peopleField.onReturn?()
        await open.scene.settle { open.window.details.panel != nil }
        #expect(directory.people.people.map(\.user) == [AppScene.alice])
        Self.pressEscape(in: window)
        let kept = directory.peopleField.text
        let closed = open.window.details.panel == nil
        Self.pressEscape(in: window)
        let cleared = directory.peopleField.text
        let keptPage = open.window.directoryPage === directory
        await open.close()

        #expect(closed && kept == "alice")
        #expect(keptPage && cleared.isEmpty)
    }

    @Test func peopleLookupOnlyGoesToTheServerForTheVisibleQuery() async throws {
        let open = try await Self.launch(crowdedIn: [0])
        let path = "/_matrix/client/v3/user_directory/search"
        open.scene.transport.answer(.post, path, status: 200, body: #"{"limited":false,"results":[]}"#)
        open.window.presentDirectory(tab: .people)
        let page = try #require(open.window.directoryPage)
        await open.scene.settle { page.people.people.count >= 2 }
        func advance() async {
            _ = await open.scene.rest()
            await open.scene.time.advance(by: .milliseconds(400))
            _ = await open.scene.rest()
        }

        page.peopleField.text = "alice"
        page.peopleField.onChange?("alice")
        page.show(.rooms)
        await advance()
        let hidden = open.scene.transport.count(.post, path)
        page.show(.people)
        await advance()
        let visible = open.scene.transport.count(.post, path)
        page.show(.rooms)
        page.show(.people)
        await advance()
        let resumed = open.scene.transport.count(.post, path)
        page.peopleField.text = ""
        page.peopleField.onChange?("")
        page.peopleField.text = "alice"
        page.peopleField.onChange?("alice")
        await advance()
        let retried = open.scene.transport.count(.post, path)
        page.peopleField.text = "carol"
        page.peopleField.onChange?("carol")
        open.window.perform(.back)
        await advance()
        let departed = open.scene.transport.count(.post, path)
        await open.close()

        #expect(hidden == 0)
        #expect(visible == 1)
        #expect(resumed == visible)
        #expect(retried == 2)
        #expect(departed == retried)
    }

    @Test func closingACompactProfileGivesTheKeyboardBackToTheSameCard() async throws {
        let open = try await Self.launch(crowdedIn: [0])
        let window = try #require(open.window.window)
        window.setContentSize(CGSize(width: 874, height: 613))
        open.window.presentDirectory(tab: .people)
        let directory = try #require(open.window.directoryPage)
        await open.scene.settle { directory.people.people.contains { $0.user == AppScene.alice } }
        window.layoutIfNeeded()
        let profile = "/_matrix/client/v3/profile/" + AppScene.alice.rawValue
        open.scene.transport.answer(.get, profile, status: 200, body: #"{"displayname":"Alice"}"#)
        #expect(directory.people.focus(AppScene.alice))

        window.sendEvent(try ComposerFocusRealWindowTests.key("\r", window, code: 36))
        await open.scene.settle { open.window.details.panel != nil }
        window.layoutIfNeeded()
        Self.pressEscape(in: window)
        let closed = open.window.details.panel == nil
        let restored = directory.people.focusedPerson
        await open.close()

        #expect(closed)
        #expect(restored == AppScene.alice)
    }

    @Test func profileKeepsThePersonWhenTheGridReturnsAfterResize() async throws {
        let open = try await Self.launch(crowdedIn: [0])
        let window = try #require(open.window.window)
        SearchWindowTests.resize(window, to: CGSize(width: 1220, height: 820))
        open.window.presentDirectory(tab: .people)
        let directory = try #require(open.window.directoryPage)
        await open.scene.settle { directory.people.people.contains { $0.user == AppScene.alice } }
        open.scene.transport.answer(.get, "/_matrix/client/v3/profile/" + AppScene.alice.rawValue, status: 200, body: #"{"displayname":"Alice"}"#)
        try #require(directory.people.focus(AppScene.alice))
        window.sendEvent(try ComposerFocusRealWindowTests.key("\r", window, code: 36))
        await open.scene.settle { open.window.details.panel != nil }
        SearchWindowTests.resize(window, to: CGSize(width: 710, height: 552))
        let stacked = open.window.split.rightCardStacked
        SearchWindowTests.resize(window, to: CGSize(width: 1220, height: 820))
        _ = await open.scene.rest()
        let resumed = directory.people.focusedPerson
        Self.pressEscape(in: window)
        let closed = open.window.details.panel == nil
        let restored = directory.people.focusedPerson
        await open.close()
        #expect(stacked)
        #expect(resumed == AppScene.alice)
        #expect(closed && restored == AppScene.alice)
    }

    /// A narrowing query should leave known matches usable until the server corrects them.
    @Test func publicRoomsStayClickableDuringRefreshAndReappearOnBackspace() async throws {
        let open = try await Self.launch()
        open.window.presentDirectory(tab: .rooms)
        let directory = try #require(open.window.directoryPage)
        let list = directory.rooms
        let search = directory.roomsField
        let original = try await Self.firstResult(in: directory, open: open)
        let idleButtons = original.subviews.compactMap { $0 as? SidebarOutlinedButton }.count
        let transport = open.scene.transport
        transport.hold(.post, Self.listingPath)

        search.text = "director"
        search.onChange?("director")
        let local = list.rows.map(\.name)
        search.onReturn?()
        await open.scene.settle { transport.count(.post, Self.listingPath) == 1 }
        let pending = list.rows.map(\.name)
        let target = list.rowView(at: 0)
        transport.answerOnce(.post, Self.listingPath, status: 200, body: #"{"chunk":[]}"#)
        await open.scene.settle { directory.model.isSettled && list.rows.isEmpty }
        let authoritative = list.rows.isEmpty
        search.text = "dir"
        search.onChange?("dir")
        let widened = list.rows.map(\.name)
        search.text = "other"
        search.onChange?("other")
        let unrelated = list.rows.isEmpty
        await open.close()

        #expect(idleButtons == 0)
        #expect(local == ["Directory Room"])
        #expect(pending == local && target != nil)
        #expect(authoritative)
        #expect(widened == local)
        #expect(unrelated)
        #expect(FormsCopy.members(1) == "1 member")
        #expect(FormsCopy.members(12_345) == "12,345 members")
    }

    /// A delayed directory response may rank matches differently from the local listing.
    @Test func theSelectedRoomFollowsItsIdentityWhenResultsChange() async throws {
        let open = try await Self.launch()
        open.window.presentDirectory(tab: .rooms)
        let directory = try #require(open.window.directoryPage)
        _ = try await Self.firstResult(in: directory, open: open)
        await open.scene.settle { directory.rooms.rows.count == 3 }
        let list = directory.rooms
        let initial = list.rows
        let selected = try #require(initial.firstIndex { $0.name == "Directory Room" })
        list.table.selectRowIndexes(IndexSet(integer: selected), byExtendingSelection: false)

        list.show(initial.reversed(), more: false)
        let moved = list.table.selectedRow
        list.show(initial.filter { $0.name != "Directory Room" }, more: false)
        let absent = list.table.selectedRow
        await open.close()

        #expect(moved == initial.count - selected - 1)
        #expect(absent == -1)
    }

    /// The rail and File commands share a pane that leaves the account’s search intact.
    @Test func browseAndPickLeaveTheSidebarUsableAndKeepTheSearchEditor() async throws {
        let open = try await Self.launch()
        let originalRoom = open.rooms[0]
        let window = try #require(open.window.window)
        let browse = try #require(open.window.createMenu().items.first { $0.action == FabricMenuAction.browsePublicRooms.selector })
        open.window.router.perform(.browsePublicRooms, sender: browse)
        let directory = try #require(open.window.directoryPage)
        let search = directory.roomsField

        let row = try await Self.firstResult(in: directory, open: open)
        if let editor = search.field.currentEditor() {
            editor.string = "partly typed search"
        } else {
            search.text = "partly typed search"
        }
        #expect(row.accessibilityPerformPress())
        let preview = try #require(open.window.roomPreviewPage)
        await Self.waitForOffer(in: preview, open: open)
        let overConversation = preview.view.isDescendant(of: open.window.conversationCard.view)
        let noSheet = open.window.form == nil && window.attachedSheet == nil
        let browseSelected = open.window.createMenu().items.first { $0.action == FabricMenuAction.browsePublicRooms.selector }?.state
        let sidebar = open.session.list.table
        let sidebarUsable = window.contentView.map { sidebar.isDescendant(of: $0) } == true && !sidebar.isHiddenOrHasHiddenAncestor
        Self.pressEscape(in: window)
        let afterEscape = open.window.directoryPage
        let restoredSearch = search.text
        Self.pressEscape(in: window)
        let clearedSearch = search.text.isEmpty && open.window.directoryPage === directory
        Self.pressEscape(in: window)
        let roomAfterEscape = open.session.shownRoom
        let closedByEscape = open.window.directoryPage == nil
        open.window.perform(.joinRoom)
        let reopenedRow = try await Self.firstResult(in: directory, open: open)
        search.text = "next search"
        #expect(reopenedRow.accessibilityPerformPress())
        open.session.open(open.rooms[1], origin: .selection)
        let roomAfterSelection = open.session.shownRoom
        let closedBySelection = open.window.directoryPage == nil && open.window.roomPreviewPage == nil
        open.window.perform(.joinRoom)
        let reopened = open.window.directoryPage
        let draft = reopened?.roomsField.text
        let joins = open.scene.transport.count(.post, Self.joinPath)
        let knocks = open.scene.transport.count(.post, Self.knockPath)
        await open.close()

        #expect(overConversation)
        #expect(noSheet)
        #expect(browseSelected == .on)
        #expect(sidebarUsable)
        #expect(afterEscape === directory && restoredSearch == "partly typed search")
        #expect(clearedSearch)
        #expect(closedByEscape && roomAfterEscape == originalRoom)
        #expect(closedBySelection && roomAfterSelection == open.rooms[1])
        #expect(reopened === directory && draft == "next search")
        #expect(joins == 0 && knocks == 0)
    }

    @Test func returningFromRoomPreviewKeepsTheKeyboardOnTheInspectedRoom() async throws {
        let open = try await Self.launch()
        let window = try #require(open.window.window)
        SearchWindowTests.resize(window, to: NSSize(width: 470, height: 480))
        open.window.presentDirectory(tab: .rooms)
        let page = try #require(open.window.directoryPage)
        _ = try await Self.firstResult(in: page, open: open)
        let index = try #require(page.rooms.rows.firstIndex { $0.name == "Directory Room" })
        let table = page.rooms.table
        try #require(window.makeFirstResponder(table))
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        let enter = try #require(WindowFocusOrderTests.key(.carriageReturn, in: window))
        table.keyDown(with: enter)
        let preview = try #require(open.window.roomPreviewPage)
        await Self.waitForOffer(in: preview, open: open)
        Self.pressEscape(in: window)
        window.layoutIfNeeded()
        #expect(window.firstResponder === table)
        #expect(table.selectedRow == index)
        #expect(table.visibleRect.intersects(table.rect(ofRow: index)))
        await open.close()
    }

    /// A click on a result's name, away from View, previews the room as View does (3.16.1, B-88): the window's hit test
    /// at the name reaches the row, and the press and release the row hears there open the preview without joining.
    @Test func aClickOnAResultsNameShowsItsPreview() async throws {
        let open = try await Self.launch()
        let window = try #require(open.window.window)
        open.window.perform(.joinRoom)
        let directory = try #require(open.window.directoryPage)
        let row = try await Self.firstResult(in: directory, open: open)
        window.contentView?.layoutSubtreeIfNeeded()
        let name = CGPoint(x: min(120, row.bounds.width / 3), y: row.bounds.midY)
        let point = row.convert(name, to: nil)

        let hit = window.contentView?.hitTest(point)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)
            if let event, let hit {
                if type == .leftMouseDown { hit.mouseDown(with: event) } else { hit.mouseUp(with: event) }
            }
        }
        let preview = open.window.roomPreviewPage
        if let preview { await Self.waitForOffer(in: preview, open: open) }
        let joins = open.scene.transport.count(.post, Self.joinPath)
        await open.close()

        #expect(hit === row)
        #expect(preview != nil)
        #expect(joins == 0)
    }

    /// A world-readable room whose history holds no messages says "No messages yet" under its card, unlike a failed or
    /// gated read (C-101), and offers its Join.
    @Test func anEmptyReadableHistorySaysSo() async throws {
        let open = try await Self.launch(readable: true)
        open.scene.transport.answer(
            .get, "/_matrix/client/v3/rooms/" + Self.id + "/initialSync", status: 200,
            body: #"{"room_id":"!directory:fabric.test","messages":{"chunk":[],"start":"s0","end":"s1"},"state":[]}"#)
        open.window.perform(.joinRoom)
        let directory = try #require(open.window.directoryPage)
        let row = try await Self.firstResult(in: directory, open: open)

        #expect(row.accessibilityPerformPress())
        let preview = try #require(open.window.roomPreviewPage)
        await Self.waitForOffer(in: preview, open: open)
        await open.scene.settle {
            if case .showing(let shown) = preview.model.state, case .peeked = shown.content { return true }
            return false
        }
        open.window.window?.layoutIfNeeded()
        let lines = preview.shownLines
        await open.close()

        #expect(lines.contains(L10n.roomPreviewNoMessages()))
        #expect(!lines.contains(L10n.roomPreviewMessagesUnavailable()))
    }

    /// A peeked message is drawn as a transcript row (C-101): its sender's 36 pt picture at the leading edge, the sender
    /// and the time it was sent on the first line, the body under them, and one line to VoiceOver. Fails if the row
    /// keeps the bare "sender  body" label, loses the picture or the time, or puts the body beside the sender.
    @Test func aPeekedMessageIsATranscriptRowWithItsSendersPictureAndTime() async throws {
        let open = try await Self.launch(readable: true)
        let sent: Int64 = 1_764_000_000_000
        let member = #"{"type":"m.room.member","state_key":"@bob:fabric.test","sender":"@bob:fabric.test","event_id":"$m","origin_server_ts":1,"content":{"membership":"join","displayname":"Bob"}}"#
        let message = #"{"type":"m.room.message","sender":"@bob:fabric.test","event_id":"$hello","origin_server_ts":\#(sent),"content":{"msgtype":"m.text","body":"The notes are up."}}"#
        open.scene.transport.answer(
            .get, "/_matrix/client/v3/rooms/" + Self.id + "/initialSync", status: 200,
            body: #"{"room_id":"!directory:fabric.test","messages":{"chunk":[\#(message)],"start":"s0","end":"s1"},"state":[\#(member)]}"#)
        open.window.perform(.joinRoom)
        let directory = try #require(open.window.directoryPage)
        let result = try await Self.firstResult(in: directory, open: open)

        #expect(result.accessibilityPerformPress())
        let preview = try #require(open.window.roomPreviewPage)
        await Self.waitForOffer(in: preview, open: open)
        await open.scene.settle {
            if case .showing(let shown) = preview.model.state, case .peeked = shown.content { return true }
            return false
        }
        open.window.window?.layoutIfNeeded()
        let list = TestViews.descendants(of: preview.view).compactMap { $0 as? RoomPreviewMessageList }.first
        let row = list?.arrangedSubviews.first
        let parts = row.map(TestViews.descendants(of: )) ?? []
        let picture = parts.compactMap { $0 as? AvatarView }.first.map { $0.convert($0.bounds, to: row) }
        let fields = parts.compactMap { $0 as? NSTextField }
        let name = fields.first { $0.stringValue.hasPrefix("Bob") }
        let body = fields.first { $0.stringValue == "The notes are up." }
        let nameFrame = name.map { $0.convert($0.bounds, to: nil) }
        let nameLeading = name.map { $0.convert($0.bounds, to: row).minX }
        let bodyFrame = body.map { $0.convert($0.bounds, to: nil) }
        let spoken = row?.accessibilityLabel()
        let time = TimeFormatter.current.moment(of: ServerInstant(milliseconds: sent))
        await open.close()

        #expect(list?.arrangedSubviews.count == 1)
        #expect(picture?.size == CGSize(width: 36, height: 36), "the sender's picture: \(String(describing: picture))")
        #expect(picture.map { $0.minX <= 0.5 } == true)
        #expect(name?.stringValue == "Bob  " + time, "the sender's line: \(String(describing: name?.stringValue))")
        #expect(nameFrame != nil && bodyFrame != nil && bodyFrame!.maxY <= nameFrame!.minY + 0.5, "the body sits under the sender's line")
        #expect((picture?.maxX ?? .infinity) <= (nameLeading ?? 0), "the picture \(String(describing: picture)) before the sender's line at \(String(describing: nameLeading))")
        #expect(spoken == "Bob: The notes are up.")
    }

    /// Only a recorded join replaces the preview and moves the keyboard.
    /// A gap left by sync can wait on the server. The composer must work before it fills, without advancing the clock.
    @Test(arguments: [false, true]) func joinStaysInThePreviewUntilMembershipAndThenFocusesTheComposer(olderGap: Bool) async throws {
        let open = try await Self.launch(incremental: true, messages: 3)
        let room = try RoomId(Self.id)
        let window = try #require(open.window.window)
        open.window.perform(.joinRoom)
        let directory = try #require(open.window.directoryPage)
        let row = try await Self.firstResult(in: directory, open: open)
        #expect(row.accessibilityPerformPress())
        let preview = try #require(open.window.roomPreviewPage)
        await Self.waitForOffer(in: preview, open: open)
        open.scene.transport.hold(.post, Self.joinPath)
        let body: String
        if olderGap {
            open.scene.transport.hold(.get, "/_matrix/client/v3/rooms/" + Self.id + "/messages")
            body = Self.joinedSync.replacingOccurrences(of: #""limited":false"#, with: #""limited":true,"prev_batch":"older""#)
        } else {
            body = Self.joinedSync
        }

        preview.actionButton.performClick(nil)
        await open.scene.settle { open.scene.transport.count(.post, Self.joinPath) == 1 }
        let wasWaitingInPlace = open.window.roomPreviewPage === preview && !preview.actionButton.isEnabled
        let acceptedAt = open.scene.time.timeSource.continuousNow
        open.scene.transport.answerOnce(.get, Self.syncPath, status: 200, body: body)
        open.scene.transport.answerOnce(.post, Self.joinPath, status: 200, body: #"{"room_id":"!directory:fabric.test"}"#)
        await open.scene.settle {
            open.session.shownRoom == room && open.window.roomPreviewPage == nil && open.window.pane.composer != nil
                && open.window.shownFacts?.room == room && open.window.timeline.showsFirstRows && !open.window.paneCurtainShows
        }
        let focused = window.firstResponder === open.window.pane.composer?.textView
        let elapsed = acceptedAt.duration(to: open.scene.time.timeSource.continuousNow)
        let readyBeforeHistory = open.window.timeline.firstScreenReady
        let stayedDisabled = !preview.actionButton.isEnabled
        let selected = open.session.list.selectedRoom
        let stillInCard = window.contentView.map { open.window.conversationCard.view.isDescendant(of: $0) } == true
        let joins = open.scene.transport.count(.post, Self.joinPath)
        await open.close()

        #expect(wasWaitingInPlace)
        #expect(stayedDisabled)
        #expect(readyBeforeHistory)
        #expect(elapsed < MainWindowController.paneCurtainBound)
        #expect(focused)
        #expect(selected == room)
        #expect(stillInCard)
        #expect(joins == 1)
    }

    /// The listing stays on screen with its locally resolved offer even before room details arrive.
    @Test func aListedRoomKeepsItsNameAndJoinButtonDuringRefresh() async throws {
        let open = try await Self.launch()
        open.scene.transport.hold(.get, Self.summaryPath)
        open.scene.transport.hold(.get, Self.unstablePath)
        open.window.perform(.joinRoom)
        let directory = try #require(open.window.directoryPage)
        let row = try await Self.firstResult(in: directory, open: open)

        #expect(row.accessibilityPerformPress())
        let page = try #require(open.window.roomPreviewPage)
        await Self.waitForOffer(in: page, open: open)
        let listed = page.shownLines.contains("Directory Room")
        let skeletons = TestViews.all(SkeletonPlaceholderRow.self, in: page.view).count
        let joins = open.scene.transport.count(.post, Self.joinPath)
        await open.close()

        #expect(listed)
        #expect(skeletons == 0)
        #expect(joins == 0)
    }

    /// An unlisted link still needs its summary. VoiceOver announces the placeholder while the room loads (C-18).
    @Test func aPreviewBeingReadDrawsItsSkeleton() async throws {
        let open = try await Self.launch()
        open.scene.transport.hold(.get, Self.summaryPath)
        open.scene.transport.hold(.get, Self.unstablePath)
        let room = try RoomId("!directory:fabric.test")

        open.window.presentRoomPreview(.room(room), via: [], in: open.session)
        let page = try #require(open.window.roomPreviewPage)
        page.view.layoutSubtreeIfNeeded()
        let skeletons = TestViews.all(SkeletonPlaceholderRow.self, in: page.view).count
        let spinners = TestViews.all(SlackSpinnerView.self, in: page.view).count
        let loading = Self.accessibilityLabels(in: page.view).contains(L10n.roomPreviewLoading())
        await open.close()

        #expect(skeletons >= 1, "no skeleton while the room is read")
        #expect(spinners == 0, "a spinner stands in the card's place")
        #expect(loading)
    }

    /// The accessibility labels of every view under `root`.
    static func accessibilityLabels(in root: NSView) -> [String] {
        ([root.accessibilityLabel()].compactMap { $0 }) + root.subviews.flatMap { accessibilityLabels(in: $0) }
    }

    /// Retry preserves the room introduction obtained from the public listing.
    @Test func aFailedSummaryKeepsTheListedRoomAndRetryUsesTheSamePreview() async throws {
        let open = try await Self.launch()
        let failure = #"{"errcode":"M_UNKNOWN","error":"temporarily unavailable"}"#
        open.scene.transport.answerOnce(.get, Self.summaryPath, status: 503, body: failure)
        open.scene.transport.answerOnce(.get, Self.unstablePath, status: 503, body: failure)
        open.window.perform(.joinRoom)
        let directory = try #require(open.window.directoryPage)
        let row = try await Self.firstResult(in: directory, open: open)

        #expect(row.accessibilityPerformPress())
        let page = try #require(open.window.roomPreviewPage)
        await open.scene.settle {
            if case .showing(let preview) = page.model.state { return preview.summaryFailure != nil }
            return false
        }
        open.window.window?.layoutIfNeeded()
        let fallback = page.shownLines.contains("Directory Room")
        let retry = try #require(TestViews.all(FormButton.self, in: page.view).first { $0.title == FormsCopy.tryAgain })
        retry.performClick(nil)
        await Self.waitForOffer(in: page, open: open)
        await open.scene.settle {
            if case .showing(let preview) = page.model.state { return preview.summaryFailure == nil }
            return false
        }
        let same = open.window.roomPreviewPage === page && page.shownLines.contains("Directory Room")
        await open.close()

        #expect(fallback)
        #expect(same)
    }

    /// Invite-only and knock rooms each offer only the server’s available path: the invite-only one its caption, the knock
    /// one Ask to Join. (The invite-only case came to rest without its caption under load, UNSTABLE 02:05 and 04:34,
    /// because the preview's summary read was a task the scene did not track; restored with that read in the account's
    /// census, UNSTABLE-9.)
    @Test(arguments: ["invite", "knock"])
    func previewsHonorTheRoomsJoinRule(_ rule: String) async throws {
        let open = try await Self.launch(rule: rule)
        open.window.perform(.joinRoom)
        let directory = try #require(open.window.directoryPage)
        let row = try await Self.firstResult(in: directory, open: open)

        #expect(row.accessibilityPerformPress())
        let preview = try #require(open.window.roomPreviewPage)
        await open.scene.settle {
            open.window.window?.layoutIfNeeded()
            return rule == "invite" ? !preview.caption.isHidden : !preview.actionButton.isHidden
        }
        let buttonTitle = preview.actionButton.isHidden ? nil : preview.actionButton.title
        let caption = preview.caption.isHidden ? nil : preview.caption.stringValue
        let joins = open.scene.transport.count(.post, Self.joinPath)
        let knocks = open.scene.transport.count(.post, Self.knockPath)
        await open.close()

        #expect(buttonTitle == (rule == "knock" ? FormsCopy.askToJoin : nil))
        #expect(caption == (rule == "invite" ? FormsCopy.needsInvitation : nil))
        #expect(joins == 0 && knocks == 0)
    }

    /// A summary the server refuses for good (the room is not there, or not for this account) keeps the listed room and
    /// says why with no Try Again, which could only be refused again; one the server could not answer offers Try Again
    /// (C-299: a 403 offered Try Again under "You can't preview this conversation"). Fails if a refusal offers Try Again,
    /// if a failed answer does not, or if the listed room leaves the page.
    @Test(arguments: [(403, "M_FORBIDDEN", false), (404, "M_NOT_FOUND", false), (503, "M_UNKNOWN", true)])
    func aRefusedSummaryOffersTryAgainOnlyWhenItMayHelp(_ status: Int, _ code: String, _ retries: Bool) async throws {
        let open = try await Self.launch()
        let body = #"{"errcode":"\#(code)","error":"refused"}"#
        open.scene.transport.answerOnce(.get, Self.summaryPath, status: status, body: body)
        open.scene.transport.answerOnce(.get, Self.unstablePath, status: status, body: body)
        open.window.perform(.joinRoom)
        let directory = try #require(open.window.directoryPage)
        let row = try await Self.firstResult(in: directory, open: open)

        #expect(row.accessibilityPerformPress())
        let page = try #require(open.window.roomPreviewPage)
        await open.scene.settle {
            if case .showing(let preview) = page.model.state { return preview.summaryFailure != nil }
            return false
        }
        open.window.window?.layoutIfNeeded()
        let kept = page.shownLines.contains("Directory Room")
        let offered = TestViews.all(FormButton.self, in: page.view).contains { $0.title == FormsCopy.tryAgain }
        await open.close()

        #expect(kept)
        #expect(offered == retries, "\(status): Try Again \(offered ? "offered" : "not offered")")
    }

    @Test func backRestoresEachDirectoryVisitAndForwardReturnsToTheSelectedRoom() async throws {
        let open = try await Self.launch(messages: 2)
        let window = open.window
        func choose(_ room: Int) async throws {
            window.perform(.joinRoom)
            let page = try #require(window.directoryPage)
            let query = "Room \(room)"
            page.roomsField.text = query
            page.roomsField.onChange?(query)
            var filter = DirectoriesRoomFilter()
            filter.membership = room == 1 ? .joined : .all
            page.choose(filter)
            await open.scene.settle { page.rooms.rows.contains { $0.name == query } }
            #expect(page.pressRow(named: query))
            await open.scene.settle { open.session.shownRoom == open.rooms[room] && window.directoryPage == nil }
        }
        try await choose(1)
        try await choose(0)
        window.perform(.back)
        _ = await open.scene.rest()
        #expect(window.directoryPage?.roomsField.text == "Room 0")
        window.perform(.back)
        await open.scene.settle { open.session.shownRoom == open.rooms[1] && window.directoryPage == nil }
        window.perform(.back)
        _ = await open.scene.rest()
        let previous = try #require(window.directoryPage)
        #expect(previous.tab == .rooms)
        #expect(previous.roomsField.text == "Room 1")
        #expect(previous.roomFilter.membership == .joined)
        #expect(open.session.list.currentLink == .directories)
        window.perform(.forward)
        _ = await open.scene.rest()
        #expect(window.directoryPage == nil && open.session.shownRoom == open.rooms[1])
        await open.close()
    }

    /// The first result, both filters and the sort control can all be reached in the shortest window.
    @Test func aCompactDirectoryKeepsTheFirstRowInSight() async throws {
        let open = try await Self.launch()
        let window = try #require(open.window.window)
        open.window.perform(.joinRoom)
        let directory = try #require(open.window.directoryPage)
        directory.show(.rooms)
        window.setContentSize(CGSize(width: 472, height: 480))
        _ = try await Self.firstResult(in: directory, open: open)
        let result = try #require(directory.rooms.rowView(at: 0))
        let membership = directory.membershipSelect.frame
        let type = directory.typeSelect.frame
        let sort = directory.sortSelect.frame
        let visible = result.visibleRect.height
        let height = result.bounds.height
        let keyboard = directory.rooms.table.selectionHighlightStyle
        window.setContentSize(CGSize(width: 1_074, height: 520))
        window.layoutIfNeeded()
        let before = directory.membershipSelect.frame.minY
        window.setContentSize(CGSize(width: 1_074, height: 764))
        window.layoutIfNeeded()
        let after = directory.membershipSelect.frame.minY
        await open.close()

        #expect(!membership.intersects(type) && !type.intersects(sort) && !membership.intersects(sort))
        #expect(visible >= height - 1 && visible > 0)
        #expect(keyboard != .none)
        #expect(after == before)
    }

    @Test func theMembershipFilterStaysInPlaceWhenItNarrowsTheDirectory() async throws {
        let open = try await Self.launch()
        let browse = try #require(open.window.createMenu().items.first { $0.action == FabricMenuAction.browsePublicRooms.selector })
        open.window.router.perform(.browsePublicRooms, sender: browse)
        let directory = try #require(open.window.directoryPage)
        directory.show(.rooms)
        _ = try await Self.firstResult(in: directory, open: open)
        await open.scene.settle { directory.rooms.rows.count == 3 }
        directory.view.layoutSubtreeIfNeeded()
        let top = directory.membershipSelect.frame.minY

        var other = DirectoriesRoomFilter()
        other.membership = .notJoined
        directory.choose(other)
        let unjoined = directory.rooms.rows.map(\.name)
        let otherTitle = directory.membershipSelect.committedChoice
        var mine = DirectoriesRoomFilter()
        mine.membership = .joined
        directory.choose(mine)
        let joined = directory.rooms.rows.map(\.name)
        directory.view.layoutSubtreeIfNeeded()
        let filteredTop = directory.membershipSelect.frame.minY
        await open.close()

        #expect(filteredTop == top)
        #expect(unjoined == ["Directory Room"])
        #expect(otherTitle == L10n.directoriesPageFilterNotJoined())
        #expect(joined.count == 2 && !joined.contains("Directory Room"))
    }

    /// A fast server can answer before the space membership read. Neither the cached grid nor a public room
    /// should be available to click outside the selected space, even in the first frame.
    @Test func aSpaceNeverPaintsTheAccountWideDirectoryWhileReadingMembership() async throws {
        let open = try await Self.launch(space: "Work", spaceChildren: [0], crowdedIn: [1])
        let carol = try UserId("@carol:fabric.test")
        let space = try RoomId("!space:fabric.test")
        open.session.knownPeople = [SearchPerson(user: carol, name: "Carol", photo: nil)]
        open.session.chooseScope(.space(space))
        open.window.presentDirectory(tab: .people)
        let directory = try #require(open.window.directoryPage)
        let firstPeople = directory.people.people.map(\.user)
        let placeholders = directory.people.showsLoading
        await open.scene.settle { !directory.people.people.isEmpty && directory.rooms.rows.map(\.name) == ["Room 0"] }
        let afterRead = directory.people.people.map(\.user)

        open.session.chooseScope(.all)
        await open.scene.settle {
            directory.people.people.contains { $0.user == carol } && directory.rooms.rows.count == 3
        }
        let allRooms = directory.rooms.rows.count
        open.session.chooseScope(.space(space))
        directory.readJoinedRooms()
        let oldRooms = directory.rooms.rows.map(\.name)
        let oldPeople = directory.people.people.map(\.user)
        await open.scene.settle { directory.rooms.rows.map(\.name) == ["Room 0"] && !directory.people.people.isEmpty }
        let names = directory.rooms.rows.map(\.name)
        let people = directory.people.people.map(\.user)
        await open.close()

        #expect(firstPeople.isEmpty && placeholders)
        #expect(!afterRead.isEmpty && !afterRead.contains(carol))
        #expect(allRooms == 3)
        #expect(oldRooms.isEmpty && oldPeople.isEmpty)
        #expect(names == ["Room 0"])
        #expect(!people.isEmpty && !people.contains(carol))
    }

    /// A join updates the room list before the background index has necessarily filled in its people.
    @Test func openPeopleFollowsJoinsAndLeavesOnAnotherDevice() async throws {
        let open = try await Self.launch(incremental: true)
        open.window.presentDirectory(tab: .people)
        let page = try #require(open.window.directoryPage)
        let carol = try UserId("@carol:fabric.test")
        await open.scene.settle { page.people.people.contains { $0.user == AppScene.alice } }
        let join = Self.joinedSync.replacingOccurrences(of: AppScene.alice.rawValue, with: carol.rawValue)
        open.scene.transport.answerOnce(.get, Self.syncPath, status: 200, body: join)
        await open.scene.settle { page.people.people.contains { $0.user == carol } }

        let me = AppScene.me.rawValue
        let event = #"{"event_id":"$left:fabric.test","type":"m.room.member","state_key":"\#(me)","sender":"\#(me)","origin_server_ts":1700000600000,"content":{"membership":"leave"}}"#
        let leave = #"{"next_batch":"s-left","rooms":{"leave":{"\#(Self.id)":{"timeline":{"events":[\#(event)],"limited":false}}}}}"#
        open.scene.transport.answerOnce(.get, Self.syncPath, status: 200, body: leave)
        await open.scene.settle { !page.people.people.contains { $0.user == carol } }
        #expect(page.people.people.contains { $0.user == AppScene.alice })
        await open.close()
    }

    /// When a new room joins the open space, its people and its row appear together. Removing the child
    /// again also removes people who are only in that room, without navigating away or repeating the search.
    @Test func anOpenDirectoryFollowsChangesToSpaceChildren() async throws {
        let open = try await Self.launch(space: "Work", spaceChildren: [0], crowdedIn: [1], incremental: true)
        let carol = try UserId("@carol:fabric.test")
        open.session.chooseScope(.space(try RoomId("!space:fabric.test")))
        open.window.presentDirectory(tab: .rooms)
        let directory = try #require(open.window.directoryPage)
        await open.scene.settle { directory.rooms.rows.map(\.name) == ["Room 0"] && !directory.people.people.isEmpty }

        func change(_ index: Int, content: String) {
            let child = #"{"event_id":"$child-\#(index):fabric.test","type":"m.space.child","state_key":"!room1:fabric.test","sender":"@alice:fabric.test","origin_server_ts":170000050000\#(index),"content":\#(content)}"#
            let response = #"{"next_batch":"space-\#(index)","rooms":{"join":{"!space:fabric.test":{"timeline":{"limited":false,"events":[\#(child)]}}}}}"#
            open.scene.transport.answerOnce(.get, Self.syncPath, status: 200, body: response)
        }
        change(1, content: #"{"via":["fabric.test"]}"#)
        await open.scene.settle { directory.rooms.rows.count == 2 && directory.people.people.contains { $0.user == carol } }
        let added = directory.rooms.rows.map(\.name)
        change(2, content: "{}")
        await open.scene.settle { directory.rooms.rows.count == 1 && !directory.people.people.contains { $0.user == carol } }
        let remaining = directory.rooms.rows.map(\.name)
        let samePage = open.window.directoryPage === directory
        await open.close()

        #expect(Set(added) == ["Room 0", "Room 1"])
        #expect(remaining == ["Room 0"])
        #expect(samePage)
    }

    /// Rooms opened while the sidebar shows a space lists that space's rooms alone, as Slack's Browse keeps to its
    /// workspace: the space's joined room, not the account's other room nor the server's public room.
    @Test func roomsInASpaceKeepToTheSpace() async throws {
        let open = try await Self.launch(space: "Work", spaceChildren: [0])
        open.session.chooseScope(.space(try RoomId("!space:fabric.test")))
        let browse = try #require(open.window.createMenu().items.first { $0.action == FabricMenuAction.browsePublicRooms.selector })

        open.window.router.perform(.browsePublicRooms, sender: browse)
        let directory = try #require(open.window.directoryPage)
        directory.show(.rooms)
        await open.scene.settle { directory.model.state.rooms.count == 1 && directory.model.isSettled && directory.rooms.rows.count == 1 }
        let names = directory.rooms.rows.map(\.name)
        await open.close()

        #expect(names == ["Room 0"])
    }

    /// People lists everyone the account knows on Home and, once the sidebar shows a space, the space's members alone, as
    /// Slack's People keeps to its workspace: Carol, in a room outside the space, leaves the open page's list.
    @Test func peopleInASpaceKeepToItsMembers() async throws {
        let open = try await Self.launch(space: "Work", spaceChildren: [0], crowdedIn: [1])
        let carol = try UserId("@carol:fabric.test")
        let browse = try #require(open.window.createMenu().items.first { $0.action == FabricMenuAction.browsePublicRooms.selector })
        open.window.router.perform(.browsePublicRooms, sender: browse)
        let directory = try #require(open.window.directoryPage)
        directory.show(.people)
        await open.scene.settle { directory.people.people.contains { $0.user == carol } }
        let onHome = directory.people.people.map(\.user)

        open.session.chooseScope(.space(try RoomId("!space:fabric.test")))
        await open.scene.settle { !directory.people.people.isEmpty && !directory.people.people.contains { $0.user == carol } }
        let inSpace = directory.people.people.map(\.user)
        await open.close()

        #expect(onHome.contains(carol) && onHome.contains(AppScene.me))
        #expect(!inSpace.contains(carol) && inSpace.contains(AppScene.me), "\(inSpace)")
        #expect(Set(inSpace).isSubset(of: Set(onHome)))
    }

    /// Sends Escape through the shell’s ordinary event handler.
    private static func pressEscape(in window: NSWindow) {
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)
        if let event { window.sendEvent(event) }
    }

    /// An open account with two joined rooms, the space `space` of the rooms at `spaceChildren` when named, Carol in the
    /// rooms of `crowdedIn`, and one public result.
    private static func launch(
        rule: String = "public", readable: Bool = false, space: String? = nil, spaceChildren: [Int] = [], crowdedIn: Set<Int> = [],
        incremental: Bool = false, messages: Int = 0
    ) async throws -> OpenWindow {
        let open = try await OpenWindow.launch(rooms: 2, messages: messages, space: space, spaceChildren: spaceChildren, crowdedIn: crowdedIn) { scene, account in
            // An incremental sync keeps the other rooms and space edges the scene already joined.
            if incremental { try await scene.syncGlobalAccountData(type: "org.fabric.test.position", content: "{}", in: account.key) }
            try await scene.recordFacts(versions: ["v1.15"], of: account.key)
            scene.transport.answer(.get, "/_matrix/client/versions", status: 200, body: #"{"versions":["v1.15"]}"#)
        }
        await open.waitUntilOwned()
        await open.openRoom(open.rooms[0])
        let transport = open.scene.transport
        let summary = #"{"room_id":"!directory:fabric.test","name":"Directory Room","num_joined_members":3,"world_readable":\#(readable),"guest_can_join":false,"join_rule":"\#(rule)","room_version":"10"}"#
        transport.answer(.get, listingPath, status: 200, body: #"{"chunk":[\#(summary)]}"#)
        transport.answer(.get, summaryPath, status: 200, body: summary)
        transport.answer(.get, unstablePath, status: 200, body: summary)
        return open
    }

    /// Waits for the list model and row layout.
    private static func firstResult(in directory: DirectoriesPageController, open: OpenWindow) async throws -> NSTableRowView {
        await open.scene.settle { directory.model.state.rooms.count == 1 && directory.model.isSettled }
        open.window.window?.layoutIfNeeded()
        directory.view.updateConstraintsForSubtreeIfNeeded()
        directory.view.layoutSubtreeIfNeeded()
        // The user's joined rooms are listed first. Exercise the advertised server result.
        let index = try #require(directory.rooms.rows.firstIndex { $0.name == "Directory Room" })
        let row = directory.rooms.rowView(at: index)
        return try #require(row)
    }

    /// Waits for the room facts and the corresponding action.
    private static func waitForOffer(in preview: RoomPreviewPageController, open: OpenWindow) async {
        await open.scene.settle {
            open.window.window?.layoutIfNeeded()
            return !preview.actionButton.isHidden && preview.actionButton.title == FormsCopy.join
        }
    }
}
