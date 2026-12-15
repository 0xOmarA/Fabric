import AppKit
import FabricCore
import FabricJSON
import FabricPresentation
import FabricStore
import FabricTextLayout
import FabricTestScratchTesting
@testable import FabricSync
@testable import FabricUI
import FabricWork
import Foundation
import Synchronization
import Testing

/// A send changes the rows it is about and no other (owner 2026-11-17: "when I send a message the app flickers for
/// like a few frames each time"). A send passes through several moments, each of which reaches the list: its row
/// appears queued, goes to sending, the server answers with the event's ID, the event comes back through sync and takes
/// the row's place, a device query for a person of the conversation is applied with nothing changed, and the send
/// queue lets the item go. After every frame of every moment, every other row keeps its view and its configuration and
/// draws the same pixels where it now sits (`RowRedrawProbe`).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SendKeepsRowsTests {
    /// The room.
    nonisolated static let room = try! RoomId("!send:example.org")
    /// The instant the echo's clock reads: a minute after the last message, on its day.
    /// The instant the echo's clock reads in the thread card: a minute after the thread's last reply.
    nonisolated static let threadNow = ServerInstant(milliseconds: 1_700_000_200_000 + 30 * 1_000 + 60_000)
    nonisolated static let now = ServerInstant(milliseconds: 1_700_000_100_000 + 60 * 1_000 + 60_000)

    /// One moment of a send and what the other rows went through in it, frame by frame.
    struct Moment: CustomStringConvertible {
        /// The moment's name.
        let name: String
        /// The frames it took.
        let frames: Int
        /// What happened to the other rows, by frame.
        let findings: [String]
        /// For each frame that configured another row again, what the list did then (`ListMoment.cause`): which of its
        /// width, style, scroller style and counters moved, and which fields of each such row's item changed. It says
        /// why, and is never itself a finding.
        var causes: [String] = []

        var description: String {
            "\(name) (\(frames) frames): \(findings.isEmpty ? "nothing" : findings.joined(separator: "; "))"
                + (causes.isEmpty ? "" : " | why: " + causes.joined(separator: "; "))
        }
    }

    /// A send in the order a quick server gives it (the answer to the send, then the event through sync): one row for
    /// the message in every frame, the same view from queued to sent, its text drawn in every frame, and no other row
    /// remade, configured again or drawn differently.
    @Test func sendAnsweredFirstKeepsOneRowAndTouchesNoOtherRow() async throws {
        // Arrange
        let rig = try await SendRig.make()

        // Act
        let moments = try await rig.send(order: .answerFirst)
        await rig.close()

        // Assert
        Self.expectNothingElseTouched(moments, rig: rig)
    }

    /// The event comes back through sync, linked to the send's transaction, while the send queue's last read still has
    /// the message on its way: never the message twice, never the rows above moving up and back (owner 2026-11-17).
    @Test func sendWhoseEventReturnsFirstKeepsOneRowAndTouchesNoOtherRow() async throws {
        // Arrange
        let rig = try await SendRig.make()

        // Act
        let moments = try await rig.send(order: .eventFirst)
        await rig.close()

        // Assert
        Self.expectNothingElseTouched(moments, rig: rig)
    }

    /// The server's answer to the send is lost: the send fails once, Try Again sends it again under the same
    /// transaction, and only the event through sync tells the queue it went. One row, one view, throughout.
    @Test func sendWhoseAnswerIsLostAndIsTriedAgainKeepsOneRow() async throws {
        // Arrange
        let rig = try await SendRig.make()

        // Act
        let moments = try await rig.send(order: .answerLostThenTriedAgain)
        await rig.close()

        // Assert
        Self.expectNothingElseTouched(moments, rig: rig)
    }

    /// A server that leaves `transaction_id` off the event it syncs back (owner's company server unknown): the event
    /// arrives unlinked while the send is on its way, and the store links them only when the answer arrives. The send's
    /// row stands for the event until then: never the message twice, never its row made again.
    @Test func sendOnAServerWithoutTheTransactionHintKeepsOneRow() async throws {
        // Arrange
        let rig = try await SendRig.make()

        // Act
        let moments = try await rig.send(order: .serverWithoutTheTransactionHint)
        await rig.close()

        // Assert
        Self.expectNothingElseTouched(moments, rig: rig)
    }

    /// The sync commit that brings the event back also takes the item off the send queue: the queue's read finds it
    /// gone while the window's read of that commit is still running. The row stays, as sent, until the window shows the
    /// event under the same name; it never leaves the list for a frame.
    @Test func sendWhoseQueueReadLandsBeforeTheWindowsKeepsOneRow() async throws {
        // Arrange
        let rig = try await SendRig.make()

        // Act
        let moments = try await rig.send(order: .queueReadFirst)
        await rig.close()

        // Assert
        Self.expectNothingElseTouched(moments, rig: rig)
    }

    /// A reply sent in the thread card, as the main window's right card holds it, with the answer first and with the
    /// event first: the same list controller, the same rules (one row from queued to sent, the other replies untouched).
    @Test(arguments: [SendRig.Order.answerFirst, .eventFirst, .answerLostThenTriedAgain])
    func replyInTheThreadCardUpdatesTheDividerAndTouchesNoOtherReply(_ order: SendRig.Order) async throws {
        // Arrange
        let rig = try await SendRig.make(thread: true)

        // Act
        let moments = try await rig.send(order: order)
        let counts = rig.threadCounts
        await rig.close()

        // Assert
        Self.expectNothingElseTouched(moments, rig: rig)
        let sent = RowInteractionsLayout.repliesText(.exact(31))
        let failed = RowInteractionsLayout.repliesText(.exact(30))
        #expect(counts.first == failed)
        if case .answerLostThenTriedAgain = order {
            #expect(counts == [failed, sent, failed, sent], "displayed counts \(counts)")
        } else {
            #expect(counts == [failed, sent], "displayed counts \(counts)")
        }
    }

    /// Expects no moment of a send to have touched another row or the send's own row going wrong, and the probe to
    /// have compared drawn rows.
    static func expectNothingElseTouched(_ moments: [Moment], rig: SendRig) {
        let touched = moments.filter { !$0.findings.isEmpty }
        #expect(touched.isEmpty, "\(moments)")
        #expect(rig.comparedRows > 5, "the probe compared \(rig.comparedRows) drawn rows")
    }
}

