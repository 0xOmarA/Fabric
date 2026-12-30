import AppKit
import FabricAPI
import FabricAppRole
import FabricComponents
import FabricCore
import FabricPresentation
import FabricStore
import FabricStrings
import FabricSync
import FabricTextLayout
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// The conversation header's Pins tab in the production window (DESIGN.md 3.13.7, 3.7.3): pressed through Accessibility
/// as VoiceOver and the acceptance driver press it, it replaces the message list with the room's pinned messages in the
/// order of `m.room.pinned_events`, each a card holding the transcript's own row view, laid out top to bottom in the
/// tab's flipped coordinates; the list and the header's count follow the room's pinned list as `/sync` changes it; Unpin
/// is offered only where the room's power levels let the account change the list; a pin the store lacks is fetched by
/// ID through the account's event loader; a card goes to its message. Weaker oracle: the homeserver's answers are
/// scripted as a spec-following server sends them; the server suites check the same against tuwunel and Synapse.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct PinsTabCompositionTests {
    static let room = try! RoomId("!room0:fabric.test")

    /// Where the account's power reaches the pinned list's level, a card's menu is the message menu's Copy link and Copy
    /// message, then Unpin, then a moderator's Delete message, in Slack's Pins card's groups (C-403: one menu for the same
    /// message in every tab), its VoiceOver actions Copy text, Copy link, Unpin and Delete message, and Unpin sends one `PUT` of the list without the message; where it does
    /// not, they are Copy link and Copy text alone, the empty-list wording says pinned messages appear here, and the message menu offers no Pin either.
    @Test func unpinInThePinnedListNeedsThePowerToPin() async throws {
        let mighty = try await Self.launch(state: [Self.moderator, Self.pins(#"["$a:fabric.test"]"#)]) { scene, _ in
            Self.scriptWrites(scene.transport, before: #"["$a:fabric.test"]"#, after: "[]")
        }
        try Self.press(L10n.headerTabPins(), in: mighty.window)
        await mighty.scene.settle { mighty.window.pinsTab?.shownCards.count == 1 }
        let mightyTab = try #require(mighty.window.pinsTab)
        let a = try EventId("$a:fabric.test")
        let mightyMenu = mightyTab.menu(of: a).items.map(\.title)
        let mightyActions = mightyTab.card(of: a)?.target.accessibilityCustomActions()?.map(\.name)

        await mighty.waitUntilOwned()
        let unpin = try #require(mightyTab.card(of: a)?.target.accessibilityCustomActions()?.first { $0.name == L10n.messageMenuUnpin() })
        _ = unpin.handler?()
        let write = await mighty.scene.transport.firstWrite(under: PinsCompositionTests.pinsPath)
        await mighty.close()
        let weak = try await Self.launch(state: [Self.member, Self.pins(#"["$a:fabric.test"]"#)])
        try Self.press(L10n.headerTabPins(), in: weak.window)
        await weak.scene.settle { weak.window.pinsTab?.shownCards.count == 1 }
        let weakTab = try #require(weak.window.pinsTab)
        let weakMenu = weakTab.menu(of: a).items.map(\.title)
        let weakActions = weakTab.card(of: a)?.target.accessibilityCustomActions()?.map(\.name)
        try Self.press(L10n.headerTabMessages(), in: weak.window)
        let messageMenu = try Self.messageMenu(of: a, in: weak.window)
        await weak.close()

        #expect(mightyMenu == [L10n.messageMenuCopyLink(), L10n.messageMenuCopy(), "", L10n.messageMenuUnpin(), "", L10n.messageMenuDelete()])
        #expect(mightyActions == [L10n.messageMenuCopy(), L10n.messageMenuCopyLink(), L10n.messageMenuUnpin(), L10n.messageMenuDelete()])
        #expect(write?.path == PinsCompositionTests.pinsPath)
        #expect(try PinsCompositionTests.pinned(in: write) == [])
        #expect(weakMenu == [L10n.messageMenuCopyLink(), L10n.messageMenuCopy()])
        #expect(weakActions == [L10n.messageMenuCopy(), L10n.messageMenuCopyLink()])
        #expect(messageMenu.isEmpty == false)
        #expect(!messageMenu.contains(L10n.messageMenuPin()) && !messageMenu.contains(L10n.messageMenuUnpin()), "\(messageMenu)")
    }

    /// The room pins a message the store lacks, which the server has, one it answers 404 for, a message, a state event
    /// and a message whose key never arrived. The tab fetches the two missing ones by ID once each, lists the fetched
    /// message, the message and the undecryptable one (as the transcript shows it) in the list's order, and leaves out the
    /// 404 and the state event; once the message is deleted, it leaves the list and the count.
    @Test func pinnedListFollowsTheEventOrderAndOmitsUndisplayablePins() async throws {
        let state = [Self.moderator, Self.pins(#"["$far:fabric.test","$gone:fabric.test","$red:fabric.test","$topic:fabric.test","$secret:fabric.test"]"#)]
        let extra = [
            SceneMessage.text("$red:fabric.test", in: Self.room, body: "soon gone", at: 1_700_000_300_000),
            SceneMessage(room: Self.room, id: "$topic:fabric.test", type: "m.room.topic", content: #"{"topic":"pinned topic"}"#, timestamp: 1_700_000_302_000, stateKey: ""),
            SceneMessage.encrypted("$secret:fabric.test", in: Self.room, at: 1_700_000_303_000),
        ]
        let open = try await Self.launch(state: state, extra: extra) { scene, _ in
            scene.transport.answer(.get, Self.eventPath("$far:fabric.test"), status: 200, body: Self.farEvent)
            scene.transport.answer(.get, Self.eventPath("$gone:fabric.test"), status: 404, body: #"{"errcode":"M_NOT_FOUND","error":"no"}"#)
        }
        await open.waitUntilOwned()
        let window = open.window

        try Self.press(L10n.headerTabPins(), in: window)
        await open.scene.settle { window.pinsTab?.shownPins.count == 3 && window.pinsTab?.shownPins.allSatisfy { if case .shown = $0 { true } else { false } } == true }
        let tab = try #require(window.pinsTab)
        let beforeRedaction = Self.events(of: tab)
        Self.sync([Self.redaction(of: "$red:fabric.test")], in: open)
        await open.scene.settle { window.pinsTab?.shownCards.count == 2 }
        let listed = Self.events(of: tab)
        let secret = tab.shownPins.compactMap { pin -> TimelineItemContent? in
            if case .shown(let event, let item) = pin, event.rawValue == "$secret:fabric.test" { item.content } else { nil }
        }.first
        let fetches = (
            far: open.scene.transport.count(.get, Self.eventPath("$far:fabric.test")), gone: open.scene.transport.count(.get, Self.eventPath("$gone:fabric.test"))
        )
        let count = window.header.pinCount
        await open.close()

        #expect(beforeRedaction == ["$far:fabric.test", "$red:fabric.test", "$secret:fabric.test"])
        #expect(listed == ["$far:fabric.test", "$secret:fabric.test"])
        #expect(Self.isPlaceholder(secret))
        #expect(fetches.far == 1)
        #expect(fetches.gone == 1)
        #expect(count == 2)
    }

    /// With nothing pinned the tab shows the wording for someone who may pin, the header's
    /// Pins tab has no count, and when the only pin is unpinned while the tab is open, the empty state replaces the list;
    /// the words sit high on the tab's grey field, their middle 26% of the way down, as Slack's empty Pins tab
    /// (`states/071`).
    @Test func pinsTabWithoutPinsShowsItsEmptyState() async throws {
        let open = try await Self.launch(state: [Self.moderator, Self.pins(#"["$a:fabric.test"]"#)])
        await open.waitUntilOwned()
        let window = open.window
        try Self.press(L10n.headerTabPins(), in: window)
        await open.scene.settle { window.pinsTab?.shownCards.count == 1 }

        Self.sync([Self.pinnedList("[]", id: "$pins-empty:fabric.test")], state: [Self.moderatorEvent], in: open)
        await open.scene.settle { (window.pinsTab?.stateView as? TextStateView) != nil }
        let state = window.pinsTab?.stateView as? TextStateView
        state?.layoutSubtreeIfNeeded()
        let title = state?.titleLabel?.stringValue
        let body = state?.bodyLabel?.stringValue.replacingOccurrences(of: "\u{00A0}", with: " ")
        let placement = state?.statePlacement
        let height = state?.bounds.height ?? 0
        let middle = ((state?.titleLabel?.frame.minY ?? 0) + (state?.bodyLabel?.frame.maxY ?? 0)) / 2
        let onTheField = window.pinsTab?.view.isOpaque == true
        let count = window.header.pinCount
        let tabTitle = Self.tab(L10n.headerTabPins(), in: window)?.attributedTitle.string
        await open.close()

        #expect(title == L10n.pinsTabEmpty())
        #expect(body == L10n.pinsTabEmptyMayPin())
        #expect(placement == .upperCard)
        #expect(abs(middle - (height * 0.225).rounded()) <= 1, "the words' middle at \(middle) of \(height), not where Slack's live Pins puts them")
        #expect(onTheField)
        #expect(count == 0)
        #expect(tabTitle == L10n.headerTabPins())
    }

    /// A failed refresh leaves the same cards visible and offers Retry even when the last good list was empty.
    @Test(arguments: [false, true])
    func failedRefreshKeepsPinsAndOffersRetry(hasPin: Bool) async throws {
        let ids = hasPin ? #"["$a:fabric.test"]"# : "[]"
        let open = try await Self.launch(state: [Self.moderator, Self.pins(ids)])
        await open.waitUntilOwned()
        try Self.press(L10n.headerTabPins(), in: open.window)
        await open.scene.settle {
            guard let tab = open.window.pinsTab, let output = tab.model.content.displayed else { return false }
            return !tab.showsNothingYet && tab.shownCards.count == output.count && output.count == (hasPin ? 1 : 0)
        }
        let tab = try #require(open.window.pinsTab)
        let output = try #require(tab.model.content.displayed)
        let pane = try #require(tab.view as? PinnedMessagesPane)
        pane.layoutSubtreeIfNeeded()
        let before = tab.shownCards.first
        let origin = pane.scroll.contentView.bounds.origin

        tab.applyReadState(.failedKeeping(output, .busy))
        pane.layoutSubtreeIfNeeded()
        let cardKept = tab.shownCards.first === before && before?.isHiddenOrHasHiddenAncestor != true
        let viewportKept = pane.scroll.contentView.bounds.origin == origin && !pane.scroll.isHidden
        let errorReplacedEmpty = tab.stateView == nil
        let notice = pane.refreshNotice
        let retry = notice?.retry
        retry?.performClick(nil)
        if retry != nil {
            await open.scene.settle { pane.refreshNotice == nil }
        }
        let cleared = pane.refreshNotice == nil
        await open.close()

        #expect((before != nil) == hasPin)
        #expect(cardKept && viewportKept)
        #expect(errorReplacedEmpty)
        #expect(notice?.sentence.stringValue == L10n.pinsTabReadFailedBody())
        #expect(retry?.title == L10n.pinsTabTryAgain())
        #expect(cleared)
    }

    /// Pressing a pinned message's card goes to it as a link to it does: the Messages tab shows again, the transcript
    /// holds the message and flashes it. Opening the tab and going to the message send no read receipt, read marker or
    /// typing notice beyond what showing the conversation sent.
    @Test func pinnedRowJumpsToTheEventAndTheTabSendsNothing() async throws {
        let open = try await Self.launch(state: [Self.moderator, Self.pins(#"["$a:fabric.test"]"#)])
        let window = open.window
        await open.commandsSettled()
        let sentBefore = Self.seenByOthers(in: open)
        try Self.press(L10n.headerTabPins(), in: window)
        await open.scene.settle { window.pinsTab?.shownCards.count == 1 }
        await open.commandsSettled()
        let sentWhileShown = Self.seenByOthers(in: open)
        let card = try #require(window.pinsTab?.shownCards.first)

        let pressed = card.target.accessibilityPerformPress()
        let a = try EventId("$a:fabric.test")
        await open.scene.settle {
            window.shownTab == .messages && window.timeline.searchJump?.event == a && window.timeline.displayed.contains { $0.id == .item(.event(a)) }
        }
        let held = window.timeline.displayed.contains { $0.id == .item(.event(a)) }
        await open.close()

        #expect(pressed)
        #expect(held)
        #expect(sentWhileShown == sentBefore)
    }

    /// A tab reveals the pin immediately, without first showing a different part of the conversation.
    @Test func aPinOutsideTheViewportLandsOnTheFirstFrame() async throws {
        let newer = (0..<32).map { index in
            SceneMessage.text("$later\(index):fabric.test", in: Self.room, body: "Later \(index)", at: 1_700_000_300_000 + Int64(index))
        }
        let open = try await Self.launch(state: [Self.moderator, Self.pins(#"["$a:fabric.test"]"#)], extra: newer)
        let window = open.window
        let timeline = window.timeline
        let event = try EventId("$a:fabric.test")
        let row = try #require(timeline.jumpRow(of: event))
        let before = timeline.table.rect(ofRow: row).intersects(timeline.scrollView.contentView.documentVisibleRect)
        try Self.press(L10n.headerTabPins(), in: window)
        await open.scene.settle { window.pinsTab?.shownCards.count == 1 }
        let pin = try #require(window.pinsTab?.shownCards.first)
        #expect(pin.target.accessibilityPerformPress())
        await open.scene.settle { window.shownTab == .messages }
        #expect(!timeline.isAnimatingMessageLanding)
        #expect(timeline.searchJump?.event == event)
        let landed = try #require(timeline.jumpRow(of: event))
        let visible = timeline.table.rect(ofRow: landed).intersects(timeline.scrollView.contentView.documentVisibleRect)
        await open.close()
        #expect(!before)
        #expect(visible)
    }

    /// Reaction controls must act on their card without following the pin to Messages.
    @Test func pinnedReactionStaysInThePinnedList() async throws {
        let open = try await Self.launch(state: [Self.moderator, Self.pins(#"["$a:fabric.test"]"#)])
        try Self.press(L10n.headerTabPins(), in: open.window)
        await open.scene.settle { open.window.pinsTab?.shownCards.first?.row.item != nil }
        let tab = try #require(open.window.pinsTab)
        let item = try #require(tab.shownCards.first?.row.item)
        tab.interact(.addReaction, on: item, anchor: nil)
        await open.scene.settle { open.scene.prompts.reactionChoices.count == 1 }
        let choices = open.scene.prompts.reactionChoices.count
        let stayed = open.window.pinsTab === tab
        await open.close()
        #expect(choices == 1)
        #expect(stayed)
    }

    /// Each pinned message's card is one VoiceOver button that reads the message as its transcript row reads it, the
    /// sender's name and the words included, and carries Unpin and Copy Link as actions; the header's Pins tab reads its
    /// count after its name; the window with the tab open passes the accessibility audit, the cards' rows included.
    @Test func pinnedCardsReadAsTheirMessagesAndPassTheAudit() async throws {
        let open = try await Self.launch(state: [Self.moderator, Self.pins(#"["$a:fabric.test","$b:fabric.test"]"#)])
        let window = open.window
        let a = try EventId("$a:fabric.test")
        let index = try #require(window.timeline.displayed.firstIndex { $0.id == .item(.event(a)) })
        window.timeline.view.layoutSubtreeIfNeeded()
        let transcriptRead = (window.timeline.table.rowView(atRow: index, makeIfNecessary: true) as? TimelineRowView)?.accessibilityLabel()

        try Self.press(L10n.headerTabPins(), in: window)
        await open.scene.settle { window.pinsTab?.shownCards.count == 2 && window.pinsTab?.shownCards.allSatisfy { $0.row.drawnLines.isEmpty == false } == true }
        let tab = try #require(window.pinsTab)
        let reads = tab.shownCards.map { $0.target.accessibilityLabel() ?? "" }
        let roles = tab.shownCards.map { $0.target.accessibilityRole() }
        let actions = tab.shownCards.first?.target.accessibilityCustomActions()?.map(\.name)
        let help = Self.tab(L10n.headerTabPins(), in: window)?.accessibilityHelp()
        var sweep = SurfaceSweep()
        sweep.audit("pins tab", window.window)
        await open.close()

        #expect(transcriptRead?.contains("first pinned") == true)
        // Pins include the day in the timestamp. The transcript gets it from the day divider instead.
        let pinnedRead = try #require(reads.first)
        let spoken = try #require(transcriptRead?.components(separatedBy: ", "))
        #expect(spoken.count == 3 && spoken.allSatisfy { pinnedRead.contains($0) })
        #expect(pinnedRead.contains("2023"))
        #expect(reads.last?.contains("second pinned") == true)
        #expect(roles == [.button, .button])
        #expect(actions == [L10n.messageMenuCopy(), L10n.messageMenuCopyLink(), L10n.messageMenuUnpin(), L10n.messageMenuDelete()])
        #expect(help == "2")
        #expect(sweep.findings.isEmpty, "\(sweep.findings.joined(separator: "\n"))")
    }

    @Test func readingPinsLeavesTheFirstKeyboardChoiceToTheReader() async throws {
        let open = try await Self.launch(state: [Self.moderator, Self.pins(#"["$a:fabric.test","$b:fabric.test"]"#)])
        let window = open.window
        let shell = try #require(window.window as? ShellWindow)
        shell.keyboardNavigation = { false }
        open.scene.screenReader.state = .notRunning
        try #require(shell.makeFirstResponder(window.pane.composer?.textView))
        try Self.press(L10n.headerTabPins(), in: window)
        await open.scene.settle { window.pinsTab?.shownCards.count == 2 && window.pane.showsTabContent }
        shell.layoutIfNeeded()
        let pins = try #require(window.pinsTab)
        #expect(shell.firstResponder === pins.view)
        let down = try #require(WindowFocusOrderTests.key(.downArrow, in: shell))
        shell.firstResponder?.keyDown(with: down)
        #expect(shell.firstResponder === pins.shownCards.first)
        shell.firstResponder?.keyDown(with: down)
        #expect(shell.firstResponder === pins.shownCards.last)
        await open.close()
    }

    /// Each shown card is one stop of the window's key-view loop, the cards linked in the list's order and none of their
    /// rows' own buttons a stop. Tab and the arrows move between cards. Return opens the focused message.
    ///
    /// Breakage (2026-11-15): with the row's buttons walked, the stop after the first card was a button inside it.
    @Test func pinnedCardsAreKeyViewStopsAndReturnGoesToTheMessage() async throws {
        let open = try await Self.launch(state: [Self.moderator, Self.pins(#"["$a:fabric.test","$b:fabric.test"]"#)])
        let window = open.window
        try Self.press(L10n.headerTabPins(), in: window)
        await open.scene.settle { window.pinsTab?.shownCards.count == 2 && window.pinsTab?.shownCards.allSatisfy { $0.row.drawnLines.isEmpty == false } == true }
        let tab = try #require(window.pinsTab)
        let shell = try #require(window.window)
        let cards = tab.shownCards
        shell.recalculateKeyViewLoop()
        var loop: [NSView] = []
        var next = KeyViewLoop.next(after: cards[0])
        while let view = next, view !== cards[0], loop.count < 400 {
            loop.append(view)
            next = KeyViewLoop.next(after: view)
        }

        shell.makeFirstResponder(cards[0])
        shell.selectKeyView(following: cards[0])
        let afterTab = shell.firstResponder
        let up = try #require(WindowFocusOrderTests.key(.upArrow, in: shell))
        let down = try #require(WindowFocusOrderTests.key(.downArrow, in: shell))
        let enter = try #require(WindowFocusOrderTests.key(.carriageReturn, in: shell))
        shell.firstResponder?.keyDown(with: up)
        let afterUp = shell.firstResponder
        shell.firstResponder?.keyDown(with: down)
        let afterDown = shell.firstResponder
        let spokenFocus = cards.map { $0.target.isAccessibilityFocused() }
        shell.firstResponder?.keyDown(with: enter)
        let b = try EventId("$b:fabric.test")
        await open.scene.settle { window.shownTab == .messages && window.timeline.searchJump != nil }
        let jumped = window.timeline.searchJump?.event
        await open.close()

        #expect(loop.first === cards[1])
        #expect(!loop.contains { view in cards.contains { view !== $0 && view.isDescendant(of: $0) } })
        let focusable = cards.map(\.canBecomeKeyView)
        #expect(focusable == [true, true])
        #expect(afterTab === cards[1])
        #expect(afterUp === cards[0])
        #expect(afterDown === cards[1])
        #expect(spokenFocus == [false, true])
        #expect(jumped == b)
    }

    @Test(arguments: ["reorder", "remove", "removeAfterScroll"])
    func aRemotePinChangeKeepsAVisibleKeyboardTargetInReadingOrder(_ change: String) async throws {
        let ids = (0..<20).map { "$pin\($0):fabric.test" }
        func list(_ events: [String]) -> String { "[" + events.map { "\"\($0)\"" }.joined(separator: ",") + "]" }
        let messages = ids.enumerated().map { index, id in
            SceneMessage.text(id, in: Self.room, body: "Note \(index)", at: 1_700_000_300_000 + Int64(index))
        }
        let open = try await Self.launch(state: [Self.pins(list(ids))], extra: messages)
        let shell = try #require(open.window.window)
        await open.waitUntilOwned()
        try Self.press(L10n.headerTabPins(), in: open.window)
        await open.scene.settle { open.window.pinsTab?.shownCards.count == ids.count }
        let tab = try #require(open.window.pinsTab)
        shell.layoutIfNeeded()
        let reading = tab.shownCards[10]
        let scroll = try #require(reading.enclosingScrollView)
        let index = change == "removeAfterScroll" ? 0 : 10
        try #require(shell.makeFirstResponder(tab.shownCards[index]))
        scroll.contentView.scroll(to: NSPoint(x: 0, y: reading.frame.minY - 140))
        // Before the final text layout, any of these rows can still grow. When the keyboard
        // choice is offscreen, the first whole card is the reading position.
        let top = try #require(tab.shownCards.first { scroll.documentVisibleRect.contains($0.frame) })
        let anchor = change == "removeAfterScroll" ? top : reading
        let offset = anchor.frame.minY - scroll.documentVisibleRect.minY
        var updated = ids
        if change == "reorder" { updated.insert(updated.removeLast(), at: 0) }
        else { updated.remove(at: index) }
        Self.sync([Self.pinnedList(list(updated), id: "$reordered:fabric.test")], in: open)
        await open.scene.settle { Self.events(of: tab) == updated }
        shell.layoutIfNeeded()
        let target = change == "remove" ? tab.shownCards[10] : anchor
        let focused = try #require(shell.firstResponder as? PinCardView)
        #expect(focused === target)
        #expect(scroll.documentVisibleRect.contains(focused.frame))
        #expect(abs(target.frame.minY - scroll.documentVisibleRect.minY - offset) <= 1)
        let native = scroll.documentView?.subviews.compactMap { $0 as? PinCardView } ?? []
        #expect(native.elementsEqual(tab.shownCards, by: { $0 === $1 }))
        await open.close()
    }

    /// Scrolling away by hand must not leave Return pointing at an invisible message.
    @Test func returnRevealsAnOffscreenPinBeforeFollowingIt() async throws {
        let ids = (0..<18).map { "$pin\($0):fabric.test" }
        let pins = "[" + ids.map { "\"" + $0 + "\"" }.joined(separator: ",") + "]"
        let messages = ids.enumerated().map { index, id in
            SceneMessage.text(id, in: Self.room, body: "Notice \(index)", at: 1_700_000_300_000 + Int64(index))
        }
        let open = try await Self.launch(state: [Self.pins(pins)], extra: messages)
        let shell = try #require(open.window.window)
        try Self.press(L10n.headerTabPins(), in: open.window)
        await open.scene.settle { open.window.pinsTab?.shownCards.count == ids.count }
        shell.layoutIfNeeded()
        let card = try #require(open.window.pinsTab?.shownCards.last)
        let scroll = try #require(card.enclosingScrollView)
        shell.makeFirstResponder(card)
        let revealed = scroll.documentVisibleRect.intersects(card.frame)
        scroll.contentView.scroll(to: .zero)
        let outside = !scroll.documentVisibleRect.intersects(card.frame)
        let enter = try #require(WindowFocusOrderTests.key(.carriageReturn, in: shell))
        card.keyDown(with: enter)
        let stayed = open.window.shownTab == .pins && shell.firstResponder === card
        let returned = scroll.documentVisibleRect.intersects(card.frame)
        await open.close()

        #expect(revealed && outside)
        #expect(stayed && returned)
    }

    /// Revisiting a cached width needs to change the drawn lines as well as the row height, in the same frame.
    @Test func returningToANarrowPinsTabWrapsTheTextAgain() async throws {
        let event = try EventId("$wrap:fabric.test")
        let body = "Use the blue paper for the foldout and the yellow one for the cover. Keep the back page blank."
        let message = SceneMessage.text(event.rawValue, in: Self.room, body: body, at: 1_700_000_300_000)
        let open = try await Self.launch(state: [Self.moderator, Self.pins(#"["$wrap:fabric.test"]"#)], extra: [message])
        let window = try #require(open.window.window)
        let narrow = NSSize(width: 512, height: 796)
        let wide = NSSize(width: 1326, height: 796)
        SearchWindowTests.resize(window, to: wide)
        try await open.scene.settled(throwing: { try Self.press(L10n.headerTabPins(), in: open.window) })
        let tab = try #require(open.window.pinsTab)
        await open.scene.settle { tab.card(of: event)?.row.textView.text != nil }
        let row = try #require(tab.card(of: event)?.row)
        let original = try #require(row.textView.text?.lines.count)

        SearchWindowTests.resize(window, to: narrow)
        await open.scene.settle { (row.textView.text?.lines.count ?? 0) > original }
        let wrapped = try #require(row.textView.text?.lines.count)
        SearchWindowTests.resize(window, to: wide)
        let expanded = row.textView.text?.lines.count
        SearchWindowTests.resize(window, to: narrow)
        let restored = row.textView.text?.lines.count
        await open.close()

        #expect(wrapped > original)
        #expect(expanded == original)
        #expect(restored == wrapped)
    }

    /// A pinned message of six lines shows all six in its card, as the transcript's row of the same message does, and its
    /// row is laid out for all of them: a message is never folded where it is read (DECISIONS "Folding").
    @Test func pinnedCardShowsTheWholeMessage() async throws {
        let long = SceneMessage.text("$long:fabric.test", in: Self.room, body: #"one\ntwo\nthree\nfour\nfive\nsix"#, at: 1_700_000_300_000)
        let open = try await Self.launch(state: [Self.moderator, Self.pins(#"["$long:fabric.test","$a:fabric.test"]"#)], extra: [long])
        let window = open.window
        let event = try EventId("$long:fabric.test")
        let row: TimelineRowID = .item(.event(event))
        let index = try #require(window.timeline.displayed.firstIndex { $0.id == row })
        window.timeline.view.layoutSubtreeIfNeeded()
        let transcriptRow = try #require(window.timeline.table.rowView(atRow: index, makeIfNecessary: true) as? TimelineRowView)
        await open.scene.settle { transcriptRow.textView.text?.lines.count == 6 }

        try Self.press(L10n.headerTabPins(), in: window)
        await open.scene.settle {
            let shown = window.pinsTab?.card(of: event)?.row.textView.text != nil
            return shown && window.pinsTab?.shownCards.count == 2
        }
        let card = try #require(window.pinsTab?.card(of: event))
        window.pinsTab?.view.layoutSubtreeIfNeeded()
        let shownLines = card.row.textView.text?.lines ?? []
        let shownHeight = card.row.textView.text?.size.height ?? 0
        let item = try #require(card.row.item)
        let textWidth = TimelineRowMetrics.textWidth(inTableOf: card.row.frame.width)
        let laidOutFor = TimelineRowMetrics.height(of: item, textHeight: shownHeight, textWidth: textWidth)
        let cardHeight = card.frame.height
        let rowHeight = card.row.frame.height
        let transcriptText = transcriptRow.textView.text?.size.height ?? 0
        let transcriptLines = transcriptRow.textView.text?.lines.count
        await open.close()

        #expect(shownLines.count == 6)
        #expect(shownLines.last.map { abs($0.bottom - shownHeight) < 0.5 } == true)
        #expect(rowHeight == laidOutFor)
        #expect(cardHeight == rowHeight - TimelineRowMetrics.avatarTop - TimelineRowMetrics.runBottom + PinsTabViewController.padding + PinnedMessagesLayout.bottomPadding)
        #expect(abs(transcriptText - shownHeight) < 0.5, "card text \(shownHeight), transcript text \(transcriptText)")
        #expect(transcriptLines == 6)
    }

    /// A `/sync` that does not continue the stored conversation and carries no `prev_batch` (the spec's "no earlier
    /// events are available") brings D: DC 7.3 puts a second "history hidden" line after C, and the transcript draws both
    /// lines, the first above A and the second between C and D, as two rows; its guard against repeated rows does not
    /// fire. The order is forced: the sync is answered only once the room's rows are drawn.
    ///
    /// Breakage (2026-11-17): both lines had one identity, the guard dropped the second and recorded `repeatedRows`.
    @Test func twoHistoryHiddenLinesAreDrawnInTheirPlaces() async throws {
        let open = try await Self.launch(state: [Self.moderator])
        await open.waitUntilOwned()
        let window = open.window
        let d = try EventId("$d:fabric.test")
        let message = #"{"event_id":"$d:fabric.test","type":"m.room.message","sender":"@alice:fabric.test","origin_server_ts":1700000400000,"content":{"msgtype":"m.text","body":"after the break"}}"#

        Self.sync([message], in: open)
        await open.scene.settle { window.timeline.displayed.contains { $0.id == .item(.event(d)) } }
        let shape = window.timeline.displayed.compactMap { row -> String? in
            switch row.content {
            case .boundary(.visibilityLimit): "hidden"
            case .message(let item): item.header.event.rawValue
            default: nil
            }
        }
        let alarms = window.timeline.alarms
        await open.close()

        #expect(shape == ["hidden", "$a:fabric.test", "$b:fabric.test", "$c:fabric.test", "hidden", "$d:fabric.test"], "\(shape)")
        #expect(alarms.isEmpty)
    }

    /// Launches over one room holding messages A (at 100 s), B (200 s) and C (300 s) and the room `state`, then
    /// `extra`, shows the room and waits for its header.
    static func launch(
        state: [SceneState], extra: [SceneMessage] = [], prepare: @escaping (AppScene, RegisteredAccount) async throws -> Void = { _, _ in }
    ) async throws -> OpenWindow {
        let messages = [
            SceneMessage.text("$a:fabric.test", in: room, body: "first pinned", at: 1_700_000_100_000),
            SceneMessage.text("$b:fabric.test", in: room, body: "second pinned", at: 1_700_000_200_000),
            SceneMessage.text("$c:fabric.test", in: room, body: "third pinned", at: 1_700_000_250_000),
        ]
        let open = try await OpenWindow.launch(rooms: 1, extra: messages + extra, state: [0: state], prepare: prepare)
        try await open.showRoomWithRows(open.rooms[0])
        await open.scene.settle { open.window.shownFacts?.room == open.rooms[0] }
        return open
    }

    /// The titles of the message menu of `event`'s row in the transcript, read from its row view without opening it.
    static func messageMenu(of event: EventId, in window: MainWindowController) throws -> [String] {
        let index = try #require(window.timeline.displayed.firstIndex { $0.id == .item(.event(event)) })
        window.timeline.view.layoutSubtreeIfNeeded()
        let row = try #require(window.timeline.table.rowView(atRow: index, makeIfNecessary: true) as? TimelineRowView)
        return row.messageMenu()?.items.map(\.title) ?? []
    }

    /// Presses the header tab labelled `label` through Accessibility.
    static func press(_ label: String, in window: MainWindowController) throws {
        let tab = try #require(Self.tab(label, in: window))
        _ = tab.accessibilityPerformPress()
    }

    /// The header tab labelled `label`.
    static func tab(_ label: String, in window: MainWindowController) -> NSButton? {
        window.header.tabs.first { $0.accessibilityLabel() == label }
    }

    /// The events of the tab's cards, in their shown order.
    static func events(of tab: PinsTabViewController) -> [String] {
        tab.shownCards.compactMap { $0.row.item.flatMap { item in if case .item(.event(let event)) = item.id { event.rawValue } else { nil } } }
    }

    /// Whether `content` is the transcript's placeholder of a message it cannot decrypt (yet).
    static func isPlaceholder(_ content: TimelineItemContent?) -> Bool {
        switch content {
        case .awaitingDecryption?, .undecryptable?: true
        default: false
        }
    }

    /// The requests another person could see that the scene's server received so far: receipts, read markers and
    /// typing notices.
    static func seenByOthers(in open: OpenWindow) -> [String] {
        open.scene.transport.paths.filter { $0.contains("/receipt/") || $0.contains("/read_markers") || $0.contains("/typing/") }
    }

    /// Power levels giving the account 50, the state default the pinned list needs.
    static let moderator = PinsCompositionTests.moderator
    /// The power levels of `moderator` as a state event of a `/sync` answer.
    static let moderatorEvent =
        #"{"event_id":"$power-again:fabric.test","type":"m.room.power_levels","state_key":"","sender":"@alice:fabric.test","origin_server_ts":1700000000000,"content":\#(moderator.content)}"#
    /// Power levels giving the account 0 under the state default of 50.
    static let member = SceneState(type: "m.room.power_levels", content: #"{"users":{"@alice:fabric.test":100,"@me:fabric.test":0}}"#)

    /// The `m.room.pinned_events` state pinning `list` (a JSON array text).
    static func pins(_ list: String) -> SceneState {
        PinsCompositionTests.pins(list)
    }

    /// Alice's new pinned list `list` as a state event of the room's timeline, as another device's change syncs.
    static func pinnedList(_ list: String, id: String) -> String {
        #"{"event_id":"\#(id)","type":"m.room.pinned_events","state_key":"","sender":"@alice:fabric.test","origin_server_ts":1700000400000,"content":{"pinned":\#(list)}}"#
    }

    /// Alice's deletion of `event`, as it syncs.
    static func redaction(of event: String) -> String {
        #"{"event_id":"$redaction:fabric.test","type":"m.room.redaction","sender":"@alice:fabric.test","origin_server_ts":1700000500000,"redacts":"\#(event)","content":{"redacts":"\#(event)"}}"#
    }

    /// Answers the next `/sync` with `events` in the room's timeline, as the server sends what another device did, and
    /// `state` in its state section: the app's first `/sync` after the launch is an initial one, whose room carries the
    /// room's whole state, so a test that reads the account's power after it gives the power levels again.
    static func sync(_ events: [String], state: [String] = [], in open: OpenWindow) {
        let body =
            #"{"next_batch":"s-pins-\#(events.count)","rooms":{"join":{"!room0:fabric.test":{"state":{"events":[\#(state.joined(separator: ","))]},"timeline":{"events":[\#(events.joined(separator: ","))],"limited":false}}}}}"#
        open.scene.transport.answerOnce(.get, "/_matrix/client/v3/sync", status: 200, body: body)
    }

    /// Scripts the server for an edit of the pinned list: an empty `/sync`, the list `before` until the write starts and
    /// `after` from then on; the write succeeds.
    static func scriptWrites(_ transport: CountingTransport, before: String, after: String) {
        PinsCompositionTests.script(transport, before: before, after: after)
    }

    /// The path of the fetch of `event` by ID.
    static func eventPath(_ event: String) -> String {
        "/_matrix/client/v3/rooms/!room0:fabric.test/event/\(event)"
    }

    /// The message the store lacks, as `GET /rooms/{roomId}/event/{eventId}` returns it.
    static let farEvent =
        #"{"event_id":"$far:fabric.test","room_id":"!room0:fabric.test","type":"m.room.message","sender":"@alice:fabric.test","origin_server_ts":1700000000500,"content":{"msgtype":"m.text","body":"from long ago"}}"#
}
