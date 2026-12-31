import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestViews
import Foundation
import Testing

@testable import FabricUI

/// R10's bar ("290 new messages since 10:15 PM" with Mark as Read, the lead's decisions of 2026-11-17): it shows over
/// the transcript of a conversation opened with unread messages, with the New line resting under it. The bar stays
/// through partial reads and the line stays until dismissal.
@MainActor
@Suite(.scratchDirectory)
struct UnreadSinceBarTests {
    /// The conversation.
    nonisolated static let room = try! RoomId("!bar:example.org")
    /// Alice's messages: `$m1` to `$m300`, a second apart: more than one window, so a window that moved to the newest messages would not hold the first unread one.
    nonisolated static let messages = (1...300).map { ListsMessage("$m\($0)", in: room, body: "words", at: 1_700_000_100_000 + Int64($0) * 1_000) }
    /// The New line's height: the most the message under it moves when it goes.
    nonisolated static let lineHeight = 1.0
    /// When `$m11`, the first unread one, was sent.
    nonisolated static let firstSent = ServerInstant(milliseconds: 1_700_000_100_000 + 11 * 1_000)

    /// Opened at its read position with 290 of 300 messages unread, the bar shows from the first update that shows rows,
    /// saying 20 and the first unread message's time; the New line rests just under the bar in every update, the bar
    /// never covers it, and the unread-above pill, which would say the same, is not shown.
    @Test func theBarSaysHowManyAreNewAndSinceWhenWithTheNewLineUnderIt() async throws {
        let store = try await Self.storeReadUpTo("$m10")
        let window = TimelineWindow(store: store)
        let recorder = BarRecorder(window.timeline)
        window.timeline.onApplied = { recorder.record() }
        let model = window.model(of: Self.room, anchor: .readPosition)

        window.timeline.show(model, history: window.pagination)
        _ = await window.settle(model)
        let updates = recorder.updates
        let expected = "290 new messages since \(isolated(model.formatter.moment(of: Self.firstSent, inTheYearOf: nil)))"
        window.close()
        await store.release()

        #expect(!updates.isEmpty)
        #expect(updates.allSatisfy { $0.words == expected }, "\(updates)")
        #expect(updates.allSatisfy { $0.lineOffset.map { abs($0 - Double(recorder.rest)) < 1 } == true }, "\(updates)")
        #expect(updates.allSatisfy { $0.lineOffset.map { $0 >= Double(recorder.barBottom) } == true }, "the bar covers the New line: \(updates)")
        #expect(updates.allSatisfy { !$0.unreadPill }, "\(updates)")
    }

    /// B46: the opening's choice of its first unread message arrives after the window's rows already showed, the rows
    /// unchanged (a short conversation's newest page is its unread page); the list stood at its end with the New line far
    /// above. The next frame places the New line at its rest under the bar, and the opening's placement is spent. The
    /// conversation is short, all of it in one window as B46's, so its end asks for no newer rows; the choice arrives not
    /// yet placed before the list stands at its end, as in the failing run.
    @Test func aLateUnreadChoiceOnUnchangedRowsPlacesTheNewLine() async throws {
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Bar", members: [ListsStore.alice])
        _ = try await store.sync(Array(Self.messages.prefix(80)))
        try await store.receipt(Self.room, from: StartCase.me, at: "$m10")
        let window = TimelineWindow(store: store)
        let model = window.model(of: Self.room, anchor: .readPosition)
        window.timeline.show(model, history: window.pagination)
        _ = await window.settle(model)
        let timeline = window.timeline
        let marker = try #require(timeline.displayed.firstIndex { $0.content == .readMarker })
        let rows = timeline.displayed.map(\.id)
        model.receiveLateUnreadChoice()
        let stagedState = model.openingStateForTests
        timeline.scrollToLiveEdge()
        let atEnd = timeline.table.rect(ofRow: marker).minY - timeline.scrollView.contentView.bounds.minY
        let pending = model.needsOpeningUnreadPlacement
        let atEndState = model.openingStateForTests

        timeline.requestFrame()
        _ = await window.settle(model)
        let offset = timeline.table.rect(ofRow: marker).minY - timeline.scrollView.contentView.bounds.minY
        let rest = timeline.newLineRest
        let sameRows = timeline.displayed.map(\.id) == rows
        let placed = !model.needsOpeningUnreadPlacement
        window.close()
        await store.release()

        #expect(pending, "the opening's unread choice waits to be placed: staged \(stagedState); at the end \(atEndState)")
        #expect(sameRows, "the rows are unchanged")
        #expect(atEnd < -100, "the list stood at its end with the New line above: \(atEnd)")
        #expect(abs(offset - rest) < 1, "the New line rests at \(rest), not \(offset)")
        #expect(placed)
    }

