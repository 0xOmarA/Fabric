internal import FabricAPI
internal import FabricE2EE
package import FabricCore
internal import FabricJSON
package import FabricPresentation
internal import FabricProtocol
package import FabricRuntime
package import FabricStore
package import FabricSync
package import FabricUI
package import FabricWork
internal import os

/// The Room menu's commands on one account (ES 1.8.8): Mark as Read, Mark as Unread, Pin and Unpin, Move to and
/// Remove from Low Priority, Leave and React, File › New Message, a timeline row's Delete, recorded as commands in the
/// account's inbox through whichever process owns it (backbone 3.4), and the reads of where Jump to First Unread goes
/// and of a row's View Source.
///
/// Mark as Read is an explicit user action, so it carries `ReadEvidence(userAction: .markRoomRead)` (PN 1.11.3,
/// lint L12: this file is on the read-evidence allowlist) with the receipt type the user chose for the account
/// (`notify_prefs`, public unless set private). Leave and Decline are queued on the room's lane, so they work offline
/// (DC 9.2), and are followed until the server answered them: left, or refused with the server's code
/// (`M_CANNOT_LEAVE_SERVER_NOTICE_ROOM` for the server notices room, `server_notices.md`), so the window acts on the
/// answer rather than on the queueing. A reaction is an `m.annotation` sent like any message, with its echo rendered from the submission at once (DC 12.8).
///
/// Reactions go through one headless place (`event_annotations.md`): the key is qualified with the emoji presentation
/// selector (`ReactionKey.outgoing`), `toggleReaction` takes a reaction the user already gave with that key back (a
/// confirmed one is redacted, one still on its way is withdrawn and never reaches the server) and otherwise adds it, and
/// `react` adds only a key the user has not given, so Fabric never sends a second annotation with one key ("Avoiding
/// duplicate annotations"). Whether the user gave a key is read in one snapshot of the store together with this
/// process's submissions and the inbox (`EchoSource`), so a second click before the first reaction was imported still
/// sees it. A reaction whose redaction is on its way counts as taken back.
///
/// An unsent message ([S12], `instant_messaging.md` 143 to 147) is sent again with `retryOutgoing` (Try Again) or
/// dropped with `discardOutgoing` (Delete Message), each naming the row's `TransactionId`.
///
/// Mark as Unread sets the room's `m.marked_unread` room account data to `{"unread": true}` (spec `read_markers.md`,
/// "Unread markers": clients update the marker by modifying that event and SHOULD NOT change `m.fully_read`), so it
/// sends no receipt and leaves the read position where it is; opening the room clears it again (DC 11.3). It is plain
/// room account data, so it works on every server and for a guest, whose flag DC 9.10 keeps on the Mac.
///
/// Pin, Unpin, Move to Low Priority and Remove from Low Priority edit the room's `m.tag` through the per-tag
/// endpoints (spec `tags.md`; `PUT` and `DELETE /user/{userId}/rooms/{roomId}/tags/{tag}`), each as a shared-document
/// edit on the room's tag lane (DC 13.2), so they queue offline and reach the server in the order given. Pin writes
/// `m.favourite` with the `order` `PinOrder` chose (inside [0, 1], `tag.yaml`); because the room list takes favourites
/// before low priority (DC 10.5), Pin first removes `m.lowpriority` and Move to Low Priority first removes
/// `m.favourite`, or the room would stay where it was and the action would seem to do nothing. The removal is queued
/// whether or not the store shows the tag: the store learns a tag only from the server's echo, so a Pin made right
/// after a Move to Low Priority could read a copy without `m.lowpriority` yet; the edit itself reads the server's copy
/// first and sends no request for a tag that is not there (DC 13.2). Guests cannot tag rooms (ES 1.4.7): W14.3's
/// Conversation menu and W14.4's sidebar leave these four out through `AccountCapabilities.tagRoom`
/// (40-edge-and-surface.md, the guest table), so this type does not ask.
///
/// ```swift
/// try await actions.markRead(room)
/// try await actions.pin(room, order: placed)
/// if case .event(let event) = await actions.firstUnread(in: room) { timeline.focus(on: event) }
/// ```
nonisolated package struct RoomActions: Sendable {
    /// The account's own user.
    private let user: UserId
    private let readers: ReaderPool
    private let commands: any CommandSubmitter
    /// The account's send path.
    private let sends: SendSubmitter
    /// Follows the leaves and declines to the server's answer.
    private let follower: IntentFollower
    /// Removes a refused leave or decline from the room's lane once the window said why.
    private let dismissal: FailedIntentDismissal
    /// Try Again and Delete of held room acts.
    private let heldActs: HeldActAnswers
    /// The account's inbox, which tells a Delete's follower its command was imported; nil when it could not be opened.
    private let inbox: InboxWriter?
    /// The account's outgoing items not yet in the store (this process's submissions, the inbox) with the store's rows.
    private let echoes: any EchoSource
    /// A conversation's own Send Read Receipts switch on this Mac, nil where it was never turned.
    private let conversationReceipts: @Sendable (RoomId) -> Bool?

    /// The actions of the account of `user`, read through `readers` and `echoes`, submitted through `commands` and
    /// `sends`, and followed through `feed`; a refused leave is removed through `owner`; `conversationReceipts` answers a
    /// conversation's own Send Read Receipts switch, which Mark as Read follows before the account's choice.
    package init(
        user: UserId, readers: ReaderPool, echoes: any EchoSource, feed: ChangeFeed, commands: any CommandSubmitter, sends: SendSubmitter,
        owner: OwnerAccess, inbox: InboxWriter? = nil, conversationReceipts: @escaping @Sendable (RoomId) -> Bool? = { _ in nil }
    ) {
        self.conversationReceipts = conversationReceipts
        self.user = user
        self.readers = readers
        self.echoes = echoes
        self.commands = commands
        self.sends = sends
        follower = IntentFollower(readers: readers, feed: feed)
        dismissal = FailedIntentDismissal(owner: owner)
        heldActs = HeldActAnswers(owner: owner)
        self.inbox = inbox
    }

    /// Room › Mark as Read: one receipt at the room's newest event, private where the conversation's Send Read
    /// Receipts is off, public where it is on, and of the account's choice where it was never turned (as reading does,
    /// `ReceiptKindRule`).
    package func markRead(_ room: RoomId) async throws(CommandSubmitFailure) {
        try await markRead(room, through: nil, action: .markRoomRead)
    }

    /// Marks a chosen conversation read through the list snapshot, leaving later arrivals alone.
    func markOpenedRead(_ room: RoomId, through commit: CommitSeq) async throws(CommandSubmitFailure) {
        try await markRead(room, through: commit, action: .openConversation)
    }

    private func markRead(_ room: RoomId, through commit: CommitSeq?, action: UserReadAction) async throws(CommandSubmitFailure) {
        let receipt = await ReceiptKindRule.kind(conversation: conversationReceipts(room)) { .readers(readers) }
        let mark = MarkRoomReadCommand(room: room, receipt: receipt, evidence: ReadEvidence(userAction: action), through: commit)
        _ = try await commands.submit(try RoomCommands.command(mark, lane: .independent))
    }

    /// A reply sent from a Threads tab card (DESIGN.md C54): one threaded receipt at `event`, the newest reply the card
    /// showed in the thread of `root`, of the kind reading sends (`markRead`'s rule), as replying reads the thread.
    package func markThreadRead(_ room: RoomId, root: EventId, at event: EventId) async throws(CommandSubmitFailure) {
        let receipt = await ReceiptKindRule.kind(conversation: conversationReceipts(room)) { .readers(readers) }
        let mark = MarkReadCommand(room: room, event: event, thread: .thread(root: root), receipt: receipt, evidence: ReadEvidence(userAction: .threadReply))
        _ = try await commands.submit(try RoomCommands.command(mark, lane: .independent))
    }

    /// Only the account's own marked-unread flag and optional message boundary change. No receipt or read marker.
    package func markUnread(_ room: RoomId, from event: EventId? = nil) async throws(CommandSubmitFailure) {
        _ = try await commands.submit(try RoomCommands.command(SetMarkedUnreadCommand(room: room, flag: .yes, from: event), lane: .independent))
    }

    /// Pin: tags the room `m.favourite` at `order`, first removing `m.lowpriority` (a no-op where the room has none),
    /// so a Low Priority room leaves Low Priority and Unpin later returns it to the main list.
    package func pin(_ room: RoomId, order: TagOrder) async throws(CommandSubmitFailure) {
        try await edit(room, [.remove(.lowPriority), .add(.favourite, order)])
    }

    /// Unpin: removes `m.favourite`.
    package func unpin(_ room: RoomId) async throws(CommandSubmitFailure) {
        try await edit(room, [.remove(.favourite)])
    }

    /// Move to Low Priority: tags the room `m.lowpriority` without an order, first removing `m.favourite` (a no-op
    /// where the room has none), because favourites take precedence in the list's sections (DC 10.5).
    package func moveToLowPriority(_ room: RoomId) async throws(CommandSubmitFailure) {
        try await edit(room, [.remove(.favourite), .add(.lowPriority, nil)])
    }

    /// Remove from Low Priority: removes `m.lowpriority`.
    package func removeFromLowPriority(_ room: RoomId) async throws(CommandSubmitFailure) {
        try await edit(room, [.remove(.lowPriority)])
    }

    /// A drag between the sidebar's sections (DESIGN.md 3.4.7) or a Tags › press: `patches` of `room`'s tags in order,
    /// each on the tag document's lane.
    package func editTags(_ room: RoomId, _ patches: [TagPatch]) async throws(CommandSubmitFailure) {
        try await edit(room, patches)
    }

    /// Remove from List… on a removed or banned row where Forget is not offered (DESIGN.md 3.4.6, DC 10.5): drops the
    /// held room from the list with no request to the server and schedules its history for the forgotten-room
    /// compaction. Submitted only after the person confirmed the remove alert.
    package func removeFromList(_ room: RoomId) async throws(CommandSubmitFailure) {
        _ = try await commands.submit(try RoomCommands.command(RemoveHeldRoomCommand(room: room), lane: .independent))
    }

    /// The standing bar's Accept: joins the room the account is invited to, by room ID (a guest's join can carry no
    /// `via` servers, DC 9.10), on the room's lane so it works offline; returns the join's intent, which the bar follows
    /// to its end.
    @discardableResult
    package func accept(_ room: RoomId) async throws(CommandSubmitFailure) -> IntentID {
        IntentID(try await commands.submit(try RoomCommands.command(MembershipCommand(room: room, action: .join(via: [])), lane: .serial(.room(room)))).id)
    }

    /// The standing bar's Ask Again: asks to join the room again after a refused request (`POST /knock/{roomIdOrAlias}`
    /// through `via`, with the typed message as `reason`), queued on the room's lane; the bar shows the request once a
    /// sync carries the knock.
    @discardableResult
    package func knock(_ room: RoomId, via: [ServerName], reason: StatedReason) async throws(CommandSubmitFailure) -> IntentID {
        let receipt = try await commands.submit(
            try RoomCommands.command(MembershipCommand(room: room, action: .knock(via: via), reason: reason), lane: .serial(.room(room))))
        return IntentID(receipt.id)
    }

    /// Room › Leave: leaves the room, and returns once the server answered (or the calling task is cancelled).
    package func leave(_ room: RoomId) async throws(CommandSubmitFailure) -> DepartureEnd {
        try await depart(room)
    }

    /// The standing bar's Decline: rejects the room's invite (a leave, `POST /rooms/{roomId}/leave`), and returns once the
    /// server answered (or the calling task is cancelled).
    package func decline(_ room: RoomId) async throws(CommandSubmitFailure) -> DepartureEnd {
        try await depart(room)
    }

    /// Forget Conversation… on a conversation the account is no longer in (`leaving.yaml` `forgetRoom`, DESIGN.md
    /// 3.13.17): queues `POST /rooms/{roomId}/forget` on the room's lane and returns once the server answered (or the
    /// calling task is cancelled); a refusal is removed from the lane, since the window says why.
    package func forget(_ room: RoomId) async throws(CommandSubmitFailure) -> CommandEnd {
        let user = user
        let start: ForgetStart
        do {
            start = try await readers.read { snapshot throws(StoreFailure) in try RoomForgotten.start(of: room, user: user, in: snapshot) }.value
        } catch {
            Log.ui.error("a forgotten room's hold could not be read: \(cases: error)")
            start = .notHeld
        }
        let receipt = try await commands.submit(try RoomCommands.command(MembershipCommand(room: room, action: .forget), lane: .serial(.room(room))))
        let intent = IntentID(receipt.id)
        let end = await follower.end(of: intent, shownBy: RoomForgotten(room: room, user: user, intent: intent, start: start))
        if case .failed = end {
            await dismissal.dismiss(intent)
        }
        return end
    }

    /// Queues the account's leave of `room` and follows it to the server's answer; a refusal is removed from the room's
    /// lane, since the window says why and the room's later sends must not wait behind it.
    private func depart(_ room: RoomId) async throws(CommandSubmitFailure) -> DepartureEnd {
        let receipt = try await commands.submit(try RoomCommands.command(MembershipCommand(room: room, action: .leave), lane: .serial(.room(room))))
        let intent = IntentID(receipt.id)
        let refusal: DepartureRefusal
        switch await follower.end(of: intent, shownBy: OwnDeparture(room: room, user: user)) {
        case .accepted: return .left
        case .failed(.connection(.refused(.cannotLeaveServerNoticeRoom))): refusal = .serverNoticeRoom
        case .failed(let failure): refusal = .other(failure)
        case .withdrawn, .stoppedWaiting: return .stoppedWaiting
        }
        await dismissal.dismiss(intent)
        return .refused(refusal)
    }

    /// File › New Message: a direct chat with `user` (`sync.openDM`, DC 9.5); returns the creation's intent, which
    /// names the chat once the server made it.
    package func openDirectMessage(with user: UserId, firstMessage: FirstMessage? = nil) async throws(CommandSubmitFailure) -> IntentID {
        IntentID(try await commands.submit(try RoomCommands.command(OpenDMCommand(user: user, firstMessage: firstMessage), lane: .independent)).id)
    }

    /// Only changes to the message itself invalidate an open picker. Replies and other reactions do not.
    func reactionTarget(_ event: EventId) async -> ReactionTarget {
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> ReactionTarget in
                guard case .interned(let reference) = try snapshot.lookup(event),
                      let version = try snapshot.query(reactionVersion, Parameters(reference.nid, RedactionState.none)).first else {
                    return .gone
                }
                return .current(version)
            }.value
        } catch {
            Log.ui.error("could not check a reaction target: \(cases: error)")
            return .unreadable
        }
    }

    /// Room › React: annotates `event` with `key` (qualified with the emoji presentation selector), unless the account
    /// already reacted to it with that key, confirmed or on its way, in which case nothing is sent.
    package func react(to event: EventId, in room: RoomId, with key: String) async throws(CommandSubmitFailure) {
        let qualified = ReactionKey.outgoing(key)
        guard case .none = try await ownReaction(on: event, in: room, key: qualified) else {
            return
        }
        try await annotate(event, in: room, key: qualified)
    }

    /// A reaction pill's click, the picker's choice and Room › React: takes back the account's reaction to `event` with
    /// `key` when it has one (a confirmed annotation is redacted on the room's lane; one still on its way is withdrawn
    /// with a redaction of the pending item, which cancels it while no bytes are frozen and otherwise redacts it once
    /// sent), and adds it otherwise. Never a second annotation with one key. Returns the removal when it took one back,
    /// which `refusal(of:)` follows.
    @discardableResult
    package func toggleReaction(on event: EventId, in room: RoomId, key: String) async throws(CommandSubmitFailure) -> SubmittedRemoval? {
        let qualified = ReactionKey.outgoing(key)
        switch try await ownReaction(on: event, in: room, key: qualified) {
        case .none:
            try await annotate(event, in: room, key: qualified)
            return nil
        case .confirmed(let annotation): return try await submitRedaction(of: .event(annotation), in: room)
        case .outgoing(let transaction): return try await submitRedaction(of: .pending(transaction), in: room)
        }
    }

    /// Try Again on an unsent message ([S12]): its failed or parked send runs again with its attempts reset and the same
    /// transaction ID and bytes (`sync.retryOutgoing`, C54), and the row shows "Sending…". `unencrypted` is the person's
    /// answer to Send…'s question, the only way a message kept unencrypted goes.
    package func retryOutgoing(_ item: TransactionId, in room: RoomId, unencrypted: Bool = false) async throws(CommandSubmitFailure) {
        _ = try await commands.submit(
            try RoomCommands.command(RetryOutgoingCommand(room: room, item: item, unencrypted: unencrypted), lane: .independent))
    }

    /// Try Again on a change turning `room`'s encryption on that failed at the server (DC 9.4): the change is sent again
    /// and the room stays held.
    package func retryEncryptionChange(in room: RoomId) async throws(CommandSubmitFailure) {
        _ = try await commands.submit(try RoomCommands.command(RetryEncryptionChangeCommand(room: room), lane: .independent))
    }

    /// Keep Unencrypted after a change turning `room`'s encryption on failed (DC 9.4): the hold is released for what is
    /// sent afterwards, and what it held stays not sent.
    package func keepUnencrypted(in room: RoomId) async throws(CommandSubmitFailure) {
        _ = try await commands.submit(try RoomCommands.command(KeepUnencryptedCommand(room: room), lane: .independent))
    }

    /// Delete Message on an unsent message ([S12]): the item and its echo go (`sync.cancelOutgoing`, DC 12.7), and the room's
    /// later items move up; it also dismisses a refused redaction (CR-W14-20). An item whose bytes may have reached the
    /// server is left for a redaction.
    @discardableResult
    package func discardOutgoing(_ item: TransactionId, in room: RoomId) async throws(CommandSubmitFailure) -> DiscardEnd {
        let receipt = try await commands.submit(try RoomCommands.command(CancelOutgoingCommand(room: room, item: item), lane: .independent))
        return await follower.discard(receipt.id, of: item, inbox: inbox)
    }

    /// Try Again or Delete on a room act held for want of a connection (DESIGN 3.12.3): Try Again reopens it with a new
    /// hour, unless its time passed for another reason (the account is no longer in the room as the act needs), when only
    /// Delete is offered; Delete removes it, and it is never done.
    package func answerHeldAct(_ intent: IntentID, _ choice: HeldActChoice) async {
        await heldActs.answer(intent, choice)
    }

    /// Send Anyway accepts the replacement key shown for each previously verified person holding the message
    /// (DESIGN 3.12.2, C69). The transaction accepting the last of those keys reopens the room's held sends (EI 1.18's
    /// `BlockedSendRelease`), which go out in order without a retry. With no one named (the change was accepted or
    /// verified meanwhile, or the room's members are not known), the held `item` runs again and decides afresh.
    /// Each acceptance names the key the row read, so an identity that changed again since is not accepted unseen (the
    /// audit's C-10).
    package func sendAnyway(_ item: TransactionId, in room: RoomId, accepting people: [HeldPerson]) async throws(CommandSubmitFailure) {
        guard !people.isEmpty else {
            try await retryOutgoing(item, in: room)
            return
        }
        for person in people {
            guard let master = person.master else {
                continue
            }
            _ = try await commands.submit(
                try RoomCommands.command(PinCommand(.acknowledgeChange, user: person.user, master: master), lane: .independent))
        }
    }

    /// The account's reaction to `event` with the grouping key of `key`, read in one snapshot: the store's group (a
    /// confirmed annotation whose redaction is on its way counts as none), else an outgoing reaction with that key among
    /// this process's submissions, the inbox and the store's rows.
    private func ownReaction(on event: EventId, in room: RoomId, key: String) async throws(CommandSubmitFailure) -> OwnReaction {
        let grouping = ReactionKey.grouping(key)
        do {
            let stored = try await readers.read { snapshot throws(StoreFailure) in
                try RelationsRead.ownReaction(on: event, grouping: grouping, in: snapshot)
            }.value
            guard stored == .none else { return stored }
            let items = try await echoes.echoes(in: room)
            guard let pending = items.last(where: { item in
                item.kind == .reaction && item.target == .event(event)
                    && ReactionKey.key(ofReaction: item.content).map(ReactionKey.grouping) == grouping
            }) else { return .none }
            if pending.source != .store { return .outgoing(pending.transaction) }
            // It may have been imported between reads. Resolve withdrawals in a single
            // snapshot instead of treating a taken-back reaction as a fresh click target.
            return try await readers.read { snapshot throws(StoreFailure) in
                try RelationsRead.ownReaction(on: event, grouping: grouping, in: snapshot)
            }.value
        } catch {
            throw .storage(error)
        }
    }

    /// Sends the `m.annotation` of `event` with `key` as it is.
    private func annotate(_ event: EventId, in room: RoomId, key: String) async throws(CommandSubmitFailure) {
        let reaction: EventType
        do throws(IdentifierError) {
            reaction = try EventType("m.reaction")
        } catch {
            throw .storage(.constraint(ConstraintName(kind: .storeInvariant, detail: "m.reaction is not a valid event type")))
        }
        let relation = JSONObject(members: [
            JSONObject.Member(key: "rel_type", value: "m.annotation"), JSONObject.Member(key: "event_id", value: .string(event.rawValue)),
            JSONObject.Member(key: "key", value: .string(key)),
        ])
        let send = SendRoomEventCommand(
            room: room, transaction: .generate(), eventType: reaction,
            content: JSONObject(members: [JSONObject.Member(key: "m.relates_to", value: .object(relation))]), kind: .reaction,
            target: .event(event))
        _ = try await sends.submit(send, origin: .ui)
    }

    typealias PollPress = (answer: String, selected: Bool?)

    /// Each response replaces the entire vote. Apply the presses to the account's newest ballot, including
    /// a response still in the inbox, and check the limit after each change instead of against the drawn row.
    func changeVote(on event: EventId, in room: RoomId, poll: PollItem, presses: [PollPress]) async throws(CommandSubmitFailure) {
        let original: [String]
        do throws(StoreFailure) {
            let pending = try await echoes.echoes(in: room).last { $0.kind == .pollResponse && $0.target == .event(event) }
            let read = try await readers.read { snapshot throws(StoreFailure) in
                let power = try RoomFacts(account: user).capabilities(of: room, in: snapshot).powerReading
                return try PollFold(ownUser: user, plaintext: DecryptedPayloadReader()).tally(of: event, in: snapshot, power: power)
            }.value
            guard case .tally(let tally) = read, case .open = tally.state else { return }
            if let pending, pending.source != .store {
                guard let json = try? JSONDocument.parse(JSONValue.object(pending.content).encoded()),
                      let response = try? PollResponseContent(json: json.root) else {
                    throw StoreFailure.constraint(ConstraintName(kind: .storeInvariant, detail: "unreadable pending poll response"))
                }
                original = PollTally.counted(
                    response.selections, answerIDs: tally.answers.map(\.answerID), maxSelections: Int64(poll.maxSelections))
            } else {
                original = tally.ownVote.chosen
            }
        } catch {
            throw .storage(error)
        }
        var selections = original
        for (answer, selected) in presses {
            guard selected != selections.contains(answer), poll.answers.contains(where: { $0.id == answer }) else { continue }
            if let next = poll.selections(afterChoosing: answer, from: selections) { selections = next }
        }
        // A double toggle can move an answer to the end without changing the vote.
        guard !Task.isCancelled, Set(selections) != Set(original) else { return }
        _ = try await sends.submit(try SendRoomEventCommand.pollResponse(room: room, poll: event, selections: selections), origin: .ui)
    }

    /// Ends the poll `poll` of `room` for everyone (`SendRoomEventCommand.pollEnd`), with `fallback` for apps that do
    /// not show polls.
    package func endPoll(_ poll: EventId, of room: RoomId, fallback: String) async throws(CommandSubmitFailure) {
        _ = try await sends.submit(try SendRoomEventCommand.pollEnd(room: room, poll: poll, fallback: fallback), origin: .ui)
    }

    /// Queues the redaction of `target` on the room's lane without a reason; the removal, which `refusal(of:)` follows.
    private func submitRedaction(of target: SendTarget, in room: RoomId) async throws(CommandSubmitFailure) -> SubmittedRemoval {
        let transaction = TransactionId.generate()
        let redaction = RedactCommand(room: room, target: target, reason: .none, transaction: transaction)
        let receipt = try await commands.submit(try RoomCommands.command(redaction, lane: .serial(.room(room))))
        return SubmittedRemoval(intent: IntentID(receipt.id), room: room, transaction: transaction)
    }

    /// A row's Delete, or a moderator's removal of another member's message: redacts `event` of `room` with `reason`, which
    /// the redaction carries as its `reason` (`sync.redact` on the room's lane, DC 12.7; `redaction.yaml`), so a delete made
    /// offline is sent once the account is online again. Returns the removal, which `refusal(of:)` follows.
    @discardableResult
    package func redact(_ event: EventId, in room: RoomId, reason: StatedReason) async throws(CommandSubmitFailure) -> SubmittedRemoval {
        let transaction = TransactionId.generate()
        let redaction = RedactCommand(room: room, target: .event(event), reason: reason, transaction: transaction)
        let receipt = try await commands.submit(try RoomCommands.command(redaction, lane: .serial(.room(room))))
        return SubmittedRemoval(intent: IntentID(receipt.id), room: room, transaction: transaction)
    }

    /// The refusal sync kept for `removal` once the server refused it (DESIGN 3.8.5: the window says it in an alert,
    /// then dismisses it with `discardOutgoing`); nil once the server took it or it was withdrawn, and when the calling
    /// task is cancelled first. A removal made offline is followed until the server answered it.
    package func refusal(of removal: SubmittedRemoval) async -> RedactionRefusal? {
        let effect = RemovalRefused(room: removal.room, user: user, transaction: removal.transaction)
        if case .stoppedWaiting = await follower.end(of: removal.intent, shownBy: effect) {
            return nil
        }
        let user = user
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> RedactionRefusal? in
                try OutgoingRedactions.refusals(in: removal.room, account: user, in: snapshot).first { $0.transaction == removal.transaction }
            }.value
        } catch {
            Log.ui.error("a refused removal could not be read: \(cases: error)")
            return nil
        }
    }

    /// A row's View Source: the event's JSON exactly as the store holds it (the redacted form once redacted, the encrypted
    /// envelope of an encrypted event), or why it cannot be shown.
    package func source(of event: EventId) async -> EventSourceReading {
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> EventSourceReading in
                guard case .interned(let reference) = try snapshot.lookup(event), let raw = try snapshot.query(eventSourceQuery, Parameters(reference.nid)).first
                else {
                    return .notStored
                }
                return .source(String(decoding: raw, as: UTF8.self))
            }.value
        } catch {
            Log.ui.error("an event's source could not be read: \(cases: error)")
            return .unreadable
        }
    }

    /// Go › Jump to First Unread: the first event of the main timeline after the read-marker line, where the line is
    /// (`FirstUnreadSearch`).
    package func firstUnread(in room: RoomId) async -> FirstUnread {
        await FirstUnreadSearch(user: user, readers: readers).firstUnread(in: room)
    }

    /// Submits `patches` of `room`'s tags in order, each on the tag document's lane.
    private func edit(_ room: RoomId, _ patches: [TagPatch]) async throws(CommandSubmitFailure) {
        for patch in patches {
            let keyed: KeyedDocumentEdit
            do throws(IdentifierError) {
                keyed = try KeyedDocumentEdit(.roomTags(room, patch))
            } catch {
                throw .storage(.constraint(ConstraintName(kind: .storeInvariant, detail: "a room tag edit has no document key")))
            }
            _ = try await commands.submit(try RoomCommands.command(EditSharedDocumentCommand(keyed), lane: keyed.lane))
        }
    }
}

