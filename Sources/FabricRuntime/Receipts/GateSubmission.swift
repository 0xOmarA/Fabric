package import FabricCore
internal import FabricStore
package import FabricSync
internal import FabricWork
internal import os

/// The one way a receipt gate's decision reaches the accounts' inboxes (PN 1.11.3), shared by every `ReceiptSink`: the
/// app's (`InboxReceipts`) and the test host's, so a host test proves what the app sends instead of a copy of it. A room
/// the user opened resets its marked-unread flag (`setMarkedUnread(room, false)`) and records the opening
/// (`sync.roomOpened`, DC 16); each receipt becomes DC's mark-read command, of the type `ReceiptKindRule` gives for the
/// conversation's Send Read Receipts switch (`conversation`) and, where it was never turned, the account's choice read at
/// the moment of reading; each read-marker move becomes DC's `setFullyRead`. All go to the account's inbox on an
/// independent lane with the gate's own evidence, in that order; `written` hears each, after its submission.
///
/// ```swift
/// let submission = GateSubmission(accounts: runtime.accounts) { room, account in switches.value(of: room, account) }
/// await submission.submit(decision)
/// ```
package struct GateSubmission: Sendable {
    /// Each account's inbox and readers.
    private let accounts: any ResponseSubmitters & AccountReaders
    /// Each conversation's Send Read Receipts switch as this process reads it.
    private let conversation: @Sendable (RoomId, AccountKey) -> ConversationReceiptSwitch

    /// A submission through `accounts`, reading each conversation's switch through `conversation`.
    package init(
        accounts: any ResponseSubmitters & AccountReaders, conversation: @escaping @Sendable (RoomId, AccountKey) -> ConversationReceiptSwitch
    ) {
        self.accounts = accounts
        self.conversation = conversation
    }

    /// Submits one evaluation's decision; `written` hears each command after its submission.
    package func submit(_ decision: GateDecision, written: (GateWrite) -> Void = { _ in }) async {
        if let opened = decision.openedRoom {
            await submit(SetMarkedUnreadCommand(room: opened.room, flag: .no), account: opened.account)
            await submit(RoomOpenedCommand(room: opened.room), account: opened.account)
            written(.roomOpened(opened.account, opened.room))
        }
        let resolver = StoreDestinationResolver(readers: accounts)
        for target in decision.receipts {
            let thread: MarkerThread =
                switch target.thread {
                case .main: .main
                case .thread(let root): .thread(root: root)
                }
            let receipt = await kind(in: target.event.room, of: target.account, resolver: resolver)
            await submit(
                MarkReadCommand(room: target.event.room, event: target.event.event, thread: thread, receipt: receipt, evidence: target.evidence),
                account: target.account)
            written(.receipt(target.account, target.event, receipt))
        }
        for move in decision.readMarkers {
            await submit(SetFullyReadCommand(room: move.event.room, event: move.event.event), account: move.account)
            written(.readMarker(move.account, move.event))
        }
    }

    /// The type of a receipt in `room` of `account` by `ReceiptKindRule`; the account's choice is read only where the
    /// conversation's switch was never turned.
    private func kind(in room: RoomId, of account: AccountKey, resolver: StoreDestinationResolver) async -> OwnReceiptKind {
        let switched = conversation(room, account)
        guard case .untouched = switched else {
            return ReceiptKindRule.kind(conversation: switched, account: nil)
        }
        return ReceiptKindRule.kind(conversation: .untouched, account: await resolver.receiptKind(of: account))
    }

    /// Writes `payload` to `account`'s inbox on an independent lane; a failure is logged and the gate decides again later.
    private func submit<Payload: CommandPayload>(_ payload: Payload, account: AccountKey) async {
        do {
            let command = try Command(payload, lane: .independent, origin: .ui)
            guard case .submitter(let submitter) = await accounts.submitter(for: account) else {
                Log.ui.error("a receipt found no inbox for its account")
                return
            }
            _ = try await submitter.submit(command)
        } catch {
            Log.ui.error("a receipt could not be recorded: \(cases: error)")
        }
    }
}

/// One command a `GateSubmission` submitted.
package enum GateWrite: Sendable, Equatable {
    /// The opening of a room: its marked-unread reset and `sync.roomOpened`.
    case roomOpened(AccountKey, RoomId)
    /// A receipt for this event, of this type.
    case receipt(AccountKey, EventKey, OwnReceiptKind)
    /// A read-marker move to this event.
    case readMarker(AccountKey, EventKey)
}