/// A window over a long conversation and a send queue the test steps.
@MainActor
final class SendRig {
    /// In which order the server's answer and the synced event arrive.
    enum Order: CustomStringConvertible {
        /// The answer, then the event.
        case answerFirst
        /// The event, while the queue's last read still has the message on its way.
        case eventFirst
        /// No answer: the send fails, is tried again under the same transaction, and the event arrives.
        case answerLostThenTriedAgain
        /// The event's commit reconciles the item: the queue's read finds it gone while the window's read is held.
        case queueReadFirst
        /// A server that leaves `transaction_id` off the event it syncs back: the event arrives unlinked while the send is
        /// on its way, and the store links them only when the answer arrives.
        case serverWithoutTheTransactionHint

        var description: String {
            switch self {
            case .answerFirst: "answerfirst"
            case .eventFirst: "eventfirst"
            case .answerLostThenTriedAgain: "answerlost"
            case .queueReadFirst: "queuefirst"
            case .serverWithoutTheTransactionHint: "nohint"
            }
        }
    }

    let store: ListsStore
    let window: TimelineWindow
    let model: TimelineModel
    let queue: SteppedSendQueue
    let probe: RowRedrawProbe
    /// The gate in front of the window's reads.
    let gate: GatedReader
    /// The send's transaction and the event the server gives it.
    let transaction = try! TransactionId("send-1")
    let event = try! EventId("$sent-1")
    /// Rows the probe found drawing something on screen at the start: the comparison is about them.
    private(set) var comparedRows = 0
    /// The name dumped frames start with, and how many were dumped.
    var dumpPrefix = "send"
    private var dumped = 0
    /// Whether each frame checks the send's own row (one row, one view, its text): off for a moment that changes it on
    /// purpose (its deletion makes it the removal line, a cell of another kind with no text).
    var checksSendRow = true
    /// Rows besides the send's that a moment is about (a message arriving from someone else).
    var alsoExempt: Set<TimelineRowID> = []
    /// Consecutive distinct counts, recording every frame from opening to server reconciliation.
    private(set) var threadCounts: [String] = []
    /// The view of the send's row since it appeared.
    private var sendView: ObjectIdentifier?
    /// The next commit number published for a change the store does not write here (a send's item, a device query).
    private var nextSeq: Int64 = 1_000

