package import FabricCore
internal import FabricStore
package import FabricSync
internal import FabricWork
internal import os

/// A room opening clears its unread flag and records the opening. Read receipts use the conversation
/// override or the account's current choice. Read markers follow. Each command carries the gate's own
/// evidence through the account's inbox on an independent lane.
package struct GateSubmission: ReceiptSink {
    /// Each account's inbox and readers.
    private let accounts: any ResponseSubmitters & AccountReaders
    /// Each conversation's Send Read Receipts switch as this process reads it.
    private let conversation: @Sendable (RoomId, AccountKey) -> Bool?

    /// A submission through `accounts`, reading each conversation's switch through `conversation`.
    package init(
        accounts: any ResponseSubmitters & AccountReaders, conversation: @escaping @Sendable (RoomId, AccountKey) -> Bool?
    ) {
        self.accounts = accounts
        self.conversation = conversation
    }

    package func gateDecided(_ decision: GateDecision) async {
        await submit(decision) { _ in }
    }

    /// Submits one evaluation's decision; `written` hears each command after its submission.
    package func submit(_ decision: GateDecision, written: (GateWrite) -> Void) async {
        if let opened = decision.openedRoom {
            await submit(SetMarkedUnreadCommand(room: opened.room, flag: .no), account: opened.account)
            await submit(RoomOpenedCommand(room: opened.room), account: opened.account)
            written(.roomOpened(opened.account, opened.room))
        }
        for target in decision.receipts {
            let thread: MarkerThread =
                switch target.thread {
                case .main: .main
                case .thread(let root): .thread(root: root)
                }
            let receipt = await ReceiptKindRule.kind(conversation: conversation(target.event.room, target.account)) {
                await accounts.readers(for: target.account)
            }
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
