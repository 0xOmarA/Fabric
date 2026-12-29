import AppKit
import CoreText
import FabricAPI
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRichText
import FabricRuntime
import FabricSearch
import FabricSync
import FabricTestScratchTesting
import FabricTestSearch
import FabricTestTime
import FabricTextLayout
import FabricUI
import Foundation
import Testing

/// The new results page in the production window (DESIGN.md 3.6.8.3 and 3.6.8.5; spec S14, S18): over the stand-in
/// source holding the same messages the window's store holds, a hit opens beside the results among its conversation's
/// own messages with its matched words marked; Return makes it the window's conversation; Back shows the page again at
/// the same place with the same choice; a filter chosen in the row is written into the toolbar's field.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SearchPageWindowTests {
    @Test func filesBrowseOnlyMatchingImagesAndReturnToTheLastPicture() async throws {
        let room = try RoomId("!room0:fabric.test")
        let names = ["print-one", "other", "print-two"]
        let extra = names.enumerated().map { index, name in
            MediaViewerWindowTests.media("$\(name):fabric.test", name: name, type: "m.image", at: Int64(index))
        }
        let open = try await OpenWindow.launch(rooms: 1, messages: 0, extra: extra)
        let window = try #require(open.window.window)
        try await open.showRoomWithRows(room)
        let hits = try names.reversed().map { name in
            SampleSearchMessage(
                event: try EventId("$\(name):fabric.test"), room: room, sender: AppScene.alice, sent: Date(timeIntervalSince1970: 1_700_000_100),
                text: name, files: [SearchAttachment(name: name + ".png", kind: .visual)])
        }
        let page = try await Self.usePage(in: open, corpus: Self.fixture(rooms: [room], messages: hits), query: "print") {
            $0.cards.count == 2
        }
        await open.scene.settled { page.model.choose(SearchResultKind.files) }
        await open.scene.settle { page.fileRows.count == 2 && page.model.items.count == 2 }
        window.makeFirstResponder(page.document)
        page.step(1)
        #expect(MediaViewer.showing(in: window) == nil)
        page.commitChosen()
        let viewer = try #require(MediaViewer.showing(in: window))
        #expect(viewer.sequence.items.map(\.id.rawValue) == ["$print-two:fabric.test", "$print-one:fabric.test"])
        viewer.perform(.next)
        viewer.close()
        #expect(page.fileRows.map { $0.row.isAccessibilitySelected() } == [false, true])
        #expect(window.firstResponder === page.document)
        await open.close()
    }

    @Test func profileFromPeopleReturnsToResultsWithoutRevealingThePreviousRoom() async throws {
        let open = try await OpenWindow.launch(rooms: 1, messages: 3, time: ManualTimeSource())
        let controller = open.window
        let window = try #require(controller.window)
        try await open.showRoomWithRows(open.rooms[0])
        let search = try #require(controller.search)
        let page = try await Self.usePage(in: open, corpus: Self.corpus(of: open.rooms, messages: 3), query: "message") {
            !$0.cards.isEmpty
        }
        await open.scene.settled { page.model.search("Alice", showing: .people) }
        await open.scene.settle { page.canEnterResults && page.cards.isEmpty }
        window.appearance = NSAppearance(named: .aqua)
        for width in [493, 790, 979, 1_040, 865, 1_210] {
            SearchWindowTests.resize(window, to: NSSize(width: width, height: 670))
            window.makeFirstResponder(page.document)
            if page.selectedPerson == nil { page.step(1) }
            #expect(page.selectedPerson == AppScene.alice)
            let result = try #require(page.document.subviews.compactMap { $0 as? SearchPanelRowView }.first)
            let frame = result.convert(result.bounds, to: nil)
            let point = CGPoint(x: frame.midX, y: frame.midY)
            let outside = CGPoint(x: frame.midX, y: frame.maxY + 8)
            let press = try #require(SearchResultsPointerWindowTests.mouse(.leftMouseDown, at: point, in: window))
            let drag = try #require(SearchResultsPointerWindowTests.mouse(.leftMouseDragged, at: outside, in: window))
            let release = try #require(SearchResultsPointerWindowTests.mouse(.leftMouseUp, at: point, in: window))
            result.mouseDown(with: press)
            result.mouseDragged(with: drag)
            result.mouseUp(with: release)
            #expect(controller.details.panel == nil)
            await open.scene.settled { page.commitChosen() }
            window.layoutIfNeeded()
            try Self.checkToolbar(in: window)
            #expect(controller.details.panel != nil && controller.split.isRightCardShown, "Opened at \(width)")
            #expect(search.presenter.item.isCollapsed == (width < 980), "Opened at \(width)")
            if search.presenter.item.isCollapsed { try Self.checkLeadingCorners(of: controller.shell.rightCard.card, in: window) }
            #expect(controller.split.conversationItem.isCollapsed)
            #expect(!controller.searchField.focused)
            if width == 1_040 {
                for size in [1_040, 920, 865, 493, 880, 979, 980, 1_050, 1_210, 1_440, 1_040] {
                    SearchWindowTests.resize(window, to: NSSize(width: size, height: 670))
                    await open.scene.settled {}
                    try Self.checkToolbar(in: window)
                    #expect(controller.details.panel != nil && controller.split.isRightCardShown, "Profile at \(size)")
                    #expect(search.presenter.item.isCollapsed == (size < 980), "Results at \(size)")
                    #expect(controller.split.conversationItem.isCollapsed, "Previous room at \(size)")
                    #expect(!controller.conversationCard.headerLent, "Hidden room header at \(size)")
                    let profile = controller.shell.rightCard.card
                    let result = search.presenter.host.card
                    let corners = profile.placement.radii
                    if search.presenter.item.isCollapsed {
                        #expect(corners.topLeading == corners.topTrailing && corners.topLeading > 0, "Exposed profile at \(size)")
                        #expect(corners.bottomLeading == corners.topLeading && corners.bottomLeading > 0)
                        try Self.checkLeadingCorners(of: profile, in: window)
                    } else {
                        let left = result.convert(result.bounds, to: nil)
                        let right = profile.convert(profile.bounds, to: nil)
                        #expect(abs(left.width - SearchWindowTests.expectedWidth(of: controller)) < 0.5, "Result width at \(size)")
                        #expect(abs(left.maxX - right.minX) < 0.5, "Gap between results and profile at \(size)")
                        #expect(abs(right.maxX + controller.split.trailingGutter - window.frame.width) < 0.5, "Profile edge at \(size)")
                        #expect(result.placement.radii.topTrailing == 0 && result.placement.radii.bottomTrailing == 0)
                        #expect(corners.topLeading == 0 && corners.bottomLeading == 0)
                        #expect(result.placement.radii.topLeading == corners.topTrailing && corners.topTrailing > 0)
                        #expect(result.placement.radii.bottomLeading == corners.bottomTrailing && corners.bottomTrailing > 0)
                    }
                }
            }
            let escape = try #require(WindowFocusOrderTests.escape(in: window))
            await open.scene.settled { window.sendEvent(escape) }
            window.layoutIfNeeded()
            #expect(search.isOpen && !search.presenter.item.isCollapsed)
            #expect(abs(search.presenter.host.card.frame.width + controller.split.trailingGutter - controller.split.splitView.bounds.width) < 0.5)
            #expect(controller.split.conversationItem.isCollapsed && !controller.split.isRightCardShown)
            #expect(window.firstResponder === page.document && page.selectedPerson == AppScene.alice)
        }
        await open.close()
    }

    /// Sample the composited window. At both ends of the rail, a pixel just
    /// inside the profile's frame must still show the field through the curve.
    private static func checkLeadingCorners(of profile: NSView, in window: NSWindow) throws {
        let frame = try #require((window as? ShellWindow)?.frameView)
        let rect = profile.convert(profile.bounds, to: frame)
        let strip = CGRect(x: rect.minX - 6, y: rect.minY, width: 24, height: rect.height)
        let image = try #require(frame.bitmapImageRepForCachingDisplay(in: strip))
        frame.cacheDisplay(in: strip, to: image)
        let scale = CGFloat(image.pixelsWide) / strip.width
        for y in [Int(scale), image.pixelsHigh - Int(scale) - 1] {
            func brightness(_ x: CGFloat) throws -> CGFloat {
                try #require(image.colorAt(x: Int(x * scale), y: y)?.usingColorSpace(.sRGB)).brightnessComponent
            }
            let field = try brightness(4)
            let corner = try brightness(7)
            let inside = try brightness(20)
            #expect(abs(corner - field) < abs(corner - inside), "Profile at \(window.frame.width) pt, pixel row \(y)")
        }
    }

    /// Sample the same clear strip of the window above and below the toolbar.
    /// A native background can wash out its white controls when the results disappear.
    private static func checkToolbar(in window: NSWindow) throws {
        let frame = try #require((window as? ShellWindow)?.frameView)
        let strip = CGRect(x: 4, y: frame.isFlipped ? 0 : frame.bounds.height - 72, width: 4, height: 72)
        let image = try #require(frame.bitmapImageRepForCachingDisplay(in: strip))
        frame.cacheDisplay(in: strip, to: image)
        let toolbar = try #require(image.colorAt(x: 2, y: image.pixelsHigh / 3)?.usingColorSpace(.sRGB))
        let rail = try #require(image.colorAt(x: 2, y: image.pixelsHigh * 4 / 5)?.usingColorSpace(.sRGB))
        #expect(abs(toolbar.brightnessComponent - rail.brightnessComponent) < 0.1)
    }

    /// Mistake: a hit opening somewhere else than its event (no neighbours around it), its words not marked, or Back
    /// building the page anew (scrolled to the top, the choice lost).
    @Test func aHitOpensAmongItsNeighboursAndBackReturnsToTheSamePlace() async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 40, state: Self.privateRooms, time: ManualTimeSource())
        let controller = open.window
        let window = try #require(controller.window)
        SearchWindowTests.resize(window, to: NSSize(width: 1440, height: 900))
        try await open.showRoomWithRows(open.rooms[0])
        let search = try #require(controller.search)
        let page = try await Self.usePage(in: open, query: "message")
        let target = try EventId("$m1-30:fabric.test")
        let neighbours = [try EventId("$m1-29:fabric.test"), try EventId("$m1-31:fabric.test")]

        await open.scene.settled { page.choose(target) }
        await open.scene.settle {
            open.session.shownRoom == open.rooms[1] && SearchNavigationTests.rowView(of: target, in: controller.timeline)?.textView.text != nil
        }
        let around = neighbours.map { neighbour in controller.timeline.displayed.contains { $0.id == .item(.event(neighbour)) } }
        let marked = SearchNavigationTests.rowView(of: target, in: controller.timeline)?.textView.matches
        page.scrollOffset = CGPoint(x: 0, y: 400)
        let place = page.scrollOffset
        await open.scene.settled { page.commitChosen() }
        let closedOnReturn = !search.isOpen
        let committed = SearchNavigationTests.rowView(of: target, in: controller.timeline)?.textView.matches
        await open.scene.settled { controller.perform(.back) }
        await open.scene.settle { search.isOpen }
        let back = (search.page === page, page.scrollOffset, page.chosen, window.firstResponder === page.document)
        await open.close()

        #expect(around == [true, true])
        #expect(marked == ["message"])
        #expect(committed == marked)
        #expect(place.y == 400)
        #expect(closedOnReturn)
        #expect(back.0)
        #expect(back.1 == place)
        #expect(back.2 == target)
        #expect(back.3)
    }

    /// Mistake: the row keeping a filter of its own that the field does not show (Q9, S14).
    @Test func aFilterChosenInTheRowIsWrittenIntoTheField() async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 40, state: Self.privateRooms, time: ManualTimeSource())
        let controller = open.window
        let page = try await Self.usePage(in: open, query: "message")

        await open.scene.settled { page.model.toggle(.inThread) }
        let field = controller.searchField.field.stringValue
        await open.close()

        #expect(field == "message is:thread")
    }

    /// C-197: More › Date › Custom Range… asks with the account's sheet in the window and the days chosen are written into
    /// the field. Mistake: the window's page offering no Custom Range… (the hook unset), the sheet asked elsewhere than
    /// through the account, or the days chosen not reaching the query.
    @Test func customRangeAsksTheWindowsSheetAndWritesTheDaysIntoTheField() async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 40, state: Self.privateRooms, time: ManualTimeSource())
        let controller = open.window
        let page = try await Self.usePage(in: open, query: "message")
        let calendar = page.model.calendar
        let first = try #require(calendar.date(byAdding: .day, value: -9, to: calendar.startOfDay(for: page.model.today())))
        let last = try #require(calendar.date(byAdding: .day, value: 3, to: first))
        open.scene.prompts.dateRange = .chosen(first...last)
        let custom = try #require(page.moreMenu().items.first { $0.title == "Date" }?.submenu?.items.last)

        await open.scene.settled { page.customRangeChosen(custom) }
        let field = controller.searchField.field.stringValue
        let starts = open.scene.prompts.dateRangeStarts
        await open.close()

        #expect(custom.title == "Range…")
        #expect(starts.count == 1)
        let before = try #require(calendar.date(byAdding: .day, value: -1, to: first))
        let after = try #require(calendar.date(byAdding: .day, value: 1, to: last))
        #expect(field == "message after:\(SearchPageModel.day(before, calendar: calendar)) before:\(SearchPageModel.day(after, calendar: calendar))")
    }

    /// Escape from each search responder closes the facet first and keeps the committed query as the newest recent when leaving results.
    @Test func escapeUnwindsTheFacetBeforeLeavingSearch() async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 40, state: Self.privateRooms, time: ManualTimeSource())
        let controller = open.window
        let window = try #require(controller.window)
        try await open.showRoomWithRows(open.rooms[0])
        let page = try await Self.usePage(in: open, query: "message from:\(AppScene.alice.rawValue)")
        let search = try #require(controller.search)
        let chip = try #require(page.chips.first { $0.role == .from })
        let field = controller.searchField
        let query = page.model.text.text
        let recents = try #require(field.driver.feeds.recents)
        let escape = #selector(NSResponder.cancelOperation(_:))
        let editor = NSTextView()

        page.openFacet(.people, under: chip)
        page.scrollOffset = CGPoint(x: 0, y: 120)
        let place = page.scrollOffset
        _ = field.control(field.field, textView: editor, doCommandBy: escape)
        let toolbarClosedOnlyTheFacet = search.isOpen && page.popover == nil && window.firstResponder === chip && page.scrollOffset == place
        page.openFacet(.people, under: chip)
        let picker = try #require(page.popover)
        _ = picker.control(picker.field, textView: editor, doCommandBy: escape)
        let pickerClosedOnlyTheFacet = search.isOpen && page.popover == nil && window.firstResponder === chip
        page.openFacet(.people, under: chip)
        page.document.cancelOperation(nil)
        let documentClosedOnlyTheFacet = search.isOpen && page.popover == nil && window.firstResponder === chip
        let retainedQuery = page.model.text.text
        await open.scene.settled { page.document.cancelOperation(nil) }
        await field.settled()
        let newest = await recents.recent().first
        let returned = !search.isOpen && open.session.shownRoom == open.rooms[0]
        await open.close()

        #expect(toolbarClosedOnlyTheFacet && pickerClosedOnlyTheFacet && documentClosedOnlyTheFacet)
        #expect(retainedQuery == query && newest == query)
        #expect(returned)
    }

    /// With focus in the composer, both Find shortcuts advance in list order and wrap. The chosen card scrolls into
    /// view, VoiceOver speaks it, and the preview sends no message, receipt, read marker or typing notice.
    @Test func commandGStepsTheResultsFromTheComposer() async throws {
        let time = ManualTimeSource()
        let open = try await OpenWindow.launch(rooms: 2, messages: 15, state: Self.privateRooms, time: time)
        let controller = open.window
        let window = try #require(controller.window)
        SearchWindowTests.resize(window, to: NSSize(width: 1440, height: 900))
        try await open.showRoomWithRows(open.rooms[0])
        let page = try await Self.pageWithThirtyHits(in: open)
        let composer = try #require(controller.pane.composer?.textView)
        window.makeFirstResponder(composer)
        let next = try #require(ConversationMenuTests.key("g", [.command], in: window))
        let previous = try #require(ConversationMenuTests.key("g", [.command, .shift], in: window))
        let expected = [page.cards[0], page.cards[1], page.cards[0], page.cards[29], page.cards[0]]
        await open.scene.settle {
            let items = page.model.items
            return expected.allSatisfy { items[$0.result.record.event] != nil }
        }
        page.refresh()
        let expectedSpeech = expected.map(\.spoken)
        let announcements = open.scene.announcements.spoken.count
        let writes = Self.visibleWrites(in: open)

        var chosen: [EventId?] = []
        var taken: [Bool] = []
        var inView: [Bool] = []
        for (event, card) in zip([next, next, previous, previous, next], expected) {
            var answered = false
            await open.scene.settled { answered = window.performKeyEquivalent(with: event) }
            taken.append(answered)
            chosen.append(page.chosen)
            inView.append(page.document.visibleRect.contains(card.frame))
        }
        await time.advance(by: .seconds(3))
        await open.scene.settled {}
        let shown = open.session.shownRoom
        let spoken = open.scene.announcements.spoken.dropFirst(announcements)
        let writesAfter = Self.visibleWrites(in: open)
        await open.close()

        #expect(taken == Array(repeating: true, count: expected.count))
        #expect(chosen == expected.map { Optional($0.result.record.event) })
        #expect(inView == taken)
        #expect(shown == page.cards.first?.result.record.room)
        #expect(Array(spoken) == expectedSpeech)
        #expect(writesAfter == writes)
    }

    /// Wrapping to the last card reveals it before speech. When a later layout grows a card above it, the selected
    /// card stays visible. Mistake: scrolling once to the old frame, then allowing the new layout to hide the choice.
    /// The stand-in text lets Show More control exactly when the earlier card changes height.
    @Test func findPreviousKeepsTheAnnouncedCardInViewWhenCardsGrow() async throws {
        let room = try RoomId("!room0:fabric.test")
        let long = try EventId("$long:fabric.test")
        let body = "message " + String(repeating: "The long message wraps across many lines. ", count: 24)
        let sent: Int64 = 1_700_000_099_000
        let open = try await OpenWindow.launch(
            rooms: 1, messages: 29, extra: [.text(long.rawValue, in: room, body: body, at: sent)], state: Self.privateRooms, time: ManualTimeSource())
        let window = try #require(open.window.window)
        SearchWindowTests.resize(window, to: NSSize(width: 1440, height: 900))
        let messages = try [(long, room, body)] + (0..<29).map { number in
            (try EventId("$m0-\(number):fabric.test"), room, "message \(number)")
        }
        let source = try Self.corpus(rooms: [room], messages: messages)
        await open.scene.settled {
            open.window.useSearchResultsPage(source: source, today: { Date(timeIntervalSince1970: 1_700_100_000) }, calendar: Self.utc)
        }
        let search = try #require(open.window.search)
        let page = search.page
        page.model.itemReader = nil
        await open.scene.settled { search.search(for: "message") }
        await open.scene.settle { page.cards.count == 30 }
        await open.scene.settled { page.model.choose(.oldest) }
        await open.scene.settle { page.cards.count == 30 && page.cards.first?.result.record.event == long }
        let first = try #require(page.cards.first)
        let last = try #require(page.cards.last)
        try #require(first !== last && first.result.record.event == long)
        await open.scene.settled { page.choose(long) }
        let previous = try #require(ConversationMenuTests.key("g", [.command, .shift], in: window))
        let poster = SearchStepAnnouncements(document: page.document)
        page.poster = poster
        let before = first.frame.height

        let result = await open.scene.settled {
            page.view.needsLayout = true
            let answered = window.performKeyEquivalent(with: previous)
            let offset = page.scrollOffset.y
            first.showWhole()
            window.layoutIfNeeded()
            return (answered, page.chosen, page.document.visibleRect.contains(last.frame), page.scrollOffset.y > offset)
        }
        let visibleWhenSpoken = poster.inView
        let grew = first.frame.height > before
        await open.close()

        #expect(result.0)
        #expect(result.1 == last.result.record.event)
        #expect(visibleWhenSpoken == [true])
        #expect(grew)
        #expect(result.2)
        #expect(result.3)
    }

    /// A stored result appears fully measured, with one spoken name, date and encryption state.
    /// Choosing a card shows its conversation beside the page, which then stands narrower than over the sidebar
    /// (C-388): each card keeps its place in the list and its height, its row already laid out at the first frame.
    @Test(arguments: [false, true])
    func theFirstVisibleResultAlreadyHasItsTranscriptLayout(late: Bool) async throws {
        let room = try RoomId("!room0:fabric.test")
        let open = try await OpenWindow.launch(rooms: 1, messages: 3, state: Self.privateRooms, time: ManualTimeSource()) { scene, account in
            if !late {
                try await scene.name(AppScene.alice, "Alice Liddell", in: room, of: account.key)
            }
        }
        await open.waitUntilOwned()
        let controller = open.window
        let window = try #require(controller.window)
        SearchWindowTests.resize(window, to: NSSize(width: 1440, height: 900))
        let calendar = try #require(Self.searchCalendar())
        let now = Date(timeIntervalSince1970: 1_700_100_000)
        let gate = ClockFreeLatch()
        defer { gate.open() }
        await open.scene.settled {
            controller.useSearchResultsPage(source: controller.seamResultsSource(of: open.session), today: { now }, calendar: calendar)
        }
        let search = try #require(controller.search)
        let page = search.page
        let reader = try #require(page.model.itemReader)
        page.model.itemReader = HeldSearchItems(reader: reader, gate: gate)

        search.search(for: "message")
        await open.scene.settle { gate.heldCount == 1 }
        let waiting = page.cards.isEmpty
        if late {
            let answer = try await page.model.source.page(SearchPageRequest(text: "message", kind: .messages, sort: .relevance))
            let first = try #require(answer.items.first)
            guard case .message(let hit) = first else {
                gate.open()
                await open.close()
                Issue.record("Expected a message result")
                return
            }
            Self.deliverName(in: room, to: open.scene)
            await open.scene.settle(untilAsync: {
                let item = await reader.items(of: [hit.record])[hit.record.event]
                return item.flatMap { TimelineRowHeader.header(of: $0.row.content) }?.senderLabel == .named(UserText("Alice Liddell"))
            })
        }
        gate.open()
        await open.scene.settle { page.cards.count == 3 }
        window.layoutIfNeeded()
        let first = try #require(page.cards.first)
        let firstFrames = page.cards.map(\.frame)
        let prepared = page.cards.allSatisfy { $0.drawsRow && $0.row.textView.text != nil }
        let date = first.fullDate
        let announceFrom = open.scene.announcements.spoken.count
        page.step(1, wrapping: true)
        let spoken = Array(open.scene.announcements.spoken.dropFirst(announceFrom))
        await page.settled()
        window.layoutIfNeeded()
        let lastFrames = page.cards.map(\.frame)
        let label = first.accessibilityLabel()
        await open.close()

        #expect(waiting)
        #expect(prepared && firstFrames.allSatisfy { !$0.isEmpty })
        #expect(firstFrames.map { [$0.minY, $0.height] } == lastFrames.map { [$0.minY, $0.height] }, "\(firstFrames) \(lastFrames)")
        #expect(label == "Room 0, Alice Liddell, \(date), \(first.result.record.text), not encrypted")
        #expect(spoken == [label].compactMap { $0 })
    }

    /// Alice's member event as an incremental sync, after the app has taken ownership of the store.
    private static func deliverName(in room: RoomId, to scene: AppScene) {
        let member =
            #"{"type":"m.room.member","state_key":"@alice:fabric.test","sender":"@alice:fabric.test","event_id":"$alice-named:fabric.test","origin_server_ts":1700000400000,"content":{"membership":"join","displayname":"Alice Liddell"}}"#
        scene.transport.answerOnce(
            .get, RoomLinksCompositionTests.syncPath, status: 200,
            body: #"{"next_batch":"s-alice-named","rooms":{"join":{"\#(room.rawValue)":{"state":{"events":[\#(member)]},"timeline":{"events":[],"limited":false}}}}}"#)
    }

    /// A zone deliberately different from both UTC and the zone in which most developer runs take place.
    private static func searchCalendar() -> Calendar? {
        guard let zone = TimeZone(secondsFromGMT: 7 * 3_600) else {
            return nil
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }

    /// S20, O11, with the mouse. Mistake: Edit › Find › Find Next and Find Previous chosen from the menu go to the focused
    /// composer while the results page is open (only ⌘G stepped the results), or they take the menu from the focused text
    /// while the page is closed, or Use Selection for Find is taken too.
    @Test func findNextAndPreviousFromTheMenuStepTheResults() async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 15, state: Self.privateRooms, time: ManualTimeSource())
        let controller = open.window
        let window = try #require(controller.window)
        SearchWindowTests.resize(window, to: NSSize(width: 1440, height: 900))
        try await open.showRoomWithRows(open.rooms[0])
        let action = #selector(NSResponder.performTextFinderAction(_:))
        let next = Self.finderItem(.nextMatch)
        let previous = Self.finderItem(.previousMatch)
        let selection = Self.finderItem(.setSearchString)
        let closed = FindStepTarget.target(for: action, from: next, in: window)
        let closedWindow = FindStepTarget.steppingWindow(among: [window], from: next)
        let page = try await Self.pageWithThirtyHits(in: open)
        let composer = try #require(controller.pane.composer?.textView)
        window.makeFirstResponder(composer)
        let events = page.cards.map(\.result.record.event)

        var chosen: [EventId?] = []
        var enabled: [Bool] = []
        for item in [next, next, previous, previous, next] {
            let target = FindStepTarget.target(for: action, from: item, in: window)
            enabled.append(target?.validateMenuItem(item) == true)
            await open.scene.settled { _ = NSApplication.shared.sendAction(action, to: target, from: item) }
            chosen.append(page.chosen)
        }
        let openWindow = FindStepTarget.steppingWindow(among: [window], from: next)
        let selectionTaken = FindStepTarget.target(for: action, from: selection, in: window) != nil
        let other = FindStepTarget.target(for: #selector(NSText.selectAll(_:)), from: next, in: window)
        await open.close()

        #expect(closed == nil)
        #expect(closedWindow == nil)
        #expect(openWindow === window, "with no key or main window, the window with the page open steps")
        #expect(enabled == [true, true, true, true, true])
        #expect(chosen == [events[0], events[1], events[0], events[29], events[0]])
        #expect(!selectionTaken)
        #expect(other == nil)
    }

    /// Thirty hits with no next page, so stepping from the last card reaches the first.
    private static func pageWithThirtyHits(in open: OpenWindow) async throws -> SearchResultsPageController {
        let page = try await usePage(in: open, corpus: corpus(of: open.rooms, messages: 15), query: "message") { $0.cards.count == 30 }
        try #require(page.cards.count == 30)
        return page
    }

    /// Outbound activity stepping must never produce.
    private static func visibleWrites(in open: OpenWindow) -> [String] {
        open.scene.transport.paths.filter {
            $0.contains("/send/") || $0.contains("/receipt/") || $0.contains("/read_markers") || $0.contains("/typing/")
                || $0.hasSuffix("/m.marked_unread") || $0.hasSuffix("/m.fully_read")
        }
    }

    /// An Edit › Find item sending `action`, as the menu bar's.
    static func finderItem(_ action: NSTextFinder.Action) -> NSMenuItem {
        let item = NSMenuItem(title: "", action: #selector(NSResponder.performTextFinderAction(_:)), keyEquivalent: "")
        item.tag = action.rawValue
        return item
    }

    /// The content of a PDF file message whose body is only its file name, which counts as no caption.
    static let captionlessFileContent =
        #"{"msgtype":"m.file","body":"spacing-notes.pdf","url":"mxc://fabric.test/notes","info":{"mimetype":"application/pdf","size":120}}"#

    /// A file without a caption is drawn by the conversation's row, its file tile, like every other stored result.
    /// Mistake: the card's own drawing of the file's name (another card layout in the same list), because the row had
    /// no text to measure.
    @Test func aCaptionlessFileResultDrawsItsMessageAsTheConversationDoes() async throws {
        let room = try RoomId("!room1:fabric.test")
        let event = try EventId("$notes:fabric.test")
        let body = "spacing-notes.pdf"
        let content = Self.captionlessFileContent
        let message = SceneMessage(room: room, id: event.rawValue, type: "m.room.message", content: content, timestamp: 1_700_000_200_000)
        let open = try await OpenWindow.launch(rooms: 2, messages: 0, extra: [message], state: Self.privateRooms, time: ManualTimeSource())
        let window = try #require(open.window.window)
        SearchWindowTests.resize(window, to: NSSize(width: 1440, height: 900))
        let corpus = try Self.corpus(rooms: [room], messages: [(event, room, body)])

        let page = try await Self.usePage(in: open, corpus: corpus, query: "spacing") { page in
            guard let card = page.cards.first, page.model.items[event] != nil else { return false }
            card.layoutSubtreeIfNeeded()
            return card.drawsRow
        }
        let card = page.cards.first
        let drawsRow = card?.drawsRow
        let rowHeight = card?.row.frame.height ?? 0
        let read = page.model.items[event] != nil
        await open.close()

        #expect(read)
        #expect(drawsRow == true)
        #expect(rowHeight > 0)
    }

    /// OWNER 2026-11-18, item 1. Mistake: a result's text drawn on its own (a mention as the person's name and address
    /// in plain text, a web address that is not a link, a click on it going to the message). The result is drawn by the
    /// timeline's row: the mention is one pill naming the person, never the words its sender wrapped the link in; the
    /// address is a link; the matched word is marked; a click on the link reaches the text and opens the link, a click
    /// anywhere else chooses the result. The result is in a conversation the window does not show, whose member Alice is
    /// named there: only the page can teach its pill her name. Wait for the card's own layout, since prepared text
    /// arrives before AppKit places the row and its text view.
    /// The window shows no conversation.
    @Test func aResultDrawsItsMessageAsTheConversationDoes() async throws {
        let room = try RoomId("!room1:fabric.test")
        let event = try EventId("$pill:fabric.test")
        let body = "wrapped words: see https://example.com/plan"
        let formatted = #"<a href=\"https://matrix.to/#/@alice:fabric.test\">wrapped words</a>: see https://example.com/plan"#
        let content = #"{"msgtype":"m.text","body":"\#(body)","format":"org.matrix.custom.html","formatted_body":"\#(formatted)"}"#
        let message = SceneMessage(room: room, id: event.rawValue, type: "m.room.message", content: content, timestamp: 1_700_000_200_000)
        let open = try await OpenWindow.launch(rooms: 2, messages: 0, extra: [message], state: Self.privateRooms, time: ManualTimeSource()) { scene, account in
            try await scene.name(AppScene.alice, "Alice Liddell", in: room, of: account.key)
        }
        await open.commandsSettled()
        open.session.showNoRoom()
        let window = try #require(open.window.window)
        SearchWindowTests.resize(window, to: NSSize(width: 1440, height: 900))
        let corpus = try Self.corpus(rooms: [room], messages: [(event, room, body)])
        let page = try await Self.usePage(in: open, corpus: corpus, query: "plan") { page in
            guard let card = page.cards.first, card.isDescendant(of: page.document), card.drawsRow, card.row.textView.text != nil else {
                return false
            }
            card.layoutSubtreeIfNeeded()
            return !card.row.frame.isEmpty && !card.row.textView.frame.isEmpty
        }
        let card = try #require(page.cards.first)
        let text = card.row.textView
        var opened: [RegionTarget] = []
        page.opensRegion = { target, _ in opened.append(target) }

        let regions = text.regionFrames
        let pill = regions.first { if case .mention(.user(AppScene.alice), _) = $0.target { true } else { false } }
        let link = regions.first { if case .link(let target) = $0.target { "\(target.url)".contains("example.com/plan") } else { false } }
        let drawn = text.text?.attributedString.string ?? ""
        let linkRect = link?.rects.first
        let onLink = linkRect.map { text.convert(CGPoint(x: $0.midX, y: $0.midY), to: page.document) }
        let offLink = linkRect.map { text.convert(CGPoint(x: $0.maxX + 8, y: $0.midY), to: page.document) }
        let hitsLink = onLink.map { card.hitTest($0) === text }
        let hitsCardBesideLink = offLink.map { card.hitTest($0) === card }
        let hitsCardBeforeRowLayout = Self.pressInPaddingBeforeRowLayout(card, in: page.document)
        if let link {
            text.activate(link.target)
        }
        let shownRoom = open.session.shownRoom
        await open.close()

        #expect(pill != nil, "the mention is a pill: \(regions.map(\.target))")
        #expect(!drawn.contains("wrapped words"), "a pill never shows the words its sender wrapped the link in: \(drawn)")
        #expect(shownRoom != room, "the result's conversation is not the one shown")
        #expect(drawn.contains("@Alice Liddell"), "the pill names the person by their member name: \(drawn)")
        #expect(!drawn.contains("@alice:fabric.test"))
        #expect(link != nil, "the address is a link: \(regions.map(\.target))")
        #expect(text.matches == ["plan"])
        #expect(hitsLink == true)
        #expect(hitsCardBesideLink == true)
        #expect(hitsCardBeforeRowLayout, "the prepared mention cannot take a press in the card's top padding")
        #expect(opened.count == 1)
        #expect(opened.first == link?.target)
    }

    /// Recreates the first pass: the rich row has prepared regions, and AppKit has yet to give its views frames.
    private static func pressInPaddingBeforeRowLayout(_ card: SearchPageCardView, in document: SearchPageDocumentView) -> Bool {
        let row = card.row
        let text = row.textView
        let rowFrame = row.frame
        let textFrame = text.frame
        let textBounds = text.bounds
        defer {
            row.frame = rowFrame
            text.frame = textFrame
            text.bounds = textBounds
        }
        row.frame = .zero
        text.frame = .zero
        text.bounds = .zero
        let padding = CGPoint(x: 6, y: 6)
        #expect(text.activatesRegion(at: text.convert(padding, from: card)), "the unplaced mention overlaps this point")
        return card.hitTest(card.convert(padding, to: document)) === card
    }

    /// The picture the results page gives `event`'s sender, by the timeline's rule (`TimelineRowHeader.senderAvatar` of
    /// the message as its conversation shows it): the window-wide picture inventory reads it beside the sidebar, the
    /// header, the intro and the message (OWNER 2026-11-18, item 2).
    static func pagePicture(of event: EventId, saying text: String, in room: RoomId, open: OpenWindow) async throws -> MxcUri? {
        let corpus = try corpus(rooms: [room], messages: [(event, room, text)])
        let word = String(text.split(separator: " ").first ?? "")
        let page = try await usePage(in: open, corpus: corpus, query: word) { page in page.model.items[event] != nil }
        guard let item = page.model.items[event] else {
            return nil
        }
        return TimelineRowHeader.header(of: item.content)?.senderAvatar
    }

    /// Counts stay local. Opening People adds server-only users after local matches, without duplicates.
    @Test func thePeopleKindFindsSomeoneOnTheServerNeverWrittenTo() async throws {
        let room = try RoomId("!room0:fabric.test")
        let stranger = try UserId("@nadia:fabric.test")
        let open = try await OpenWindow.launch(rooms: 1, messages: 3, state: Self.privateRooms) { scene, account in
            try await scene.name(AppScene.alice, "Alice Shah", in: room, of: account.key)
        }
        await open.waitUntilOwned()
        let search = try #require(open.window.search)
        let page = search.page
        let source = page.model.source
        let route = "/_matrix/client/v3/user_directory/search"
        open.scene.transport.answer(
            .post, route, status: 200,
            body: #"""
            {"limited":false,"results":[
                {"user_id":"@nadia:fabric.test","display_name":"Nadia Shah"},
                {"user_id":"@alice:fabric.test","display_name":"Alice Shah"},
                {"user_id":"@nadia:fabric.test","display_name":"Nadia Shah"}]}
            """#)
        await open.scene.settle(untilAsync: {
            let local = try? await open.session.surface.searches.directory.people(matching: UserText("shah"), limit: 1)
            return local?.first?.user == AppScene.alice
        })
        let counts = try await source.counts(SearchPageRequest(text: "shah", kind: .messages, sort: .relevance))
        let filtered = try await source.page(SearchPageRequest(text: "shah from:me", kind: .people, sort: .relevance))
        #expect(counts[.people] == .exact(1))
        #expect(filtered.items.isEmpty)
        #expect(open.scene.transport.count(.post, route) == 0)

        await open.scene.settled { search.search(for: "shah") }
        await open.scene.settle { if case .shown = page.model.state { true } else { false } }
        if page.model.kind != .people {
            await open.scene.settled { page.model.choose(SearchResultKind.people) }
        }
        await open.scene.settle { if case .shown(let shown) = page.model.state { shown.request.kind == .people } else { false } }
        let listed: [SearchPersonHit] =
            if case .shown(let shown) = page.model.state {
                shown.items.compactMap { item in if case .person(let hit) = item { hit } else { nil } }
            } else {
                []
            }
        if case .shown(let shown) = page.model.state {
            #expect(shown.resultCount == .exact(2))
        }
        let asked = open.scene.transport.count(.post, route)
        await open.close()

        #expect(listed.map(\.user) == [AppScene.alice, stranger])
        #expect(listed.last?.matches == [SearchMatchSpan(6..<10, grade: .beginning)])
        #expect(asked == 1)
    }

    /// Starting a toolbar edit or submitting a replacement query dismisses the previous results picker.
    @Test func toolbarSearchDismissesThePreviousQuerysFacet() async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 40, state: Self.privateRooms, time: ManualTimeSource())
        let controller = open.window
        let window = try #require(controller.window)
        let page = try await Self.usePage(in: open, query: "message from:\(AppScene.alice.rawValue)")
        let search = try #require(controller.search)
        let chip = try #require(page.chips.first { $0.role == .in })
        let original = page.model.text.text
        window.makeFirstResponder(page.document)

        page.openFacet(.conversations, under: chip)
        window.makeFirstResponder(controller.searchField.field)
        let focused = (closed: page.popover == nil, query: page.model.text.text)
        page.openFacet(.conversations, under: chip)
        controller.searchField.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        let edited = page.popover == nil
        window.makeFirstResponder(page.document)
        page.openFacet(.conversations, under: chip)
        await open.scene.settled { search.search(for: "another query") }
        let submitted = (closed: page.popover == nil, query: page.model.text.text)
        await open.close()

        #expect(focused.closed && focused.query == original && edited)
        #expect(submitted.closed && submitted.query == "another query")
    }

    /// The active picker takes Tab first and keeps the same choice focused across repeated answers.
    @Test func aFacetKeepsItsKeyboardFocusThroughRefreshAndDismissal() async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 40, state: Self.privateRooms, time: ManualTimeSource())
        let window = try #require(open.window.window as? ShellWindow)
        window.keyboardNavigation = { true }
        let page = try await Self.usePage(in: open, query: "message")
        let chip = try #require(page.chips.first { $0.role == .from })
        page.openFacet(.people, under: chip)
        let picker = try #require(page.popover)
        await page.model.settled()
        let enteredEditor = window.firstResponder === picker.field.currentEditor()
        let value = SearchFacetValue(value: AppScene.alice.rawValue, name: "Alice", mark: .person(AppScene.alice), recent: true)
        picker.show([value], chosen: [])
        window.layoutIfNeeded()
        let row = try #require(picker.rows.first)

        window.selectKeyView(following: picker.field)
        let tabReachedChoice = window.firstResponder === row.checkbox
        picker.show([value], chosen: [value.value])
        let choiceKeptFocus = picker.rows.first === row && window.firstResponder === row.checkbox && row.checkbox.state == .on
        picker.show([], chosen: [])
        let removedChoiceReturnedToEditor = window.firstResponder === picker.field.currentEditor()
        let dismissed = page.dismissFacetByEscape()
        let openerRegainedFocus = window.firstResponder === chip
        await open.close()

        #expect(enteredEditor && tabReachedChoice && choiceKeptFocus)
        #expect(removedChoiceReturnedToEditor && dismissed && openerRegainedFocus)
    }

    /// A pending older edit may neither leave its actions enabled nor replace the already displayed newer answer.
    /// The account directory returns no people when the initial query has no messages.
    @Test(arguments: [SearchFilterFacet.people, .conversations])
    func aLateFacetReplyCannotReplaceChoicesForTheCurrentEdit(facet: SearchFilterFacet) async throws {
        let open = try await OpenWindow.launch(rooms: 1, time: ManualTimeSource())
        open.scene.transport.answer(.post, "/_matrix/client/v3/user_directory/search", status: 200, body: #"{"limited":false,"results":[]}"#)
        let delay = ClockFreeLatch()
        defer { delay.open() }
        let source = HeldFacetSearch(first: delay, person: AppScene.alice)
        await open.scene.settled {
            open.window.useSearchResultsPage(source: source, today: { Date(timeIntervalSince1970: 1_700_100_000) }, calendar: Self.utc)
        }
        let search = try #require(open.window.search)
        let page = search.page
        await open.scene.settled { search.search(for: "message") }
        let role: SearchChipRole = facet == .people ? .from : .in
        let chip = try #require(page.chips.first { $0.role == role })
        page.openFacet(facet, under: chip)
        let picker = try #require(page.popover)
        await open.scene.settle { picker.rows.map(\.value.name) == ["Initial choice"] }

        picker.field.stringValue = "r"
        picker.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        let cleared = picker.rows.isEmpty
        await open.scene.settle { delay.heldCount == 1 }
        picker.field.stringValue = "river"
        picker.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        await open.scene.settle { picker.rows.map(\.value.name) == ["River plans"] }
        delay.open()
        await page.model.settled()
        let displayed = picker.rows.map(\.value.name)
        let unchangedQuery = page.model.text.text
        await open.close()

        #expect(cleared)
        #expect(displayed == ["River plans"])
        #expect(unchangedQuery == "message")
    }

    /// Stored results measure their matched words in the special ink and face without restyling the conversation's cache.
    @Test func aStoredSearchHitShapesItsHighlightSeparatelyFromTheTranscript() async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 40, state: Self.privateRooms, time: ManualTimeSource())
        let page = try await Self.usePage(in: open, query: "message")
        let card = try #require(page.cards.first)
        let rows = try #require(page.messageRows)
        let key = rows.timeline(of: card.result.record.room)
        let item = try #require(page.model.items[card.result.record.event])
        let width = try LayoutWidth(points: Double(SearchPageCardView.rowTextWidth(card.frame.width)))

        await open.scene.settle { card.row.textView.text != nil }
        let marked = try #require(card.row.textView.text)
        let normalRow = try #require(rows.textLayout.textRow(for: item, width: width))
        _ = rows.textLayout.prepareNow(normalRow, in: key)
        let normal = try #require(rows.textLayout.preparedText(of: item, in: key, width: width))
        let match = (marked.attributedString.string as NSString).range(of: "message")
        try #require(match.location != NSNotFound && match.location < normal.attributedString.length)
        let fontKey = NSAttributedString.Key(kCTFontAttributeName as String)
        let firstMatched = NSRange(location: match.location, length: 1)
        let markedFont = marked.attributedString.fontAttributes(in: firstMatched)[fontKey] as? NSFont
        let plainFont = normal.attributedString.fontAttributes(in: firstMatched)[fontKey] as? NSFont
        let semibold = markedFont.map { Typeface.font(weight: .semibold, slant: .upright, size: $0.pointSize) }
        await open.close()

        #expect(marked.lines.flatMap(\.inkSegments).contains { $0.role?.rawValue == "searchMatch" })
        #expect(normal.lines.flatMap(\.inkSegments).allSatisfy { $0.role?.rawValue != "searchMatch" })
        #expect(markedFont?.pointSize == plainFont?.pointSize)
        #expect(markedFont?.fontName == semibold.map { CTFontCopyPostScriptName($0) as String })
        #expect(markedFont?.fontName != plainFont?.fontName)
    }

    /// Puts the new page in `open`'s window over the messages its store holds and searches `query` from the field.
    static func usePage(in open: OpenWindow, query: String) async throws -> SearchResultsPageController {
        try await usePage(in: open, corpus: try corpus(of: open.rooms, messages: 40), query: query) { $0.cards.count == 30 }
    }

    /// Puts the new page in `open`'s window over `corpus` and searches `query` from the field, until `ready` holds.
    static func usePage(
        in open: OpenWindow, corpus: SearchPageFixture, query: String, until ready: @escaping @MainActor (SearchResultsPageController) -> Bool
    ) async throws -> SearchResultsPageController {
        let controller = open.window
        await open.scene.settled {
            controller.useSearchResultsPage(source: corpus, today: { Date(timeIntervalSince1970: 1_700_100_000) }, calendar: utc)
        }
        let search = try #require(controller.search)
        await open.scene.settled { search.search(for: query) }
        let page = search.page
        await open.scene.settle { ready(page) }
        return page
    }

    /// `messages` from Alice in `rooms`, as the stand-in's corpus.
    static func corpus(rooms: [RoomId], messages: [(EventId, RoomId, String)]) throws -> SearchPageFixture {
        let texts = messages.enumerated().map { index, message in
            SampleSearchMessage(
                event: message.0, room: message.1, sender: AppScene.alice, sent: Date(timeIntervalSince1970: 1_700_000_100 + Double(index)), text: message.2)
        }
        return fixture(rooms: rooms, messages: texts)
    }

    /// The messages `OpenWindow.launch(rooms:messages:)` seeds, as the stand-in's corpus: "message N" from Alice in each
    /// room, a second apart.
    static func corpus(of rooms: [RoomId], messages: Int) throws -> SearchPageFixture {
        let texts = try rooms.enumerated().flatMap { index, room in
            try (0..<messages).map { number in
                SampleSearchMessage(
                    event: try EventId("$m\(index)-\(number):fabric.test"), room: room, sender: AppScene.alice,
                    sent: Date(timeIntervalSince1970: Double(1_700_000_100_000 + Int64(number) * 1_000) / 1_000), text: "message \(number)")
            }
        }
        return fixture(rooms: rooms, messages: texts)
    }

    private static func fixture(rooms: [RoomId], messages: [SampleSearchMessage]) -> SearchPageFixture {
        let people = [SampleSearchPerson(user: AppScene.alice, name: "Alice"), SampleSearchPerson(user: AppScene.me, name: "Me")]
        let places = rooms.enumerated().map { index, room in
            SampleSearchRoom(room: room, name: "Room \(index)", alias: "", face: .room, anyoneMayJoin: false, members: 2, encrypted: true)
        }
        return SearchPageFixture(people: people, rooms: places, messages: messages)
    }

    /// The normal search fixture: named invite-only encrypted rooms without a canonical alias.
    static var privateRooms: [Int: [SceneState]] {
        let state = [
            SceneState(type: "m.room.encryption", content: #"{"algorithm":"m.megolm.v1.aes-sha2"}"#),
            SceneState(type: "m.room.join_rules", content: #"{"join_rule":"invite"}"#),
        ]
        return [0: state, 1: state]
    }

    /// UTC.
    static var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }
}

/// The short facet edit answers only after the more precise answer has reached the picker.
private struct HeldFacetSearch: SearchResultsSource {
    /// Holds the older facet lookup.
    let first: ClockFreeLatch
    /// The stand-in sender used by the people picker.
    let person: UserId

    /// The results are deliberately empty, since this exercises only the facet lookup.
    func page(_ request: SearchPageRequest) async throws(SearchPageFailure) -> SearchResultsPage {
        SearchResultsPage(items: [])
    }

    /// This filter test has no hits to count.
    func counts(_ request: SearchPageRequest) async throws(SearchPageFailure) -> [SearchResultKind: SearchCount] { [:] }

    /// The source offers no spelling substitutions.
    func corrections(of term: String) async -> [String] { [] }

    /// Allows the broader response to land after the narrower one.
    func values(of facet: SearchFilterFacet, typed: String, for request: SearchPageRequest) async throws(SearchPageFailure) -> [SearchFacetValue] {
        let name: String
        switch typed {
        case "r":
            guard await first.pass() == .opened else { return [] }
            name = "Earlier choice"
        case "river": name = "River plans"
        case "missing":
            _ = await first.pass()
            return []
        case "offline": throw .unavailable
        default: name = "Initial choice"
        }
        let mark: SearchFacetMark = facet == .people ? .person(person) : .room(.publicRoom)
        return [SearchFacetValue(value: name, name: name, mark: mark, recent: false)]
    }
}

/// Lets a window test choose when the transcript's event and member name arrive.
private struct HeldSearchItems: SearchMessageItemReading {
    /// The window's real store reader.
    let reader: any SearchMessageItemReading
    /// The test opens this when it wants the stored message to become available.
    let gate: ClockFreeLatch

    /// Reads after the test allows the read.
    func items(of records: [SearchPageRecord]) async -> [EventId: SearchMessageItem] {
        guard await gate.pass() == .opened else {
            return [:]
        }
        return await reader.items(of: records)
    }
}

/// Records the result's viewport at the instant the page asks VoiceOver to speak it.
private final class SearchStepAnnouncements: AccessibilityPosting {
    /// The document that contains the result cards.
    private weak var document: SearchPageDocumentView?
    /// Whether each announced card was already fully in view.
    private(set) var inView: [Bool] = []

    /// Records announcements for cards in `document`.
    init(document: SearchPageDocumentView) {
        self.document = document
    }

    /// The test only measures announcements.
    func post(_ notification: NSAccessibility.Notification, for element: any NSAccessibilityElementProtocol) {}

    /// Captures the chosen card's visibility while its announcement is posted.
    func announce(_ text: String, priority: VoiceOverPriority, from element: any NSAccessibilityElementProtocol) {
        if let card = element as? SearchPageCardView, let document {
            inView.append(document.visibleRect.contains(card.frame))
        }
    }
}