    private init(store: ListsStore, window: TimelineWindow, model: TimelineModel, queue: SteppedSendQueue, gate: GatedReader) {
        self.gate = gate
        self.store = store
        self.window = window
        self.model = model
        self.queue = queue
        probe = RowRedrawProbe(timeline: window.timeline, root: window.window.contentView ?? window.timeline.view)
    }

    /// Sixty messages of the account and Alice, shown at their newest; with `thread`, a thread of thirty replies open in
    /// a thread card, as the main window's right card holds it, where the send is a reply.
    static func make(thread: Bool = false) async throws -> SendRig {
        let store = try await ListsStore.make()
        let room = SendKeepsRowsTests.room
        let gate = GatedReader(store.readers)
        let queue = SteppedSendQueue(room: room, readers: store.readers)
        let window: TimelineWindow
        let model: TimelineModel
        if thread {
            try await ThreadCardWorkTests.seedThread(in: room, replies: 30, store: store)
            let root = try EventId(ThreadCardWorkTests.root(of: room))
            let rootItem = try await ThreadCardWorkTests.conversationRoot(of: room, store: store)
            window = TimelineWindow(store: store, reader: gate, holding: .threadCard)
            queue.thread = .thread(root: root)
            model = window.model(of: room, thread: .thread(root: root), echoes: queue, clock: ListsFixedClock(instant: SendKeepsRowsTests.threadNow))
            let card = try #require(window.card)
            card.show(try ThreadCardWorkTests.content(of: room), root: rootItem, model: model, history: window.pagination, composer: ComposerControllerFixture().controller)
            window.layout()
            await window.run { ThreadCardWorkTests.replies(in: window.timeline.displayed.map(\.id)) > 0 }
        } else {
            try await store.join(room, name: "Send", members: [ListsStore.alice])
            try await store.sync(TimelineWorkTests.messages(60, in: room))
            window = TimelineWindow(store: store, reader: gate)
            model = window.model(of: room, echoes: queue, clock: ListsFixedClock(instant: SendKeepsRowsTests.now))
            window.timeline.show(model, history: window.pagination)
            await window.run { !window.timeline.displayed.isEmpty }
        }
        // The room's rules are read by their own model after the rows: until they land, their arrival changes what every
        // row offers and configures every row again, in whatever frame of a later moment it falls.
        await window.run { window.timeline.roomRulesRead }
        let rig = SendRig(store: store, window: window, model: model, queue: queue, gate: gate)
        _ = await rig.drive("open") { true }
        if let words = window.card?.content?.repliesWords, rig.threadCounts.last != words {
            rig.threadCounts.append(words)
        }
        return rig
    }

    /// The sent message as the server sends it back: in the conversation, or a reply in the thread the card shows.
    private var sentMessage: ListsMessage {
        guard case .thread(let root) = queue.thread else {
            return ListsMessage(event.rawValue, in: SendKeepsRowsTests.room, from: ListsStore.me, body: "after", at: SendKeepsRowsTests.now.milliseconds)
        }
        let relation = #""m.relates_to":{"rel_type":"m.thread","event_id":"\#(root.rawValue)","is_falling_back":true,"m.in_reply_to":{"event_id":"\#(root.rawValue)"}}"#
        return ListsMessage(
            event.rawValue, in: SendKeepsRowsTests.room, from: ListsStore.me, type: "m.room.message", content: #"{"msgtype":"m.text","body":"after",\#(relation)}"#,
            at: SendKeepsRowsTests.threadNow.milliseconds)
    }