    @Test func theNewLabelDrawsOverAHighlightedMessage() async throws {
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Bar", members: [ListsStore.alice])
        _ = try await store.sync(Array(Self.messages.prefix(3)))
        try await store.receipt(Self.room, from: StartCase.me, at: "$m1")
        let window = TimelineWindow(store: store)
        window.window.appearance = NSAppearance(named: .darkAqua)
        let timeline = window.timeline
        let model = window.model(of: Self.room, anchor: .readPosition)
        timeline.show(model, history: window.pagination)
        _ = await window.settle(model)
        let marker = try #require(timeline.index(of: .readMarker))
        let message = try #require(timeline.table.rowView(atRow: marker + 1, makeIfNecessary: false) as? TimelineRowView)
        message.thread = .openBeside
        window.layout()

        let view = timeline.view
        let bounds = view.bounds
        let markerFrame = timeline.table.rect(ofRow: marker)
        let rule = view.convert(markerFrame, from: timeline.table)
        let label = timeline.unreadLabelFrame(at: marker, in: view)
        let top = view.isFlipped ? label.minY : bounds.maxY - label.maxY
        let bottom = top + label.height
        let ruleTop = view.isFlipped ? rule.minY : bounds.maxY - rule.maxY
        let pixels = try PixelGrid(ComponentGallery.bitmap(of: view))
        let red = FabricColor.resolved(.newLine, in: .dark)
        let columns = Int((label.minX * 2).rounded(.up))..<Int((label.maxX * 2).rounded(.down))
        func hasLabelInk(from start: CGFloat, to end: CGFloat) -> Bool {
            (Int((start * 2).rounded(.up))..<Int((end * 2).rounded(.down))).contains { y in
                columns.contains { x in pixels[x: x, y: y].deltaE(to: red) < 8 }
            }
        }
        #expect(markerFrame.height == 1)
        #expect(hasLabelInk(from: top, to: ruleTop))
        #expect(hasLabelInk(from: ruleTop + rule.height, to: bottom))

        timeline.hide()
        #expect(timeline.readMarkerLabel.isHidden)
        window.close()
        await store.release()
    }

    /// The bar is always outside the scrollable surface. The same invariant
    /// covers wrapped rows and search landings, including after a scroll.
    @Test(arguments: [false, true])
    func aScrollOrSearchLandingKeepsTheBannerOutsideTheMessageArea(searching: Bool) async throws {
        let store = try await Self.storeReadUpTo("$m10")
        let window = TimelineWindow(store: store)
        window.window.setContentSize(CGSize(width: 456, height: 330))
        let timeline = window.timeline
        let anchor: TimelineAnchor = searching ? .around(try EventId("$m290")) : .readPosition
        let model = window.model(of: Self.room, anchor: anchor)
        timeline.show(model, history: window.pagination)
        _ = await window.settle(model)
        window.layout()
        let start = timeline.scrollView.contentView.documentVisibleRect.minY
        for delta: CGFloat in [0, -40, 52] {
            timeline.scroll(toY: start + delta)
            window.layout()
            #expect(!timeline.unreadBar.isHidden)
            #expect(!timeline.unreadBar.frame.intersects(timeline.scrollView.frame))
            #expect(!timeline.unreadBar.frame.isEmpty)
            #expect(timeline.view.bounds.contains(timeline.unreadBar.frame))
        }
        window.close()
        await store.release()
    }

