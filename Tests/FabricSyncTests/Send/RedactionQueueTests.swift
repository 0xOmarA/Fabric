import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// Redactions in the room's queue as the events they target see them (DC 12.7, CR-W14-20): the per-event pending
/// redaction (queued until its request can go out, sending from then until sync places it), the refusal that ends it
/// without holding the room's later sends, and the withdrawal of a reaction still on its way. The production kinds run
/// in an intent engine on a hand-moved clock over a scripted server; each run stops at the commit that settles the item
/// under test, whichever way it went.
@Suite(.scratchDirectory)
struct RedactionQueueTests {
    /// A removal the server refuses (`403 M_FORBIDDEN`) leaves the room's lane at once: the text queued after it goes
    /// out, the message no longer carries a pending redaction, the refusal is kept with its reason for the window's
    /// alert, and nothing lands in the not-sent list.
    @Test func refusedRedactionLeavesTheLaneAndIsKeptAsItsRefusal() async throws {
        let harness = try await SendHarness.make()
        let target = try EventId("$theirs:example.org")
        try await harness.sync([.message(target.rawValue)], edges: try UnreadEdges.first())
        let removal = RedactCommand(room: SendHarness.room, target: .event(target), reason: .stated("spam"), transaction: .generate())
        let text = try SendHarness.text("after the removal")
        harness.server.refuseRedactions(1, with: .forbidden, status: 403)
        let removalIntent = try await harness.submit(removal)
        try await harness.submit(text)

        try await harness.runEngine(on: ManualTimeSource().timeSource) { snapshot throws(StoreFailure) in
            let sent = try SendFailureTests.isSent(text.transaction, in: snapshot)
            guard !sent else {
                return true
            }
            return try SendFailureTests.hasFailed(removalIntent, in: snapshot)
        }
        let reads = try await harness.read { snapshot throws(StoreFailure) in
            (
                pending: try OutgoingRedactions.pending(in: SendHarness.room, account: SendHarness.me, in: snapshot),
                refusals: try OutgoingRedactions.refusals(in: SendHarness.room, account: SendHarness.me, in: snapshot))
        }
        let removalHeader = try await harness.intent(removalIntent)
        let unsent = try await harness.repository.failedItems()

        #expect(harness.server.redactions.map(\.event) == [target])
        #expect(harness.server.puts.map(\.transaction) == [text.transaction])
        #expect(reads.pending.isEmpty)
        #expect(
            reads.refusals == [
                RedactionRefusal(transaction: removal.transaction, target: target, purpose: .removal, failure: .rejected(try ErrorCode("M_FORBIDDEN")))
            ])
        #expect(removalHeader == .noRow)
        #expect(unsent.isEmpty)
    }

    /// Dismissing a refusal (the alert's OK, `CancelOutgoingCommand` on its transaction) deletes it.
    @Test func dismissingARefusedRedactionDeletesIt() async throws {
        let harness = try await SendHarness.make()
        let target = try EventId("$theirs:example.org")
        try await harness.sync([.message(target.rawValue)], edges: try UnreadEdges.first())
        let removal = RedactCommand(room: SendHarness.room, target: .event(target), reason: .none, transaction: .generate())
        harness.server.refuseRedactions(1, with: .forbidden, status: 403)
        let removalIntent = try await harness.submit(removal)
        try await harness.runEngine(on: ManualTimeSource().timeSource) { snapshot throws(StoreFailure) in
            let gone = try IntentRecords.header(of: removalIntent, in: snapshot) == .noRow
            guard !gone else {
                return true
            }
            return try SendFailureTests.hasFailed(removalIntent, in: snapshot)
        }
        let before = try await harness.read { snapshot throws(StoreFailure) in
            try OutgoingRedactions.refusals(in: SendHarness.room, account: SendHarness.me, in: snapshot)
        }

        try await harness.submit(CancelOutgoingCommand(room: SendHarness.room, item: removal.transaction), lane: .independent)
        let after = try await harness.read { snapshot throws(StoreFailure) in
            try OutgoingRedactions.refusals(in: SendHarness.room, account: SendHarness.me, in: snapshot)
        }
        let row = try await harness.outgoing(removal.transaction)

        #expect(before.map(\.transaction) == [removal.transaction])
        #expect(after.isEmpty)
        #expect(row == .noRow)
    }

    /// An unsend of the account's own message and a removal of another's, queued behind a message whose `PUT` is in
    /// flight, read `queued` (the removal with its reason); once the room's lane reaches them and the server answered,
    /// they read `sending` until sync places them.
    @Test func pendingRedactionsReadQueuedBehindTheLaneThenSending() async throws {
        let harness = try await SendHarness.make()
        let own = try EventId("$own:example.org")
        let theirs = try EventId("$theirs:example.org")
        try await harness.sync([.message(own.rawValue, from: SendHarness.me), .message(theirs.rawValue)], edges: try UnreadEdges.first())
        let text = try SendHarness.text("in flight")
        harness.server.hold(text.transaction)
        try await harness.submit(text)
        let unsend = RedactCommand(room: SendHarness.room, target: .event(own), reason: .none, transaction: .generate())
        let removal = RedactCommand(room: SendHarness.room, target: .event(theirs), reason: .stated("off topic"), transaction: .generate())
        try await harness.submit(unsend)
        try await harness.submit(removal)

        let behindTheText = try await harness.runEngine(on: ManualTimeSource().timeSource) { snapshot throws(StoreFailure) -> [EventId: PendingRedaction]? in
            guard case .found(let record) = try OutgoingRows.record(of: text.transaction, in: snapshot), record.phase == .sending else {
                return nil
            }
            return try OutgoingRedactions.pending(in: SendHarness.room, account: SendHarness.me, in: snapshot)
        }
        let answered = try await harness.runEngine(on: ManualTimeSource().timeSource) { snapshot throws(StoreFailure) -> [EventId: PendingRedaction]? in
            let pending = try OutgoingRedactions.pending(in: SendHarness.room, account: SendHarness.me, in: snapshot)
            guard try OutgoingRows.record(of: unsend.transaction, in: snapshot).isSent, try OutgoingRows.record(of: removal.transaction, in: snapshot).isSent
            else {
                return nil
            }
            return pending
        }

        #expect(
            behindTheText == [
                own: PendingRedaction(transaction: unsend.transaction, progress: .queued, purpose: .unsend, reason: .none),
                theirs: PendingRedaction(transaction: removal.transaction, progress: .queued, purpose: .removal, reason: .stated("off topic")),
            ])
        #expect(
            answered == [
                own: PendingRedaction(transaction: unsend.transaction, progress: .sending, purpose: .unsend, reason: .none),
                theirs: PendingRedaction(transaction: removal.transaction, progress: .sending, purpose: .removal, reason: .stated("off topic")),
            ])
    }

    /// Offline, an unsend stays `queued`: its request cannot go out, so it freezes nothing, while a message of another
    /// room that the engine reached later already ran its first local step (`prepare`), the last a send runs offline.
    @Test func offlineRedactionStaysQueued() async throws {
        let harness = try await SendHarness.make()
        let other = try RoomId("!other:example.org")
        try await harness.join(other)
        let own = try EventId("$own:example.org")
        try await harness.sync([.message(own.rawValue, from: SendHarness.me)], edges: try UnreadEdges.first())
        let unsend = RedactCommand(room: SendHarness.room, target: .event(own), reason: .none, transaction: .generate())
        try await harness.submit(unsend)
        let later = SendRoomEventCommand(room: other, transaction: .generate(), eventType: try EventType("m.room.message"), content: SendHarness.content("later"))
        try await harness.submit(later)

        let pending = try await harness.runEngine(on: ManualTimeSource().timeSource, conditions: Offline()) { snapshot throws(StoreFailure) -> [EventId: PendingRedaction]? in
            guard case .found(let record) = try OutgoingRows.record(of: later.transaction, in: snapshot),
                case .found(let header) = try IntentRecords.header(of: record.intent, in: snapshot), header.step == SendRoomEventStep.awaitPrerequisites.rawValue
            else {
                return nil
            }
            return try OutgoingRedactions.pending(in: SendHarness.room, account: SendHarness.me, in: snapshot)
        }

        #expect(pending == [own: PendingRedaction(transaction: unsend.transaction, progress: .queued, purpose: .unsend, reason: .none)])
        #expect(harness.server.redactions.isEmpty)
    }

    /// The server has accepted the first reaction but it has not returned through sync.
    /// Both the visible pill and the next click must follow the latest local decision.
    @Test(arguments: [false, true])
    func togglingAgainBeforeSyncUsesTheCurrentReaction(refused: Bool) async throws {
        let harness = try await SendHarness.make()
        let target = try EventId("$target:example.org")
        try await harness.sync([.message(target.rawValue)], edges: try UnreadEdges.first())
        let first = try SendFailureTests.reaction(to: target, key: "🎉")
        let accepted = try await harness.settle(try await harness.submit(first))
        try #require(accepted == .succeeded)
        if refused { harness.server.refuseRedactions(1, with: .forbidden, status: 403) }
        let remove = RedactCommand(room: SendHarness.room, target: .pending(first.transaction), reason: .none, transaction: .generate())
        let removal = try await harness.submit(remove)

        func current() async throws -> [OwnReaction] {
            try await harness.read { snapshot throws(StoreFailure) in
                let decision = try RelationsRead.ownReaction(on: target, grouping: "🎉", in: snapshot)
                let pills = try RelationsRead.reactions(on: target, in: snapshot)
                return [decision] + pills.map(\.own)
            }
        }

        let removing = try await current()
        _ = try await harness.settle(removal)
        let settled = try await current()
        #expect(removing == [.none])
        if refused {
            #expect(settled == [.outgoing(first.transaction), .outgoing(first.transaction)])
        } else {
            #expect(settled == [.none])
            let replacement = try SendFailureTests.reaction(to: target, key: "🎉")
            try await harness.submit(replacement)
            let replaced = try await current()
            #expect(replaced == [.outgoing(replacement.transaction), .outgoing(replacement.transaction)])
        }
    }

    /// Taking back a reaction still on its way (a redaction naming its item) cancels it in the import: the target's group
    /// loses the reaction's provisional count, no redaction is queued and nothing reaches the server.
    @Test func withdrawingAQueuedReactionTakesItsCountBack() async throws {
        let harness = try await SendHarness.make()
        let target = try EventId("$target:example.org")
        try await harness.sync([.message(target.rawValue)], edges: try UnreadEdges.first())
        let reaction = try SendFailureTests.reaction(to: target, key: "🎉")
        try await harness.submit(reaction)
        let before = try await harness.read { snapshot throws(StoreFailure) in try RelationsRead.reactions(on: target, in: snapshot) }

        try await harness.submit(RedactCommand(room: SendHarness.room, target: .pending(reaction.transaction), reason: .none, transaction: .generate()))
        let after = try await harness.read { snapshot throws(StoreFailure) in try RelationsRead.reactions(on: target, in: snapshot) }
        let sends = try await harness.intents().filter { $0.hasPrefix("sync.sendRoomEvent:") || $0.hasPrefix("sync.redact:") }

        #expect(before == [ReactionGroup(key: "🎉", groupKey: "🎉", count: 1, own: .outgoing(reaction.transaction))])
        #expect(after.isEmpty)
        #expect(sends.isEmpty)
        #expect(harness.server.puts.isEmpty)
        #expect(harness.server.redactions.isEmpty)
    }
}

/// No network path: remote steps, and the local steps that freeze their request, wait.
private struct Offline: WorkConditions {
    /// An unsatisfied path.
    func current() -> WorkConditionSnapshot {
        WorkConditionSnapshot(path: .unsatisfied, credentials: CredentialEpoch(1))
    }

    /// No changes.
    func events() -> TrackedStream<WorkConditionEvent> {
        .ended()
    }
}

extension OutgoingLookup {
    /// Whether the row is answered by the server (`sent`) or gone.
    fileprivate var isSent: Bool {
        switch self {
        case .noRow: true
        case .found(let record): if case .sent = record.phase { true } else { false }
        }
    }
}