/// How the user's leave or declined invite ended.
nonisolated package enum DepartureEnd: Sendable, Equatable {
    /// The server took it: the account is no longer in the room.
    case left
    /// The server refused it; the account is still joined or invited.
    case refused(DepartureRefusal)
    /// It was withdrawn before the server answered, or nobody waits any more; a queued leave still completes by itself.
    case stoppedWaiting
}

/// Which departure the user asked for, which words what the window says of a refusal.
nonisolated package enum Departure: Sendable, Equatable {
    /// Room › Leave or `/leave` in a joined room.
    case leave
    /// The standing bar's Decline of an invite.
    case decline
}

/// Why the server refused a leave or a declined invite.
nonisolated package enum DepartureRefusal: Sendable, Equatable {
    /// `M_CANNOT_LEAVE_SERVER_NOTICE_ROOM`: the server keeps the account in its server notices room (`server_notices.md`).
    case serverNoticeRoom
    /// Any other failure, as the room forms word it.
    case other(RoomAdminFailure)
}

/// What reading an event's source found.
nonisolated package enum EventSourceReading: Sendable, Equatable {
    /// The stored JSON text.
    case source(String)
    /// The store holds no such event (it was evicted or never arrived).
    case notStored
    /// The store cannot be read now.
    case unreadable
}