    @Test func aShortCatchUpOnlyNeedsTheDividerUntilItScrollsAway() async throws {
        let store = try await Self.storeReadUpTo("$m298")
        let window = TimelineWindow(store: store, screenReader: SwitchedScreenReader(running: false))
        window.window.setContentSize(CGSize(width: 830, height: 550))
        let timeline = window.timeline
        let model = window.model(of: Self.room, anchor: .readPosition)
        timeline.show(model, history: window.pagination)
        _ = await window.settle(model)
        window.layout()
        #expect(timeline.isPinnedToLiveEdge && !timeline.readMarkerLabel.isHidden)
        #expect(timeline.unreadBar.isHidden)
        let top = timeline.scrollView.contentView.documentVisibleRect.minY
        timeline.scroll(toY: top - 420)
        timeline.viewportChanged()
        #expect(!timeline.unreadBar.isHidden && timeline.readMarkerLabel.isHidden)
        timeline.unreadBar.jump.performClick(nil)
        #expect(timeline.unreadBar.isHidden && !timeline.readMarkerLabel.isHidden)
        #expect(model.anythingUnread)
        window.close()
        await store.release()
    }

    /// If removing the bar would expose the first unread message, moving its
    /// count to the tabs would immediately move it back on the next layout.
    @Test func aMessageJustBehindTheBannerDoesNotToggleTheHeaderOnEveryLayout() async throws {
        let store = try await Self.storeReadUpTo("$m10")
        let window = TimelineWindow(store: store, screenReader: SwitchedScreenReader(running: false))
        let timeline = window.timeline
        let model = window.model(of: Self.room, anchor: .readPosition)
        timeline.show(model, history: window.pagination)
        _ = await window.settle(model)
        window.layout()
        let marker = try #require(timeline.index(of: .readMarker))
        let bottom = timeline.table.rect(ofRow: marker + 1).maxY
        let header = ConversationHeaderView()
        header.show(ConversationHeaderViewTests.room(Self.room.rawValue))
        timeline.scroll(toY: bottom + 8)
        timeline.jumpTracker = JumpPillTracker()
        timeline.conversationHeader = header
        timeline.updateAbovePills()
        let stays = !timeline.unreadBar.isHidden
        // Don't drive a failing layout into AppKit's display-cycle limit.
        if stays {
            timeline.scroll(toY: bottom + 90)
            window.layout()
            #expect(timeline.unreadBar.isHidden && timeline.unreadAbovePillCount != nil)
        }
        timeline.conversationHeader = nil
        window.close()
        await store.release()
        #expect(stays)
    }

    /// The screen reader keeps both actions even for a short tail.
    @Test func theScreenReaderKeepsMarkAsReadAvailableAtTheLiveEnd() async throws {
        let store = try await Self.storeReadUpTo("$m298")
        let window = TimelineWindow(store: store)
        let timeline = window.timeline
        let model = window.model(of: Self.room, anchor: .readPosition)
        timeline.show(model, history: window.pagination)
        _ = await window.settle(model)
        window.layout()
        #expect(timeline.isPinnedToLiveEdge && !timeline.unreadBar.isHidden)
        #expect(!timeline.unreadBar.frame.intersects(timeline.scrollView.frame))
        #expect(!timeline.unreadBar.markRead.isHiddenOrHasHiddenAncestor)
        #expect(!timeline.readMarkerLabel.isHidden)
        window.close()
        await store.release()
    }

    /// Measure the position on screen even when the scroll view gains space.
    static func top(of id: TimelineRowID, in timeline: TimelineViewController) -> Double? {
        guard let index = timeline.index(of: id) else { return nil }
        let rect = timeline.table.convert(timeline.table.rect(ofRow: index), to: timeline.view)
        return Double(timeline.view.isFlipped ? rect.minY : timeline.view.bounds.maxY - rect.maxY)
    }

