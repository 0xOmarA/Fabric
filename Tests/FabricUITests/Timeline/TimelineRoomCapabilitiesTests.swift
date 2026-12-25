import AppKit
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Testing

/// The shown rows' actions follow the room's power rules (DC 9.7, ES 1.8.5) when a change of the rules reaches the
/// table in the same update as new rows: every row it keeps takes the new rules (`TimelineRowView.take(_:)`), since the
/// rules decide each row's menu, hover bar and VoiceOver actions; only a row whose drawing follows them is configured.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct TimelineRoomCapabilitiesTests {
    static let room = try! RoomId("!rules:example.org")
    /// The account's own message, which the update keeps unchanged.
    static let own = "$own"
    /// Alice's message that arrives with the change of the rules.
    static let later = "$later"

    /// One commit brings Alice's new message and an `m.room.power_levels` that moves the `m.room.redaction` level
    /// across the account's level; the reads of both are held until both are handed back, so one frame applies the
    /// new rows and the new rules together (`apply`, not a context refresh), and Delete on the kept own message
    /// follows the new rules.
    @Test(arguments: [RedactionChange.raised, .lowered])
    func anUpdateWithNewRowsAndChangedRulesReconfiguresTheKeptRows(_ change: RedactionChange) async throws {
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Rules", members: [ListsStore.alice])
        let shown = [
            ListsMessage("$hello", in: Self.room, body: "hello", at: 1_700_000_100_000),
            ListsMessage(Self.own, in: Self.room, from: ListsStore.me, body: "mine", at: 1_700_000_101_000),
        ]
        try await store.sync(shown, state: [Self.powerLevels("$power-before", change.before)])
        let gate = GatedReader(store.readers)
        let window = TimelineWindow(store: store, reader: gate)
        let model = await window.show(Self.room)
        await window.run { Self.ownRedaction(window.timeline.shownRoomCapabilities) == change.offeredBefore && window.scheduler.state == .paused }
        let before = Self.ownRowActions(window)
        let rowReads = model.statistics.readsStarted
        let rulesReads = model.roomCapabilities.statistics.readsStarted
        let rowTasks = model.queryTasks
        let rulesTasks = model.roomCapabilities.runningTasks
        let applications = window.timeline.statistics.applications
        gate.close()
        let arriving = ListsMessage(Self.later, in: Self.room, body: "later", at: 1_700_000_102_000)
        try await store.sync([arriving], state: [Self.powerLevels("$power-after", change.after)])
        // The rules start on a frame. The timeline can start directly on
        // its wakeup, after that frame has already paused. Wait on the gate
        // in that case, since neither held read can request the next frame.
        await window.run { model.roomCapabilities.statistics.readsStarted > rulesReads }
        while model.statistics.readsStarted == rowReads && !Task.isCancelled {
            await gate.readHeld.wait(since: gate.readHeld.generation)
        }
        gate.open()
        await Self.untilHandedBack(model, rowTasks: rowTasks, rulesTasks: rulesTasks)
        let rulesBeforeTheUpdate = Self.ownRedaction(window.timeline.shownRoomCapabilities)

        await window.run { window.timeline.displayed.contains { Self.event(of: $0) == Self.later } }
        let after = Self.ownRowActions(window)
        let updates = window.timeline.statistics.applications - applications
        let rulesAfterTheUpdate = Self.ownRedaction(window.timeline.shownRoomCapabilities)
        window.close()
        await store.release()

        #expect(before.contains(TimelineRowAction.delete.title) == change.offeredBefore)
        #expect(rulesBeforeTheUpdate == change.offeredBefore)
        #expect(updates == 1)
        #expect(rulesAfterTheUpdate == !change.offeredBefore)
        #expect(after.contains(TimelineRowAction.delete.title) == !change.offeredBefore)
        #expect(after.contains(TimelineRowAction.reply.title))
    }

    /// An `m.room.power_levels` state event from Alice with ID `id` and `content` (JSON text).
    static func powerLevels(_ id: String, _ content: String) -> ListsMessage {
        ListsMessage(id, in: room, from: ListsStore.alice, type: "m.room.power_levels", content: content, at: 1_700_000_000_500, stateKey: "")
    }

    /// Waits, without running a frame, until both models' finished reads came back to the main actor: each query owns
    /// no more tasks than before the commit, and each result waits for the next frame. The queries' own task roots
    /// report each return, so nothing polls.
    static func untilHandedBack(_ model: TimelineModel, rowTasks: Int, rulesTasks: Int) async {
        await model.untilQueryRunning(atMost: rowTasks)
        await model.roomCapabilities.untilRunning(atMost: rulesTasks)
    }

    /// Whether the rows' room rules let the account redact its own events: `nil` until the rules are read or while
    /// the answer is not known.
    static func ownRedaction(_ room: RowRoomCapabilities) -> Bool? {
        guard case .read(let capabilities) = room else {
            return nil
        }
        switch capabilities.redact(.own) {
        case .allowed: return true
        case .denied: return false
        case .unknown: return nil
        }
    }

    /// The accessibility actions of the own message's loaded row view, as VoiceOver and the context menu offer them.
    static func ownRowActions(_ window: TimelineWindow) -> [String] {
        window.layout()
        let row = window.rowViews().values.first { view in view.item.map { event(of: $0) == own } ?? false }
        return row?.accessibilityCustomActions()?.map(\.name) ?? []
    }

    /// The event ID of a message row.
    static func event(of item: TimelineItem) -> String? {
        guard case .message(let message) = item.content else {
            return nil
        }
        return message.header.event.rawValue
    }
}

/// A move of the `m.room.redaction` level across the account's level (0): the `m.room.power_levels` content before
/// and after, and whether Delete is offered on an own message before (it is offered the other way after).
struct RedactionChange: Sendable, CustomTestStringConvertible {
    /// The level raised above the account: Delete leaves.
    static let raised = RedactionChange(before: #"{"events":{"m.room.redaction":0}}"#, after: #"{"events":{"m.room.redaction":50}}"#, offeredBefore: true)
    /// The level lowered to the account's: Delete arrives.
    static let lowered = RedactionChange(before: #"{"events":{"m.room.redaction":50}}"#, after: #"{"events":{"m.room.redaction":0}}"#, offeredBefore: false)

    /// The content before, as JSON text.
    let before: String
    /// The content after, as JSON text.
    let after: String
    /// Whether the content before lets the account delete its own messages.
    let offeredBefore: Bool

    /// The direction, for the test's name.
    var testDescription: String {
        offeredBefore ? "redaction level raised above the account" : "redaction level lowered to the account"
    }
}