    /// Stores the sent message linked to its transaction, and in a thread appends it to the thread's order as the sync
    /// merge does.
    private func storeSentMessage() async throws {
        try await store.syncSent(sentMessage, transaction: transaction)
        guard case .thread(let root) = queue.thread else {
            return
        }
        // Exercise the frame between the relation count and the thread order, even
        // if a fast machine would otherwise coalesce the two commits into one read.
        let counted = await drive("count arrived before order") { true }
        #expect(counted.findings.isEmpty, "\(counted)")
        let live = [ThreadLiveReply(event: event, root: root)]
        let order = ThreadLiveBatch(room: SendKeepsRowsTests.room, nextBatch: try SyncToken("s2"), liveGapSequence: 0)
        _ = try await store.writer.write(.commandImport(TraceID.random()), context: store.context) { txn throws(StoreFailure) in
            try ThreadOrder.appendLive(live, batch: order, in: &txn)
        }
    }

    /// Sends one message through its moments in `order`, and says what went wrong in each.
    func send(order: Order) async throws -> [SendKeepsRowsTests.Moment] {
        let start = probe.shot()
        comparedRows = start.shown.keys.filter { RowRedrawProbe.draws($0, in: start) }.count
        var moments: [SendKeepsRowsTests.Moment] = []
        let room: [InputKind: Set<DirtyScope>] = [.outgoing: [.room(SendKeepsRowsTests.room)]]
        // Every moment ends by a count the model keeps (a read of the send queue or of the window applied), then the list
        // comes to rest; what the moment should have brought is judged after, so a mistake fails the moment instead of
        // leaving it waiting for a state that never comes.
        func queueMoment(_ name: String, held: Bool = false, expect: @escaping () -> Bool, _ what: String) async throws {
            let reads = model.echoReadsShown
            try publish(room)
            var moment = await drive(name, held: held) { self.model.echoReadsShown > reads }
            if !held {
                let rest = await drive("\(name), at rest") { true }
                moment = SendKeepsRowsTests.Moment(name: name, frames: moment.frames + rest.frames, findings: moment.findings + rest.findings)
            }
            moments.append(expect() ? moment : SendKeepsRowsTests.Moment(name: name, frames: moment.frames, findings: moment.findings + [what]))
        }
        func step(_ name: String, _ phase: OutgoingPhase, _ state: OutgoingQueueState) async throws {
            queue.set(transaction, phase, state)
            try await queueMoment(name, expect: { self.echoPhase == phase }, "the send's row does not show it \(phase)")
        }
        func eventMoment(_ name: String) async {
            let moment = await drive(name) { self.windowHolds(.item(.event(self.event))) || self.windowHolds(.item(.outgoing(self.transaction))) }
            moments.append(moment)
        }
        func arrive() async throws {
            try await storeSentMessage()
            await eventMoment("event back")
        }
        try await step("queued", .queued, .waiting)
        try await step("sending", .sending, .running)
        switch order {
        case .answerFirst:
            try await step("answered", .sent(event), .finished)
            try await arrive()
        case .eventFirst:
            try await arrive()
        case .answerLostThenTriedAgain:
            try await step("not delivered", .failed(.noAnswer), .failed(.gaveUp))
            try await step("tried again", .sending, .running)
            try await arrive()
        case .serverWithoutTheTransactionHint:
            try await store.sync([sentMessage])
            await eventMoment("event back, not linked")
            try await store.link(event, to: transaction)
            queue.clear()
            try await queueMoment(
                "answered and linked", expect: { self.windowHolds(.item(.outgoing(self.transaction))) && self.echoPhase == nil },
                "the window never named the event by its transaction, or the echo stayed")
        case .queueReadFirst:
            gate.close()
            try await storeSentMessage()
            queue.clear()
            try await queueMoment("queue read, window held", held: true, expect: { true }, "")
            // Another read of the queue before the window's read lands (any change to the queue, a trust change): the
            // placed send is still listed once.
            try await queueMoment("queue read again, window held", held: true, expect: { true }, "")
            gate.open()
            await eventMoment("window read")
        }
        try publish([.trust: [.user(ListsStore.me)]])
        moments.append(await drive("own devices read again, unchanged") { true })
        try publish([.trust: [.user(ListsStore.alice)]])
        moments.append(await drive("Alice's devices read again, unchanged") { true })
        queue.clear()
        try await queueMoment(
            "item let go", expect: { self.echoPhase == nil && self.window.timeline.displayed.contains { $0.shownEvent == self.event } },
            "the list does not end with the message's event in its one row")
        return moments
    }