    /// A partial receipt keeps the action. A complete one retires it without moving the reading position.
    @Test func theDividerStaysButMarkAsReadGoesAwayWhenCaughtUp() async throws {
        let store = try await Self.storeReadUpTo("$m10")
        let window = TimelineWindow(store: store)
        window.publisher.windowChanged(.keyAndVisible)
        let model = window.model(of: Self.room, anchor: .readPosition)
        window.timeline.show(model, history: window.pagination)
        _ = await window.settle(model)
        let recorder = BarRecorder(window.timeline)
        window.timeline.onApplied = { recorder.record() }
        let words = window.timeline.unreadBar.words.stringValue
        let first = TimelineRowID.item(.event(try EventId("$m11")))
        let firstBefore = Self.top(of: first, in: window.timeline)

        let readsBefore = model.windowReads
        try await store.receipt(Self.room, from: StartCase.me, at: "$m20")
        var counted = try await Self.mainCount(store)
        for _ in 0..<50 where counted != 280 {
            _ = await window.settle(model)
            counted = try await Self.mainCount(store)
        }
        _ = await window.settle(model)
        let partlyCounted = counted
        let partial = window.timeline.unreadBar.isHidden ? nil : window.timeline.unreadBar.words.stringValue
        try await store.receipt(Self.room, from: StartCase.me, at: "$m300")
        for _ in 0..<50 where counted != 0 {
            _ = await window.settle(model)
            counted = try await Self.mainCount(store)
        }
        _ = await window.settle(model)
        let readAfterReceipts = model.windowReads > readsBefore
        let updates = recorder.updates
        let lineAfterAll = window.timeline.displayed.firstIndex { $0.content == .readMarker }.map { window.timeline.displayed[$0 + 1].id }
        let wordsAfterAll = window.timeline.unreadBar.isHidden ? nil : window.timeline.unreadBar.words.stringValue
        let firstAfter = Self.top(of: first, in: window.timeline)
        window.timeline.table.cancelOperation(nil)
        _ = await window.settle(model)
        let lineAfterMark = window.timeline.displayed.contains { $0.content == .readMarker }
        let barAfterMark = !window.timeline.unreadBar.isHidden && window.timeline.unreadBar.isDescendant(of: window.timeline.view)
        let marked = window.actions.markedRead
        let again = window.model(of: Self.room, anchor: .readPosition)
        window.timeline.show(again, history: window.pagination)
        _ = await window.settle(again)
        let lineOnReturn = window.timeline.displayed.contains { $0.content == .readMarker }
        let barOnReturn = !window.timeline.unreadBar.isHidden && window.timeline.unreadBar.isDescendant(of: window.timeline.view)
        window.close()
        await store.release()

        #expect(partlyCounted == 280 && counted == 0)
        #expect(readAfterReceipts)
        #expect(partial == words)
        #expect(updates.allSatisfy { $0.lineOffset != nil }, "\(updates)")
        #expect(lineAfterAll == first)
        #expect(wordsAfterAll == nil)
        #expect(firstBefore != nil)
        #expect(firstAfter.map { after in firstBefore.map { abs(after - $0) < 1 } ?? false } == true, "the window moved: \(String(describing: firstBefore)) to \(String(describing: firstAfter))")
        #expect(!lineAfterMark && !barAfterMark && marked.isEmpty, "\(marked)")
        #expect(!lineOnReturn && !barOnReturn)
    }

    /// A repeated sender's header can merge into the preceding run. Track the
    /// actual words rather than the edge of the row that used to include it.
    @Test func markAsReadTakesTheBarAndTheLineAwayAtOnce() async throws {
        let store = try await Self.storeReadUpTo("$m10")
        let window = TimelineWindow(store: store)
        window.publisher.windowChanged(.keyAndVisible)
        let model = window.model(of: Self.room, anchor: .readPosition)
        window.timeline.show(model, history: window.pagination)
        _ = await window.settle(model)
        let first = TimelineRowID.item(.event(try EventId("$m11")))
        func bodyTop() throws -> CGFloat {
            let index = try #require(window.timeline.index(of: first))
            let row = try #require(window.rowViews()[index])
            let text = try #require(row.textFrames.last)
            return row.convert(text, to: window.timeline.view).minY
        }
        let before = try bodyTop()
        let recorder = BarRecorder(window.timeline)
        window.timeline.onApplied = { recorder.record() }

        window.timeline.unreadBar.markRead.performClick(nil)
        _ = await window.settle(model)
        let after = try bodyTop()
        let marked = window.actions.markedRead
        let updates = recorder.updates
        window.close()
        await store.release()

        #expect(marked == [model.key])
        #expect(updates.count == 1, "\(updates)")
        #expect(updates.allSatisfy { $0.words == nil && $0.lineOffset == nil }, "\(updates)")
        #expect(abs(after - before) <= Self.lineHeight)
    }

