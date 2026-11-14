package import FabricSync

/// What a path that sends a read receipt knows of the conversation's own Send Read Receipts switch (DESIGN.md 3.13.2).
package enum ConversationReceiptSwitch: Sendable, Equatable {
    /// Turned on: public receipts in this conversation.
    case on
    /// Turned off: private receipts in this conversation.
    case off
    /// Never turned: the account's choice decides.
    case untouched
    /// This path cannot read the switch (it is kept where this process does not reach).
    case unreadable
}

/// The one rule for the type of every read receipt Fabric sends: private where the conversation's switch is off, public
/// where it is on, and the account's "Send read receipts" choice where it was never turned. Whatever cannot be read
/// counts as private: a switch this path cannot reach, or an account choice the store did not answer. A public receipt
/// reaches the other members, so it goes out only when the person's own settings say so (owner: nothing reaches others
/// that the person switched off).
///
/// ```swift
/// let receipt = ReceiptKindRule.kind(conversation: .unreadable, account: await resolver.receiptKind(of: account))
/// ```
package enum ReceiptKindRule {
    /// The receipt type for a conversation whose switch is `conversation` in an account whose choice is `account` (nil
    /// when it could not be read).
    package static func kind(conversation: ConversationReceiptSwitch, account: OwnReceiptKind?) -> OwnReceiptKind {
        switch conversation {
        case .off, .unreadable: .readPrivate
        case .on: .read
        case .untouched: account ?? .readPrivate
        }
    }
}