    /// Whether the window the model read holds a row named `row`.
    func windowHolds(_ row: TimelineRowID) -> Bool {
        switch model.content {
        case .loaded(let loaded), .failedKeeping(let loaded, _): loaded.output.items.contains { $0.id == row }
        case .loading, .failed: false
        }
    }

    /// The phase the send's row shows while it is an echo; nil once it shows its event (or before it shows).
    var echoPhase: OutgoingPhase? {
        guard case .outgoing(let echo)? = window.timeline.displayed.first(where: { $0.id == .item(.outgoing(transaction)) })?.content else {
            return nil
        }
        return echo.phase
    }

    /// The rows that show the send: its echo, or its event under any name.
    var sendRows: Int {
        window.timeline.displayed.filter { $0.id == .item(.outgoing(transaction)) || $0.shownEvent == event }.count
    }

    /// Gives the list frames until `done` holds and it asks for none, comparing every frame with the one before: the
    /// other rows' views, configurations and pixels, and the send's own row, which is one row with one view and its text
    /// in every frame once it appeared.
    func drive(
        _ name: String, watching watched: EventId? = nil, held: Bool = false, until done: @escaping () -> Bool = { true },
        report: (Bool) -> Void = { _ in }
    ) async -> SendKeepsRowsTests.Moment {
        var before = probe.shot()
        var list = ListMoment(of: window.timeline, layout: window.textLayout)
        var findings: [String] = []
        var causes: [String] = []
        var frames = 0
        for _ in 0..<80 {
            if !held {
                // A held read keeps the query running: a moment with a held read does not wait for it.
                await model.untilQueryRunning(atMost: 1)
            }
            await window.timeline.tasks.untilRunning(atMost: 0)
            if window.scheduler.state == .paused, done() {
                break
            }
            // The next frame the list or its model asks for (a read applied, the echoes read again), never a yield.
            await window.frames.untilRunning()
            let previousRoot = window.card == nil ? nil : window.timeline.displayed.first
            window.frames.refresh()
            window.layout()
            frames += 1
            let after = probe.shot()
            var permitted = exempt
            if let card = window.card, let root = window.timeline.displayed.first, let previousRoot,
                let header = TimelineRowHeader.header(of: root.content), case .root(let replies, _) = header.thread
            {
                // The divider is part of the root. Permit changes only when its reply metadata actually changed.
                let updated = previousRoot.withHeader {
                    $0.thread = header.thread
                    $0.replies = header.replies
                }
                if updated != previousRoot, updated == root { permitted.insert(root.id) }
                let words = RowInteractionsLayout.repliesText(replies)
                if threadCounts.last != words { threadCounts.append(words) }
                #expect(card.content?.repliesWords == words)
                #expect(card.view.accessibilityLabel()?.contains(words) == true)
            }
            var found = probe.changes(from: before, to: after, exempt: permitted)
            found += checksSendRow ? sendRowProblems() : []
            if let watched, let index = window.timeline.displayed.firstIndex(where: { $0.shownEvent == watched }) {
                let view = window.timeline.table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView
                report(view?.textView.text != nil)
            }
            if let folder = ProcessInfo.processInfo.environment["SEND_PROBE_DUMP"] {
                dumped += 1
                try? after.png?.write(to: URL(fileURLWithPath: "\(folder)/\(dumpPrefix)-\(dumped < 10 ? "0" : "")\(dumped)-\(name.prefix(14))-\(frames).png"))
            }
            findings += found.map { "frame \(frames): \($0)" }
            let listAfter = ListMoment(of: window.timeline, layout: window.textLayout)
            let again = found.compactMap { $0.hasSuffix(" was configured again") ? String($0.dropLast(" was configured again".count)) : nil }
            if !again.isEmpty {
                causes.append("frame \(frames): \(list.cause(to: listAfter, rows: Set(again)))")
            }
            list = listAfter
            before = after
        }
        return SendKeepsRowsTests.Moment(name: name, frames: frames, findings: findings, causes: causes)
    }

