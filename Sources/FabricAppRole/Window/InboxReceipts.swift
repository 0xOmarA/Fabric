package import FabricCore
package import FabricRuntime
package import FabricSync

/// The receipt gate's sink in the UI role (PN 1.11.3): a room the user opened resets its marked-unread flag through DC's
/// `setMarkedUnread(room, false)` (a no-op unless the flag is set) and records the opening for eviction's "rooms not
/// opened for 30 days" (`sync.roomOpened`, DC 16), each receipt the gate decides becomes DC's mark-read
/// command and each read-marker move DC's `setFullyRead`, written to the account's inbox with the gate's own evidence;
/// the owner sends them. The receipt kind is the conversation's Send Read Receipts switch where it was turned (DESIGN.md
/// 3.13.2), else the user's choice (`notify_prefs.receipt_visibility`), read at the moment of reading. The writing is the
/// runtime's `GateSubmission`, which the test host's sink shares, so a host test proves what the app sends.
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

    /// The conversation's Send Read Receipts switch as `ReceiptKindRule` reads it: off, on, or never turned.
    package static func receiptSwitch(of room: RoomId, account: AccountKey, conversations: ConversationPreferences) -> ConversationReceiptSwitch {
        switch conversations.value(.readReceipts, of: room, account: account) {
        case false?: .off
        case true?: .on
        case nil: .untouched
        }
    }

    /// The type of a receipt in `room` of `account` by `ReceiptKindRule`: private where the conversation's Send Read
    /// Receipts is off, public where it is on, and the account's choice (`accountKind`, nil when unread) where it was
    /// never turned, private when that choice could not be read.
    package static func receiptKind(
        in room: RoomId, of account: AccountKey, conversations: ConversationPreferences, accountKind: () async -> OwnReceiptKind?
    ) async -> OwnReceiptKind {
        switch receiptSwitch(of: room, account: account, conversations: conversations) {
        case .untouched: ReceiptKindRule.kind(conversation: .untouched, account: await accountKind())
        case let switched: ReceiptKindRule.kind(conversation: switched, account: nil)
        }
    }

    /// Submits one evaluation's decision through the shared submission (`GateSubmission`).
    package func gateDecided(_ decision: GateDecision) async {
        let conversations = conversations
        await GateSubmission(accounts: accounts) { room, account in
            Self.receiptSwitch(of: room, account: account, conversations: conversations)
        }.submit(decision)
    }
}