    /// Escape in the transcript with no message chosen marks the conversation read while it has unread messages, as
    /// Mark as Read does; with a message chosen it lets go of the message and marks nothing; with nothing unread it marks
    /// nothing.
    @Test func escapeMarksTheConversationReadOnlyWhenSomethingIsUnreadAndNoMessageIsChosen() async throws {
        let unread = try await Self.storeReadUpTo("$m10")
        let read = try await Self.storeReadUpTo("$m300")
        var marked: [String: Int] = [:]
        var beeped: [String: Int] = [:]

        for (name, store, chosen) in [("unread", unread, false), ("chosen", unread, true), ("read", read, false)] {
            let window = TimelineWindow(store: store)
            let model = window.model(of: Self.room, anchor: .readPosition)
            window.timeline.show(model, history: window.pagination)
            _ = await window.settle(model)
            if chosen {
                window.timeline.table.selectRowIndexes(IndexSet(integer: window.timeline.displayed.count - 1), byExtendingSelection: false)
            }
            let escape = try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.window.windowNumber, context: nil,
                    characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
            let (_, beeps) = AppKitBeeps.expecting { window.timeline.table.keyDown(with: escape) }
            marked[name] = window.actions.markedRead.count
            beeped[name] = beeps.count
            window.close()
        }
        await unread.release()
        await read.release()

        #expect(marked == ["unread": 1, "chosen": 0, "read": 0])
        #expect(beeped["unread"] == 0 && beeped["chosen"] == 0, "\(beeped)")
    }

    /// Mark as Read sends a receipt other people may see: the click that only brings an inactive window forward does
    /// not press it (`FirstClick.swift`).
    @Test func markAsReadRefusesTheClickThatBringsTheWindowForward() {
        let bar = UnreadSinceBar()

        let takes = bar.markRead.acceptsFirstMouse(for: nil)

        #expect(!takes)
    }

    /// The bar's words: the count, "+" after a count that stopped at its cap, and the time alone when the first unread
    /// message was sent today, else with its date.
    @Test(arguments: [
        WordsCase(count: 1, atLeast: false, sentToday: true, expected: { "1 new message since \(isolated($0.time(of: $1)))" }),
        WordsCase(count: 20, atLeast: false, sentToday: true, expected: { "20 new messages since \(isolated($0.time(of: $1)))" }),
        WordsCase(count: 20, atLeast: false, sentToday: false, expected: { "20 new messages since \(isolated($0.moment(of: $1, inTheYearOf: nil)))" }),
        WordsCase(count: 1_000, atLeast: true, sentToday: true, expected: { "1000+ new messages since \(isolated($0.time(of: $1)))" }),
    ])
    func theBarsWordsSayTheCountAndTheTime(_ input: WordsCase) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? calendar.timeZone
        let formatter = TimeFormatter(calendar: calendar, locale: Locale(identifier: "en_US_POSIX"))
        let today = input.sentToday ? try formatter.dayStamp(of: Self.firstSent) : nil

        let words = UnreadSinceBar.words(UnreadSince(count: input.count, atLeast: input.atLeast, firstSent: Self.firstSent), formatter: formatter, today: today)