    /// What is wrong with the send's row now: shown more than once, gone once shown, another view, or no text.
    private func sendRowProblems() -> [String] {
        // The model's own rows, before the list's guard against repeated rows leaves a second one out: one transaction
        // is one row there too.
        let modelRows = model.rows.filter { $0.id == .item(.outgoing(transaction)) || $0.shownEvent == event }.count
        if modelRows > 1 {
            return ["the model gives the message as \(modelRows) rows"]
        }
        // The model's messages on their way name each send once, and its rows name each row once: the list's guard
        // against repeated rows must never have anything to leave out.
        let echoes = model.echoes.map(\.id)
        if Set(echoes).count != echoes.count {
            return ["the model lists a message on its way \(echoes.count - Set(echoes).count) more time(s) than once"]
        }
        let rowNames = model.rows.map(\.id)
        if Set(rowNames).count != rowNames.count {
            return ["the model's rows name a row twice"]
        }
        let rows = sendRows
        guard rows > 0 || sendView != nil else {
            return []
        }
        guard rows == 1 else {
            return ["the message shows as \(rows) rows"]
        }
        guard let index = window.timeline.displayed.firstIndex(where: { $0.id == .item(.outgoing(transaction)) || $0.shownEvent == event }),
            let view = window.timeline.table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView
        else {
            return ["the message's row has no view"]
        }
        var problems: [String] = []
        if let sendView, sendView != ObjectIdentifier(view) {
            problems.append("the message's row got another view")
        }
        sendView = ObjectIdentifier(view)
        if view.textView.text == nil {
            problems.append("the message's row shows no text")
        }
        return problems
    }

    /// The rows a send is about, which may change: its row under either name, a day divider anchored on it, and the
    /// New line, which one's own message moves (it reads everything above it).
    private var exempt: Set<TimelineRowID> {
        var rows: Set<TimelineRowID> = [.item(.outgoing(transaction)), .item(.event(event)), .readMarker]
        rows.formUnion(alsoExempt)
        for id in window.timeline.displayed.map(\.id) {
            if case .daySeparator(_, before: .outgoing(transaction)) = id {
                rows.insert(id)
            }
        }
        return rows
    }

    /// Tells the store's feed about a change this store does not write itself.
    func publish(_ marks: [InputKind: Set<DirtyScope>]) throws {
        nextSeq += 1
        store.feed.publish(CommitRecord(commitSeq: try CommitSeq(nextSeq), generation: try OwnershipGeneration(1), origin: .otherProcess, changes: DirtySet(marks)))
    }

    func close() async {
        window.close()
        await store.release()
    }
}

/// A send queue stand-in holding the items the test sets, each a text message of one room.
final class SteppedSendQueue: EchoSource {
    let room: RoomId
    /// The store's readers, which say which sends the store placed (as the send queue's repository reads them).
    let readers: ReaderPool
    private let items = Mutex<[OutgoingItem]>([])

    /// Where the items go: the conversation, or a thread.
    private let threadSetting = Mutex(SendThread.main)
    var thread: SendThread {
        get { threadSetting.withLock { $0 } }
        set { threadSetting.withLock { $0 = newValue } }
    }

    init(room: RoomId, readers: ReaderPool) {
        self.room = room
        self.readers = readers
    }

    func placed(_ transactions: Set<TransactionId>, in room: RoomId) async throws(StoreFailure) -> PlacedSends {
        let read = try await readers.read { snapshot throws(StoreFailure) in try SentTransactions.events(sentAs: transactions, in: snapshot) }
        return PlacedSends(events: read.value, version: read.version)
    }

