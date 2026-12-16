import AppKit
import FabricComponents
import FabricCore
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricTestViews
import Foundation
import Testing

@testable import FabricPresentation
@testable import FabricUI

/// Everyone who reacted (owner report R3 of 2026-11-17; DESIGN.md C49, C66): a pill names three people and then "and N
/// others"; the message menu's View reactions (and the same action for VoiceOver) opens the list of every reaction with
/// every person, the account said as "You", in the pills' order, the earliest first; the list scrolls past 420 pt and
/// every row is a VoiceOver element. Opening it sends nothing.
///
/// The list is opened as the menu opens it, `perform(.viewReactions)` on the real timeline of a store; the popover is
/// replaced by a recorder, so nothing reaches the screen.
///
/// Breakage (develop 335752b4db, before the fix): no menu item, no action and no list existed; the others behind "and 3
/// others" could not be found anywhere.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ReactionsListTests {
    /// A reactor with a known photo draws it on the first render and takes a later decode on the same view.
    @Test func aReactorsKeptPhotoDrawsAndUpdatesInPlace() throws {
        // Arrange
        let uri = try MxcUri("mxc://example.org/tern")
        let user = try UserId("@tern:example.org")
        let image = try RoomListAvatarTests.image()
        let lateImage = try RoomListAvatarTests.image()
        let source = SearchPersonPhotoTests.LateAvatars()
        source.kept[uri] = image
        let person = ReactionListPerson(user: user, label: .named(UserText("Tern")), isAccount: false, time: ServerInstant(milliseconds: 1), avatar: uri)
        let list = ReactionsListController(reactions: [], times: .current, avatars: source)

        // Act
        list.show(.groups([ReactionListGroup(key: "🎉", people: [person])]))
        let view = try #require(TestViews.descendants(AvatarView.self, of: list.view).first)
        let drawn = view.content
        source.deliver(lateImage)
        let updated = TestViews.descendants(AvatarView.self, of: list.view).first

        // Assert
        #expect(drawn == .photo(image))
        #expect(source.waiting.map(\.uri) == [uri])
        #expect(updated === view)
        #expect(view.content == .photo(lateImage))
    }

    /// The room.
    static let room = try! RoomId("!reactions-list:example.org")
    /// The people who reacted with 🎉 after the account, in order.
    static let others = ["carol", "dan", "erin", "frank", "grace"].map { try! UserId("@\($0):example.org") }

    /// Alice's message with 🎉 from the account and five others, then 🔥 from Bob; and Bob's message without reactions.
    static func events() -> [ListsMessage] {
        let base: Int64 = 1_700_000_100_000
        var events = [
            ListsMessage("$message", in: room, from: ListsStore.alice, body: "lunch at noon?", at: base),
            ListsMessage("$plain", in: room, from: ListsStore.bob, body: "no reactions here", at: base + 1_000),
        ]
        for (index, sender) in ([ListsStore.me] + others).enumerated() {
            events.append(Self.reaction("$party-\(index)", key: "🎉", from: sender, at: base + 10_000 + Int64(index) * 1_000))
        }
        events.append(Self.reaction("$fire", key: "🔥", from: ListsStore.bob, at: base + 20_000))
        return events
    }

    /// `sender`'s reaction with `key` to `$message`.
    static func reaction(_ id: String, key: String, from sender: UserId, at timestamp: Int64) -> ListsMessage {
        ListsMessage(
            id, in: room, from: sender, type: "m.reaction", content: #"{"m.relates_to":{"rel_type":"m.annotation","event_id":"$message","key":"\#(key)"}}"#,
            at: timestamp)
    }

    /// The menu offers View reactions on the message with reactions, after Add reaction, and not on the one without.
    @Test func theMessageMenuOffersViewReactionsWhereThereAreReactions() async throws {
        // Arrange
        let scene = try await Self.scene()

        // Act
        let reacted = scene.window.timeline.messageMenu(of: .item(.event(try EventId("$message"))))?.items.map(\.title) ?? []
        let plain = scene.window.timeline.messageMenu(of: .item(.event(try EventId("$plain"))))?.items.map(\.title) ?? []
        await Self.close(scene)

        // Assert
        let add = try #require(reacted.firstIndex(of: L10n.actionsMenuAddReaction()))
        #expect(reacted.indices.contains(add + 1) && reacted[add + 1] == L10n.messageMenuViewReactions(), "\(reacted)")
        #expect(!plain.contains(L10n.messageMenuViewReactions()), "\(plain)")
    }

    /// View reactions lists every reaction with every person who gave it: 🎉's six, the account first as "You", then the
    /// five others in the order they reacted, then 🔥's one, each header with its count; the list springs from the pills.
    @Test func viewReactionsListsEveryoneWhoReacted() async throws {
        // Arrange
        let scene = try await Self.scene()
        let presented = PresentedReactions()
        scene.window.timeline.presentReactions = presented.record
        let item = try #require(TimelineItem.row(.item(.event(try EventId("$message"))), in: scene.window.timeline.displayed))
        let row = try RowPointerTests.rowView("$message", in: scene.window)

        // Act
        scene.window.timeline.perform(.viewReactions, on: item)
        await Self.listRead(in: scene)
        let rows = presented.list?.rows ?? []
        let anchor = presented.anchor
        let strip = row.pills
        let rect = strip.reactionsRect
        let pills = strip.buttons.filter { $0 !== strip.addReactionPill }
        let targets = pills.map { strip.convert($0.bounds, from: $0) }
        let stripWidth = strip.bounds.width
        await Self.close(scene)

        // Assert
        #expect(Self.headers(in: rows) == ["🎉 6", "🔥 1"])
        #expect(Self.people(in: rows).map(\.user) == [ListsStore.me] + Self.others + [ListsStore.bob])
        #expect(Self.people(in: rows).first?.name == L10n.actionsReactorYou())
        #expect(anchor === row.pills, "the list springs from \(String(describing: anchor))")
        #expect(targets.count == 2)
        #expect(rect == targets.reduce(.null) { $0.union($1) })
        #expect(rect.width < stripWidth)
    }

    /// C-415: View reactions on a message scrolled out of view brings it into view first and the list springs from its
    /// pills, which the list fits beside inside the window; from the whole list it would have no room and never open.
    @Test func viewReactionsOnAMessageOutOfViewBringsItIntoView() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Reactions", members: [ListsStore.alice, ListsStore.bob])
        let later = (1...40).map { n in
            ListsMessage("$later-\(n)", in: Self.room, from: ListsStore.bob, body: "later note \(n)", at: 1_700_000_200_000 + Int64(n) * 1_000)
        }
        try await store.sync(Self.events() + later)
        let window = TimelineWindow(store: store)
        let model = await window.show(Self.room)
        await window.run { model.backward == .idle && window.scheduler.state == .paused }
        _ = MessageContextMenuTests.hostInTheMainWindowsField(window)
        window.layout()
        let presented = PresentedReactions()
        window.timeline.presentReactions = presented.record
        let item = try #require(TimelineItem.row(.item(.event(try EventId("$message"))), in: window.timeline.displayed))
        let index = try #require(window.timeline.displayed.firstIndex { $0.id == item.id })
        let hiddenBefore = !window.timeline.scrollView.contentView.documentVisibleRect.intersects(window.timeline.table.rect(ofRow: index))

        // Act
        window.timeline.perform(.viewReactions, on: item)
        let row = window.timeline.table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView
        let anchor = presented.anchor
        window.close()
        await store.release()

        // Assert
        #expect(hiddenBefore)
        #expect(row != nil && anchor === row?.pills, "the list springs from \(String(describing: anchor))")
    }

    /// VoiceOver reaches the same list without a pointer: each pill's View Reactions action opens it from the pills.
    @Test func aPillsAccessibilityActionOpensTheList() async throws {
        // Arrange
        let scene = try await Self.scene()
        let presented = PresentedReactions()
        scene.window.timeline.presentReactions = presented.record
        let row = try RowPointerTests.rowView("$message", in: scene.window)
        let pill = try #require(row.pills.pills.first)
        let action = try #require(pill.accessibilityCustomActions()?.first)

        // Act
        let answered = action.handler?() ?? false
        await Self.listRead(in: scene)
        let anchor = presented.anchor
        await Self.close(scene)

        // Assert
        #expect(action.name == L10n.actionViewReactions())
        #expect(answered)
        #expect(anchor === row.pills)
    }

    /// Opening the list sends nothing: the row's handler hears no action and no interaction.
    @Test func openingTheListSendsNothing() async throws {
        // Arrange
        let scene = try await Self.scene()
        let presented = PresentedReactions()
        scene.window.timeline.presentReactions = presented.record
        let item = try #require(TimelineItem.row(.item(.event(try EventId("$message"))), in: scene.window.timeline.displayed))
        let before = (scene.window.actions.performed, scene.window.actions.interactions.count)

        // Act
        scene.window.timeline.perform(.viewReactions, on: item)
        await Self.listRead(in: scene)
        let after = (scene.window.actions.performed, scene.window.actions.interactions.count)
        await Self.close(scene)

        // Assert
        #expect(after.0 == before.0, "\(after.0)")
        #expect(after.1 == before.1)
    }

    /// Thirty people make the list scroll: it stops growing at 420 pt and its rows run on below.
    @Test func aLongListScrollsPast420Points() {
        // Arrange
        let reaction = ReactionItem(key: "🎉", count: 30, own: .none)
        let list = ReactionsListController(reactions: [reaction], times: .current)
        let people = (0..<30).map { index in
            ReactionListPerson(
                user: try! UserId("@person\(index):example.org"), label: .named(UserText("Person \(index)")), isAccount: false,
                time: ServerInstant(milliseconds: 1_700_000_000_000 + Int64(index)))
        }

        // Act
        list.show(.groups([ReactionListGroup(key: "🎉", people: people)]))
        let documentHeight = list.view.subviews.compactMap { $0 as? NSScrollView }.first?.documentView?.frame.height ?? 0

        // Assert
        #expect(list.view.frame.height == ReactionsListController.maximumHeight)
        #expect(documentHeight > ReactionsListController.maximumHeight)
        #expect(Self.people(in: list.rows).count == 30)
    }

    /// Every row is a VoiceOver element that reads as it shows: a header its reaction and count, a person their name and
    /// when; the labels inside are not read twice.
    @Test func everyRowIsAVoiceOverElement() throws {
        // Arrange
        let reaction = ReactionItem(key: "🎉", count: 1, own: .reacted(try EventId("$own")))
        let list = ReactionsListController(reactions: [reaction], times: .current)
        let person = ReactionListPerson(user: ListsStore.me, label: .named(UserText("Me")), isAccount: true, time: ServerInstant(milliseconds: 1_700_000_000_000))

        // Act
        list.show(.groups([ReactionListGroup(key: "🎉", people: [person])]))
        let views = Self.rowViews(in: list.view)

        // Assert
        #expect(views.count == 2)
        #expect(views.allSatisfy { $0.isAccessibilityElement() })
        #expect(views.compactMap { $0.accessibilityLabel() } == list.rows.map(\.spoken))
        #expect(views.allSatisfy { $0.subviews.allSatisfy { !$0.isAccessibilityElement() } })
        #expect(views.last?.accessibilityLabel()?.hasPrefix(L10n.actionsReactorYou()) == true)
    }

    /// C-416: a person's row says when they reacted in the short form that fits: the time today, "Yesterday" the day
    /// before, never the year and date that cut the time off.
    @Test func reactionTimesAreShortAndRelative() throws {
        // Arrange
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let times = TimeFormatter(calendar: calendar, locale: Locale(identifier: "en_US"))
        let now = Date(timeIntervalSince1970: 1_700_049_600)
        let reaction = ReactionItem(key: "🎉", count: 2, own: .none)
        let list = ReactionsListController(reactions: [reaction], times: times, now: { now })
        let today = ReactionListPerson(
            user: try UserId("@tern:example.org"), label: .named(UserText("Tern")), isAccount: false, time: ServerInstant(milliseconds: 1_700_040_000_000))
        let yesterday = ReactionListPerson(
            user: try UserId("@wren:example.org"), label: .named(UserText("Wren")), isAccount: false, time: ServerInstant(milliseconds: 1_699_960_000_000))

        // Act
        list.show(.groups([ReactionListGroup(key: "🎉", people: [today, yesterday])]))
        let shown = list.rows.compactMap { row -> String? in if case .person(_, _, let time) = row { time } else { nil } }

        // Assert
        #expect(shown.count == 2)
        #expect(shown.first?.replacingOccurrences(of: "\u{202F}", with: " ") == "9:20 AM")
        #expect(shown.last == "Yesterday")
    }

    /// A pill names three people and then how many more: "and 2 others", in its card and its VoiceOver help.
    @Test func aPillNamesThreeAndThenHowManyOthers() {
        // Arrange
        let reaction = ReactionItem(
            key: "🎉", count: 5, own: .none,
            reactors: .named([WhoReactedTests.named("Ava Chen"), WhoReactedTests.named("Ben Ortiz"), WhoReactedTests.named("Cy Doe")]))

        // Act
        let gating = ReactionGating(adding: .allowed, takingBack: .allowed)
        let card = HoverCardContent.of(reaction, gating: gating, locale: Locale(identifier: "en_US"))
        let spoken = HoverCardContent.of(reaction, gating: gating, locale: Locale(identifier: "en_US"), spoken: true)

        // Assert
        #expect(WhoReactedTests.withoutIsolates(card.words) == "Ava Chen, Ben Ortiz, Cy Doe, and 2 others reacted with :tada:")
        #expect(WhoReactedTests.withoutIsolates(spoken.words) == "Ava Chen, Ben Ortiz, Cy Doe, and 2 others reacted with Party Popper")
    }

    /// The headers of `rows`, "key count".
    static func headers(in rows: [ReactionsListRow]) -> [String] {
        rows.compactMap { row in
            if case .header(let key, _, let count) = row { "\(key) \(count)" } else { nil }
        }
    }

    /// The people of `rows`, in order.
    static func people(in rows: [ReactionsListRow]) -> [(user: UserId, name: String)] {
        rows.compactMap { row in
            if case .person(let user, let name, _) = row { (user, name) } else { nil }
        }
    }

    /// Every row view under `view`.
    static func rowViews(in view: NSView) -> [CompactListRowView] {
        view.subviews.flatMap { subview -> [CompactListRowView] in
            if let row = subview as? CompactListRowView {
                return [row]
            }
            return rowViews(in: subview)
        }
    }

    /// Waits until the list is shown and its read of the store has landed: the main queue's turn an Accessibility action
    /// is answered in comes first (`TimelineMessageElement.afterAnswering`, a block on the main queue, which runs before
    /// this one), then the timeline's tracked tasks end. No frame is asked
    /// for by the read, so frames are not what is waited on.
    static func listRead(in scene: (store: ListsStore, window: TimelineWindow)) async {
        await withCheckedContinuation { (turn: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { turn.resume() }
        }
        await scene.window.timeline.tasks.untilRunning(atMost: 0)
    }

    /// The room's timeline in a window, every row laid out.
    static func scene() async throws -> (store: ListsStore, window: TimelineWindow) {
        let store = try await ListsStore.make()
        try await store.join(room, name: "Reactions", members: [ListsStore.alice, ListsStore.bob])
        try await store.sync(events())
        let window = TimelineWindow(store: store)
        let model = await window.show(room)
        await window.run { model.backward == .idle && window.scheduler.state == .paused }
        _ = MessageContextMenuTests.hostInTheMainWindowsField(window)
        window.layout()
        return (store, window)
    }

    /// Closes the window and releases the store.
    static func close(_ scene: (store: ListsStore, window: TimelineWindow)) async {
        scene.window.close()
        await scene.store.release()
    }
}

/// The reactions list the timeline would have shown, and the view it would have sprung from.
@MainActor
final class PresentedReactions {
    /// The list.
    private(set) var list: ReactionsListController?
    /// The view it springs from.
    private(set) weak var anchor: NSView?

    /// Records `list` shown from `anchor`, in place of the popover.
    func record(_ list: ReactionsListController, from anchor: NSView) {
        self.list = list
        self.anchor = anchor
    }
}
