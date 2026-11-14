package import FabricCore
package import FabricRuntime
internal import FabricStore
package import FabricSync
internal import FabricWork
internal import os

/// The receipt gate's sink in the UI role (PN 1.11.3): a room the user opened resets its marked-unread flag through DC's
/// `setMarkedUnread(room, false)` (a no-op unless the flag is set) and records the opening for eviction's "rooms not
/// opened for 30 days" (`sync.roomOpened`, DC 16), each receipt the gate decides becomes DC's mark-read
/// command and each read-marker move DC's `setFullyRead`, written to the account's inbox with the gate's own evidence;
/// the owner sends them. The receipt kind is the conversation's Send Read Receipts switch where it was turned (DESIGN.md
/// 3.13.2), else the user's choice (`notify_prefs.receipt_visibility`), read at the moment of reading.
///
/// ```swift
/// let sink = InboxReceipts(accounts: runtime.accounts, conversations: parts.conversations)
/// let driver = ReceiptGateDriver(idle: SystemInputIdle(), clock: TimeSourceInstantClock(time), sink: sink)
/// ```
nonisolated package struct InboxReceipts: ReceiptSink {
    /// Each account's inbox and readers.
    private let accounts: ProcessAccounts
    /// Each conversation's Send Read Receipts switch.
    private let conversations: ConversationPreferences

    /// A sink submitting through `accounts`, each receipt of the type `conversations` and the account choose.
    package init(accounts: ProcessAccounts, conversations: ConversationPreferences) {
        self.accounts = accounts
        self.conversations = conversations
    }

    /// The type of a receipt in `room` of `account` by `ReceiptKindRule`: private where the conversation's Send Read
    /// Receipts is off, public where it is on, and the account's choice (`accountKind`, nil when unread) where it was
    /// never turned, private when that choice could not be read.
    package static func receiptKind(
        in room: RoomId, of account: AccountKey, conversations: ConversationPreferences, accountKind: () async -> OwnReceiptKind?
    ) async -> OwnReceiptKind {
        switch conversations.value(.readReceipts, of: room, account: account) {
        case false?: ReceiptKindRule.kind(conversation: .off, account: nil)
        case true?: ReceiptKindRule.kind(conversation: .on, account: nil)
        case nil: ReceiptKindRule.kind(conversation: .untouched, account: await accountKind())
        }
    }

    /// Submits one evaluation's decision.
    package func gateDecided(_ decision: GateDecision) async {
        if let opened = decision.openedRoom {
            await submit(SetMarkedUnreadCommand(room: opened.room, flag: .no), account: opened.account)
            await submit(RoomOpenedCommand(room: opened.room), account: opened.account)
        }
        let resolver = StoreDestinationResolver(readers: accounts)
        for target in decision.receipts {
            let thread: MarkerThread =
                switch target.thread {
                case .main: .main
                case .thread(let root): .thread(root: root)
                }
            let receipt = await Self.receiptKind(in: target.event.room, of: target.account, conversations: conversations) {
                await resolver.receiptKind(of: target.account)
            }
            await submit(
                MarkReadCommand(room: target.event.room, event: target.event.event, thread: thread, receipt: receipt, evidence: target.evidence),
                account: target.account)
        }
        for move in decision.readMarkers {
            await submit(SetFullyReadCommand(room: move.event.room, event: move.event.event), account: move.account)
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