/// The stored bytes of one event.
/// By event integer.
/// Binds the event.
nonisolated let eventSourceQuery: some StoreQuery<Parameters<EventNid>, [UInt8]> = SyncModule.query("SELECT raw FROM event WHERE event_nid = ?")

nonisolated enum ReactionTarget: Sendable, Equatable {
    case current([UInt8])
    case gone
    case unreadable
}

/// The effective version of a message that can still receive a reaction.
/// Runs on opening and confirming a picker.
/// One version or no row.
/// Binds the target and the unredacted state.
nonisolated private let reactionVersion: some StoreQuery<Parameters<EventNid, RedactionState>, [UInt8]> = SyncModule.query(
    "SELECT f.content_version FROM event AS e JOIN event_effective AS f USING (event_nid) WHERE e.event_nid = ? AND e.redaction = ?")

/// A removal the window queued (`RoomActions.redact`): its command's intent, its room and its redaction's transaction,
/// which a refusal is kept under.
nonisolated package struct SubmittedRemoval: Sendable, Equatable {
    let intent: IntentID
    let room: RoomId
    /// The redaction's transaction.
    let transaction: TransactionId
}

/// A removal sync refused: the refusal it keeps for the window's alert is in the store (`OutgoingRedactions.refusals`).
nonisolated private struct RemovalRefused: CommandEffect {
    let room: RoomId
    /// The account.
    let user: UserId
    /// The redaction's transaction.
    let transaction: TransactionId

    /// Whether `snapshot` holds the refusal.
    func holds(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        try OutgoingRedactions.refusals(in: room, account: user, in: snapshot).contains { $0.transaction == transaction }
    }
}
