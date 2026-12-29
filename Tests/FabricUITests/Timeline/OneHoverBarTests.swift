import AppKit
import FabricComponents
import FabricCore
import FabricE2EE
@testable import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

@testable import FabricUI

/// One hover bar for every message (the owner's report of 2026-11-24: "Some messages get the correct hover thing.
/// Others get a smaller one ... with just the three dots"): every message of one kind and the same rights shows the same
/// cells, in the same order, at the same trailing edge, in the first frame in which the bar shows. Before, the bar shrank
/// to More alone and moved to the side that was clear wherever the whole bar would cover text of a nearby row, or hid;
/// and a message of the account's still shown as its echo offered More alone.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct OneHoverBarTests {
    /// The conversation every test of the suite opens.
    static let room = try! RoomId("!one-bar:example.org")
    /// A sentence long enough to run under the bar's place at the narrow width.
    static let long = "The agenda for the spacing review covers the header, the sidebar rows, the composer and every card in the window"

    /// The seeded room: Alice's first message and a long continuation, Bob's reply to her first and his edited
    /// continuation, two of the account's messages (the second with Bob's reaction), and Alice's message that roots a
    /// thread, under the room's rules read with everyone at level 0 sending.
    static func seeded() async throws -> ListsStore {
        let store = try await ListsStore.make()
        try await store.join(room, name: "One bar", members: [ListsStore.alice, ListsStore.bob])
        let at = { (index: Int64) in 1_700_000_000_000 + index * 30_000 }
        let text = { (body: String) in #"{"msgtype":"m.text","body":"\#(body)"}"# }
        try await store.sync(
            [
                ListsMessage("$a1", in: room, from: ListsStore.alice, body: "first of a run", at: at(1)),
                ListsMessage("$a2", in: room, from: ListsStore.alice, body: long, at: at(2)),
                ListsMessage(
                    "$b1", in: room, from: ListsStore.bob, type: "m.room.message",
                    content: #"{"msgtype":"m.text","body":"a reply","m.relates_to":{"m.in_reply_to":{"event_id":"$a1"}}}"#, at: at(3)),
                ListsMessage("$b2", in: room, from: ListsStore.bob, type: "m.room.message", content: text("before the edit"), at: at(4)),
                ListsMessage(
                    "$b2edit", in: room, from: ListsStore.bob, type: "m.room.message",
                    content: #"{"msgtype":"m.text","body":"* edited","m.new_content":{"msgtype":"m.text","body":"edited"},"m.relates_to":{"rel_type":"m.replace","event_id":"$b2"}}"#,
                    at: at(5)),
                ListsMessage("$m1", in: room, from: ListsStore.me, body: "mine", at: at(6)),
                ListsMessage("$m2", in: room, from: ListsStore.me, body: long, at: at(7)),
                ListsMessage(
                    "$r1", in: room, from: ListsStore.bob, type: "m.reaction",
                    content: #"{"m.relates_to":{"rel_type":"m.annotation","event_id":"$m2","key":"👍"}}"#, at: at(8)),
                ListsMessage("$a3", in: room, from: ListsStore.alice, body: "a thread's root", at: at(9)),
                ListsMessage(
                    "$t1", in: room, from: ListsStore.bob, type: "m.room.message",
                    content: #"{"msgtype":"m.text","body":"in thread","m.relates_to":{"rel_type":"m.thread","event_id":"$a3","is_falling_back":true,"m.in_reply_to":{"event_id":"$a3"}}}"#,
                    at: at(10)),
            ],
            state: [
                ListsMessage(
                    "$levels", in: room, from: ListsStore.alice, type: "m.room.power_levels",
                    content: #"{"users":{"@alice:example.org":100},"users_default":0,"events_default":0,"state_default":50,"redact":50}"#,
                    at: at(0), stateKey: "")
            ])
        return store
    }

    /// With one-click reactions on, at the narrow width, where the long sentences run under the bar's place, and at the
    /// window's own width, the pointer rests on each message in turn: every one shows the whole bar (three recent emoji,
    /// Add Reaction, Reply in Thread, Forward, Reply, More), in that order, with the same width at the same trailing
    /// edge, in the frame in which it shows.
    @Test(arguments: [CGFloat(456), CGFloat(800)])
    func everyMessageShowsTheSameBarAtTheSameEdge(width: CGFloat) async throws {
        let store = try await Self.seeded()
        let window = TimelineWindow(store: store, manualMotion: true)
        window.timeline.environment.reactions.oneClick = true
        window.window.setContentSize(NSSize(width: width, height: TimelineWindow.size.height))
        _ = await window.show(Self.room)
        await window.run { HoverBarCells.sendPermission(window.timeline.rowContext) == .allowed }
        window.layout()
        let timeline = window.timeline
        let events = try ["$a1", "$a2", "$b1", "$b2", "$m1", "$m2", "$a3"].map { TimelineRowID.item(.event(try EventId($0))) }
        let pointer = PointerPath(window: window.window)
        let edge = timeline.view.convert(timeline.view.bounds, to: nil).maxX - FabricMetric.hoverBarInset
        let expected = Array(timeline.environment.reactions.list.prefix(3)).map { TimelineHoverBar.Cell.emoji($0) }
            + [.addReaction, .replyInThread, .forward, .reply, .more]

        var shown: [(id: TimelineRowID, cells: [TimelineHoverBar.Cell], disabled: Int, hidden: Bool, frame: CGRect)] = []
        for id in events {
            guard let row = window.rowViews().values.first(where: { $0.item?.id == id }) else {
                continue
            }
            let frame = row.convert(row.bounds, to: nil)
            pointer.move(to: CGPoint(x: frame.minX + 80, y: frame.midY))
            let bar = timeline.hoverBar
            shown.append((id, bar.cells, bar.disabled.count, bar.isHidden, bar.convert(bar.bounds, to: nil)))
        }
        window.close()
        await store.release()

        #expect(shown.count == events.count, "every message is on screen: \(shown.map(\.id))")
        for entry in shown {
            #expect(!entry.hidden, "\(entry.id): no bar")
            #expect(entry.cells == expected, "\(entry.id): \(entry.cells)")
            #expect(entry.disabled == 0, "\(entry.id): \(entry.disabled) disabled")
            #expect(abs(entry.frame.maxX - edge) < 0.5, "\(entry.id): bar \(entry.frame), trailing edge \(edge)")
            #expect(entry.frame.width == TimelineHoverBar.width(of: expected), "\(entry.id): \(entry.frame)")
        }
    }

    @Test(arguments: [1, 2])
    func aDenseConversationKeepsTheActionsReadableAndReachable(note: Int) async throws {
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Proofs", members: [ListsStore.alice])
        let lines = [
            "Can we keep one printed copy at reception for the evening shift?",
            "Please check the online edition before we archive the marked-up copies.",
            "The photographer has sent permission for online use. Please update the credits.",
        ]
        try await store.sync(lines.enumerated().map { index, body in
            ListsMessage("$note\(index)", in: Self.room, from: ListsStore.alice, body: body, at: 1_700_000_000_000 + Int64(index) * 1_000)
        })
        let window = TimelineWindow(store: store, manualMotion: true)
        window.window.setContentSize(NSSize(width: 594, height: 340))
        _ = await window.show(Self.room)
        await window.run { HoverBarCells.sendPermission(window.timeline.rowContext) == .allowed }
        let id = TimelineRowID.item(.event(try EventId("$note\(note)")))
        let row = try #require(window.rowViews().values.first { $0.item?.id == id })
        let point = row.convert(CGPoint(x: 120, y: row.bounds.midY), to: nil)
        let path = PointerPath(window: window.window)
        path.move(to: point)
        window.layout()
        let bar = window.timeline.hoverBar
        #expect(!bar.isHidden && bar.cells.count >= 5)
        for view in window.rowViews().values {
            let local = view.convert(bar.bounds, from: bar)
            #expect(!view.overlayObstacles(in: local).contains { $0.intersects(local) })
        }
        let reply = try #require(bar.button(for: .reply))
        let target = reply.convert(CGPoint(x: reply.bounds.midX, y: reply.bounds.midY), to: nil)
        for step in 1...12 {
            let progress = CGFloat(step) / 12
            path.move(to: CGPoint(x: point.x + (target.x - point.x) * progress, y: point.y + (target.y - point.y) * progress))
        }
        _ = path.press(at: target)
        #expect(window.actions.performed.last == PerformedAction(action: .reply, row: id))
        window.close()
        await store.release()
    }

    /// One-click reactions start off, as Slack ships them: the hovered message's bar is Add Reaction, Reply in Thread,
    /// Forward, Reply and More, with no separator, while the first, second and third reaction shortcuts still find the
    /// recent emoji. Turned on, the bar draws the three before Add Reaction.
    @Test func oneClickReactionsAreOffUntilTurnedOn() async throws {
        let store = try await Self.seeded()
        let window = TimelineWindow(store: store, manualMotion: true)
        _ = await window.show(Self.room)
        await window.run { HoverBarCells.sendPermission(window.timeline.rowContext) == .allowed }
        window.layout()
        let timeline = window.timeline
        let reactions = timeline.environment.reactions
        let pointer = PointerPath(window: window.window)
        let id = TimelineRowID.item(.event(try EventId("$a1")))
        let row = try #require(window.rowViews().values.first { $0.item?.id == id })
        let frame = row.convert(row.bounds, to: nil)
        let next = TimelineRowID.item(.event(try EventId("$a2")))
        let other = try #require(window.rowViews().values.first { $0.item?.id == next }.map { $0.convert($0.bounds, to: nil) })
        let item = try #require(row.item)
        let actions: [TimelineHoverBar.Cell] = [.addReaction, .replyInThread, .forward, .reply, .more]

        pointer.move(to: CGPoint(x: frame.minX + 80, y: frame.midY))
        let offCells = timeline.hoverBar.cells
        let shortcutEmoji = HoverBarCells.cells(for: item, context: timeline.rowContext, recents: reactions.list).cells.filter { !actions.contains($0) }
        reactions.oneClick = true
        pointer.move(to: CGPoint(x: frame.minX + 80, y: other.midY))
        pointer.move(to: CGPoint(x: frame.minX + 80, y: frame.midY))
        let onCells = timeline.hoverBar.cells
        window.close()
        await store.release()

        #expect(offCells == actions, "\(offCells)")
        #expect(TimelineHoverBar.separatorPositions(of: offCells).isEmpty)
        #expect(shortcutEmoji == Array(reactions.list.prefix(3)).map { .emoji($0) }, "\(shortcutEmoji)")
        #expect(onCells == Array(reactions.list.prefix(3)).map { .emoji($0) } + actions, "\(onCells)")
    }

    /// A table of message kinds and states with the room's rules not read yet: Alice's message, the account's own,
    /// edited, encrypted and verified, and the account's message while it is queued, sending and sent and still shown as
    /// its echo, all get the same cells in the same order; in a thread's view Reply in Thread is left out and nothing
    /// else changes; a picture's echo leaves out Forward…, as the stored picture does. Before, every echo got More alone.
    @Test func everyKindAndStateGetsTheCellsOfItsRights() throws {
        let context = MessageActionsTests.context()
        let inThread = MessageActionsTests.context(thread: .thread(root: MessageActionsTests.root))
        let header = { (event: String, authorship: FabricPresentation.Authorship, edit: EditMark, authenticity: AuthenticityMark) throws -> TimelineItem in
            var header = EventHeader(
                event: try EventId(event), sender: try UserId("@alice:example.org"), senderLabel: .named(UserText("Alice")),
                authorship: authorship, timestamp: ServerInstant(milliseconds: 1_700_000_000_000), time: "09:00", edit: edit, reactions: [],
                thread: .none, authenticity: authenticity)
            header.rooting = .mayRoot
            return MessageActionsTests.row(header)
        }
        let others = try header("$others:example.org", .others, .unedited, .notEncrypted)
        let own = try header("$own:example.org", .own, .unedited, .notEncrypted)
        let edited = try header("$edited:example.org", .others, .edited, .notEncrypted)
        let encrypted = try header("$sealed:example.org", .others, .unedited, .decrypted(.verified))
        let sentAs = try EventId("$sent:example.org")
        let echo = { (name: String, phase: OutgoingPhase, kind: OutgoingKind) throws -> TimelineItem in
            let transaction = try TransactionId(name)
            return TimelineItem(
                id: .item(.outgoing(transaction)),
                content: .outgoing(OutgoingEchoItem(transaction: transaction, kind: kind, body: UserText("Hi"), phase: phase, queue: .waiting)))
        }
        let recents = ["🎉", "👀", "✅"]
        let full: [TimelineHoverBar.Cell] = recents.map { .emoji($0) } + [.addReaction, .replyInThread, .forward, .reply, .more]
        let allButMore = Set(full.dropLast())

        let main = try [
            ("others", others), ("own", own), ("edited", edited), ("encrypted", encrypted), ("queued echo", echo("t-queued", .queued, .message)),
            ("sending echo", echo("t-sending", .sending, .message)), ("sent echo", echo("t-sent", .sent(sentAs), .message)),
        ].map { ($0.0, HoverBarCells.cells(for: $0.1, context: context, recents: recents).cells) }
        let thread = HoverBarCells.cells(for: others, context: inThread, recents: recents).cells
        let picture = HoverBarCells.cells(for: try echo("t-picture", .sending, .media), context: context, recents: recents).cells
        let sentEcho = HoverBarCells.cells(for: try echo("t-sent", .sent(sentAs), .message), context: context, recents: recents)

        for (name, cells) in main {
            #expect(cells == full, "\(name): \(cells)")
        }
        #expect(thread == [.addReaction, .forward, .reply, .more])
        #expect(picture == full.filter { $0 != .forward })
        #expect(sentEcho.disabled == allButMore, "an echo's row names no event: \(sentEcho.disabled)")
    }
}
