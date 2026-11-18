package import FabricCore
package import FabricE2EE
package import FabricStore

/// Where the ledger reads the authenticity of a decrypted message (EI 1.23 `MessageAuthenticity`) inside its
/// transaction, so a message notification carries the two exceptions PN 1.7.10's content table names (CR-W7-22).
///
/// ```swift
/// let source = StoredMessageAuthenticity(device: context.own)
/// let configuration = LedgerConfiguration(..., authenticity: source)
/// ```
package protocol MessageAuthenticitySource: Sendable {
    /// The authenticity of `event`'s stored decryption as sent by `sender`, or `nil` when the event has no decrypted
    /// payload (not encrypted, not decrypted yet, or undecryptable).
    func authenticity(of event: EventNid, sentBy sender: UserId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> MessageAuthenticity?

    /// Whether `event`'s authenticity is `notCrossSigned` only for now, because `sender`'s device list is still being
    /// fetched (EI 1.14): the ledger holds the message's present (live, or a catch-up grant) or its placeholder's update
    /// for the list instead of posting the sentence for good (PN 1.7.6, 1.7.10).
    func awaitsSenderDevices(of event: EventNid, sentBy sender: UserId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool
}

extension MessageAuthenticitySource {
    /// A source that follows no device lists (a store without EI's module) has none to wait for.
    package func awaitsSenderDevices(of event: EventNid, sentBy sender: UserId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        false
    }
}

/// The production source: EI's stored decryption result (`DecryptedPayloadReader`) evaluated by `TrustGraph` in the
/// ledger's own transaction, as the transcript's shield evaluates it in a snapshot (`TrustReader`).
package struct StoredMessageAuthenticity: MessageAuthenticitySource {
    /// The account's device, for the trust of its own user's devices.
    private let device: OwnDevice
    /// EI's reader.
    private let reader = DecryptedPayloadReader()

    /// A source for `device`'s account.
    package init(device: OwnDevice) {
        self.device = device
    }

    /// The authenticity of `event`'s stored decryption.
    package func authenticity(of event: EventNid, sentBy sender: UserId, in txn: borrowing WriteTransaction) throws(StoreFailure)
        -> MessageAuthenticity?
    {
        guard case .decrypted(let decrypted) = try reader.read(event, in: txn) else {
            return nil
        }
        return try TrustGraph.authenticity(of: decrypted, sentBy: sender, own: device, in: txn)
    }

    /// Whether the stored decryption reads as `notCrossSigned` while the sender's list waits for a query. The list's
    /// state is read first: it is one row, and settled for almost every sender, so the authenticity (the payload, the
    /// device and identity rows, a signature check) is evaluated only for a sender whose list waits.
    package func awaitsSenderDevices(of event: EventNid, sentBy sender: UserId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        guard try TrustGraph.isListAwaitingQuery(of: sender, in: txn) else {
            return false
        }
        return try authenticity(of: event, sentBy: sender, in: txn) == .notCrossSigned
    }
}

/// The authenticity a message notification carries (PN 1.7.10's content table; DESIGN 3.27; owner decision 16, answer
/// 5): PN's ordinary body, a warning that another user's device created the session (a bridge encrypting for its
/// users; spec `end_to_end_encryption.md` lines 81 to 91), or a sender's device its owner has not cross-signed, whose
/// message is never previewed.
package enum NotificationAuthenticity: Sendable, Equatable {
    /// Every authenticity but the two below (`verified`, `crossSignedUnverifiedUser`, `identitylessDevice` by EI 1.23's
    /// split, `unauthenticatedSource`, `sharedByInviter`, `deletedDevice`, `senderIdentityChanged`), and clear events.
    case standard
    /// The session was created by this user's cross-signed device (`MessageAuthenticity.otherUsersDevice`).
    case otherUsersDevice(SessionOwner)
    /// The sending device is not cross-signed by its owner (`MessageAuthenticity.notCrossSigned`).
    case notCrossSigned
    /// The message arrived in clear in a room this Mac knows to be encrypted (`ClearArrival`): no device vouches for it.
    case sentInClear

    /// The stricter of two: a message whose original or shown edit is from an unverified device is never previewed,
    /// and one carried by another user's session warns, the original's owner named first.
    func combined(with other: NotificationAuthenticity) -> NotificationAuthenticity {
        switch (self, other) {
        case (.notCrossSigned, _), (_, .notCrossSigned): .notCrossSigned
        case (.sentInClear, _), (_, .sentInClear): .sentInClear
        case (.otherUsersDevice, _): self
        case (.standard, _): other
        }
    }
}

/// The user whose device created the session of a message another user sent: named in the warning by DC's label for
/// them when W14.14's presenter can show it safely, and always identifiable by user ID.
package struct SessionOwner: Sendable, Equatable {
    /// DC's label for the owner in the room, or the user ID while no name is known.
    package let label: SenderLabel
    /// The owner's user ID.
    package let user: UserId

    /// An owner from its parts.
    package init(label: SenderLabel, user: UserId) {
        self.label = label
        self.user = user
    }
}

/// The authenticity a posted text carries, for its updates (PN 1.7.10, CR-W7-22).
extension NotificationText {
    /// The posted text's authenticity: kept by an update of a message, and fresh for any other text (a placeholder
    /// whose late decryption builds its first message text, or a text that names no message).
    var postedAuthenticity: AuthenticityBasis {
        switch self {
        case .message: .posted(.standard)
        case .messageViaOtherUsersDevice(_, _, let owner, _): .posted(.otherUsersDevice(owner))
        case .messageFromUnverifiedDevice: .posted(.notCrossSigned)
        case .messageNotEncrypted: .posted(.sentInClear)
        case .newMessage, .invite, .incomingCall, .callWaiting, .missedCall, .unsupportedCall, .summary, .activity, .verificationRequest,
            .responseNotSent, .quarantinedActivity:
            .fresh
        }
    }
}