    /// Sets the one item of `transaction` to `phase` and `queue`.
    func set(_ transaction: TransactionId, _ phase: OutgoingPhase, _ queue: OutgoingQueueState) {
        let send = SendRoomEventCommand(
            room: room, transaction: transaction, eventType: try! EventType("m.room.message"), content: ["msgtype": "m.text", "body": "after"], thread: thread)
        items.withLock { $0 = [OutgoingItem(submitted: send, phase: phase, queue: queue)] }
    }

    /// Lets every item go.
    func clear() {
        items.withLock { $0 = [] }
    }

    func echoes(in room: RoomId) async throws(StoreFailure) -> [OutgoingItem] {
        guard room == self.room else {
            return []
        }
        return items.withLock { $0 }
    }
}

/// What a timeline's list stood at after a frame, for saying why a frame configured rows again: its layout width, the
/// width its heights were measured at, its text style, its scroller style, its counters, and its rows' items.
@MainActor
struct ListMoment {
    /// The text column's width.
    let width: LayoutWidth?
    /// The width the rows' heights were measured at.
    let heightsWidth: String
    /// The shared layout's style, and the style the shown rows were laid out in.
    let style: StyleRevision
    let shownStyle: StyleRevision?
    /// The scroll view's scroller style (overlay 1, legacy 0).
    let scrollerStyle: Int
    /// Updates applied, changes of what rows offer taken, and the last width change's passes.
    let applications: Int
    let contextsTaken: Int
    let widthPasses: Int
    /// The item each row showed, by the row's description as the probe names it.
    let items: [String: TimelineItem]

    /// The list `timeline` shows, laid out by `layout`, now.
    init(of timeline: TimelineViewController, layout: TimelineTextLayout) {
        width = timeline.layoutWidth
        heightsWidth = "\(timeline.heightsWidth)"
        style = layout.style.revision
        shownStyle = timeline.shownStyle
        scrollerStyle = timeline.scrollView.scrollerStyle.rawValue
        applications = timeline.statistics.applications
        contextsTaken = timeline.statistics.contextsTaken
        widthPasses = timeline.statistics.widthPasses
        items = Dictionary(timeline.displayed.map { ("\(AnyHashable($0.id))", $0) }) { first, _ in first }
    }

    /// What moved from this moment to `next`, and for each of `rows`, whether its item changed and in which fields.
    func cause(to next: ListMoment, rows: Set<String>) -> String {
        var moved: [String] = []
        if width != next.width { moved.append("width \(String(describing: width)) to \(String(describing: next.width))") }
        if heightsWidth != next.heightsWidth { moved.append("heights' width \(heightsWidth) to \(next.heightsWidth)") }
        if style != next.style { moved.append("the layout was restyled") }
        if next.shownStyle != next.style { moved.append("the shown rows' style differs from the layout's") }
        if scrollerStyle != next.scrollerStyle { moved.append("scroller style \(scrollerStyle) to \(next.scrollerStyle)") }
        moved.append("\(next.applications - applications) updates applied")
        if next.contextsTaken != contextsTaken { moved.append("\(next.contextsTaken - contextsTaken) changes of what rows offer taken") }
        if next.widthPasses > 0 { moved.append("\(next.widthPasses) width passes") }
        let changed = rows.sorted().map { row -> String in
            guard let was = items[row], let now = next.items[row] else {
                return "\(row): not shown in both"
            }
            guard was != now else {
                return "\(row): same item"
            }
            let fields = zip(Mirror(reflecting: was).children, Mirror(reflecting: now).children).compactMap { old, new in
                "\(old.value)" == "\(new.value)" ? nil : old.label ?? "?"
            }
            return "\(row): item changed in \(fields.isEmpty ? "a nested value" : fields.joined(separator: ", "))"
        }
        let unchanged = changed.filter { $0.hasSuffix(": same item") }.count
        let described = unchanged == changed.count ? ["every such row kept the same item"] : changed.filter { !$0.hasSuffix(": same item") }
        return (moved + described).joined(separator: ", ")
    }
}