        #expect(words == input.expected(formatter, Self.firstSent))
    }

    /// What the window holds of where unread starts: the first answer is held while the person reads, even once nothing
    /// is unread; Mark as Read shows nothing until the store counts nothing, and a window holding nothing is then caught
    /// up, showing nothing for what arrives after.
    @Test func theHoldKeepsTheFirstAnswerWhileThePersonReads() {
        let early = UnreadSince(count: 20, atLeast: false, firstSent: ServerInstant(milliseconds: 1))
        let late = UnreadSince(count: 5, atLeast: false, firstSent: ServerInstant(milliseconds: 2))
        let first = UnreadStartPosition.event(OrderKey(major: 10), early)
        let moved = UnreadStartPosition.event(OrderKey(major: 25), late)
        let held = UnreadHold.held(OrderKey(major: 10), early)

        let starts = [
            UnreadHold.live.start(live: moved), held.start(live: moved), held.start(live: .nothingUnread), UnreadHold.dismissed.start(live: moved),
            UnreadHold.caughtUp.start(live: moved),
        ]
        let nexts = [
            UnreadHold.live.next(shown: first, anythingUnread: true), held.next(shown: first, anythingUnread: true),
            held.next(shown: .nothingUnread, anythingUnread: false), UnreadHold.dismissed.next(shown: .nothingUnread, anythingUnread: true),
            UnreadHold.dismissed.next(shown: .nothingUnread, anythingUnread: false), UnreadHold.live.next(shown: .nothingUnread, anythingUnread: false),
            UnreadHold.caughtUp.next(shown: .nothingUnread, anythingUnread: true),
        ]

        #expect(starts == [moved, first, first, .nothingUnread, .nothingUnread])
        #expect(nexts == [held, nil, nil, nil, .caughtUp, .caughtUp, nil])
    }

    /// While the window is away every read shows the store's answer and holds it, so a message read elsewhere never stays
    /// under the line; the first read once the person may read the window again does too, and from then on the hold keeps
    /// that answer while more is read. A window the person kept reading keeps its first answer throughout.
    @Test func theHoldFollowsTheStoreWhileTheWindowIsAway() {
        let early = UnreadSince(count: 20, atLeast: false, firstSent: ServerInstant(milliseconds: 1))
        let late = UnreadSince(count: 5, atLeast: false, firstSent: ServerInstant(milliseconds: 2))
        let later = UnreadSince(count: 2, atLeast: false, firstSent: ServerInstant(milliseconds: 3))
        let first = UnreadStartPosition.event(OrderKey(major: 10), early)
        let moved = UnreadStartPosition.event(OrderKey(major: 25), late)
        let movedAgain = UnreadStartPosition.event(OrderKey(major: 28), later)
        let away = UnreadHoldBox()
        let reading = UnreadHoldBox()

        let beforeAway = away.take(live: first, opensAtReadPosition: false).shown
        away.away()
        let shownAway = [beforeAway, away.take(live: moved, opensAtReadPosition: false).shown]
        let askedOnReturn = [away.returned(), reading.returned()]
        let shownBack = [away.take(live: movedAgain, opensAtReadPosition: false).shown, away.take(live: first, opensAtReadPosition: false).shown]
        let shownReading = [first, moved, movedAgain].map { reading.take(live: $0, opensAtReadPosition: false).shown }

        #expect(shownAway == [first, moved])
        #expect(askedOnReturn == [true, false])
        #expect(shownBack == [movedAgain, movedAgain])
        #expect(shownReading == [first, first, first])
        let caughtUp = reading.take(live: .nothingUnread, opensAtReadPosition: false)
        let nextArrival = reading.take(live: movedAgain, opensAtReadPosition: false)
        #expect(caughtUp.shown == first && nextArrival.shown == first)
        #expect(caughtUp.active == .nothingUnread && nextArrival.active == .nothingUnread)
        reading.release()
        #expect(reading.take(live: moved, opensAtReadPosition: false).active == moved)
    }

    /// A message arriving while the person reads a window that showed nothing unread gets no line and no bar, as Slack's
    /// open channel takes it in, so the line never comes and goes with the window's own receipt; once the window was away,
    /// what arrived shows on return.
    @Test func aMessageArrivingInACaughtUpWindowGetsNoLine() {
        let since = UnreadSince(count: 1, atLeast: false, firstSent: ServerInstant(milliseconds: 1))
        let arrived = UnreadStartPosition.event(OrderKey(major: 30), since)
        let box = UnreadHoldBox()

        let opened = box.take(live: .nothingUnread, opensAtReadPosition: false).shown
        let whileReading = box.take(live: arrived, opensAtReadPosition: false).shown
        let afterReceipt = box.take(live: .nothingUnread, opensAtReadPosition: false).shown
        box.away()
        let whileAway = box.take(live: arrived, opensAtReadPosition: false).shown
        let asked = box.returned()
        let back = box.take(live: arrived, opensAtReadPosition: false).shown

        #expect([opened, whileReading, afterReceipt] == [.nothingUnread, .nothingUnread, .nothingUnread])
        #expect(whileAway == arrived && asked && back == arrived)
    }

    /// The main count the sidebar shows for the conversation.
    static func mainCount(_ store: ListsStore) async throws -> Int {
        try await store.readers.read { snapshot throws(StoreFailure) in
            switch try UnreadRead.counts(of: Self.room, account: StartCase.me, in: snapshot) {
            case .counted(let counts): counts.main.unread.value
            case .notCounted: -1
            }
        }.value
    }

    /// A store with Alice's 300 messages, read up to `event`.
    static func storeReadUpTo(_ event: String) async throws -> ListsStore {
        let store = try await ListsStore.make()
        try await store.join(room, name: "Bar", members: [ListsStore.alice])
        _ = try await store.sync(messages)
        try await store.receipt(room, from: StartCase.me, at: event)
        return store
    }
}

/// `text` as the generated strings set an argument into a sentence: between the first-strong and pop isolates, so a
/// right-to-left name or time never reorders the words around it.
func isolated(_ text: String) -> String {
    "\u{2068}\(text)\u{2069}"
}

/// One case of the bar's words.
struct WordsCase: Sendable, CustomStringConvertible {
    let count: Int
    /// Whether it stopped at its cap.
    let atLeast: Bool
    /// Whether the first unread message was sent today.
    let sentToday: Bool
    /// The words expected, by the formatter and the time sent.
    let expected: @Sendable (TimeFormatter, ServerInstant) -> String

    /// Its facts.
    var description: String {
        "\(count)\(atLeast ? "+" : "") sent \(sentToday ? "today" : "another day")"
    }
}

/// Records, at every update the transcript applies, what the bar says and where the New line rests.
@MainActor
final class BarRecorder {
    /// The transcript.
    let timeline: TimelineViewController
    /// Every update, in order.
    private(set) var updates: [BarUpdate] = []

    init(_ timeline: TimelineViewController) {
        self.timeline = timeline
    }

    /// Where the New line rests under the bar.
    var rest: CGFloat {
        barBottom + 12
    }

    /// How far under the top of the list the bar's bottom lies.
    var barBottom: CGFloat {
        NewMessagesCapsule.gapBelowHeader + UnreadSinceBar.height
    }

    /// Records the update just applied.
    func record() {
        let line = timeline.displayed.first { $0.content == .readMarker }?.id
        let bar = timeline.unreadBar
        updates.append(
            BarUpdate(
                words: bar.isHidden || !bar.isDescendant(of: timeline.view) ? nil : bar.words.stringValue, lineOffset: line.flatMap { UnreadSinceBarTests.top(of: $0, in: timeline) },
                unreadPill: timeline.unreadAbovePillCount != nil))
    }
}

/// What one update showed.
struct BarUpdate: CustomStringConvertible {
    /// The bar's words, nil while it is not shown.
    let words: String?
    /// How far the New line's top lay below the list's top, nil without a line.
    let lineOffset: Double?
    /// Whether the unread-above pill showed.
    let unreadPill: Bool

    /// One line.
    var description: String {
        "bar \(words ?? "none"), line at \(lineOffset.map { String($0) } ?? "none"), pill \(unreadPill)"
    }
}
