package import FabricCore

/// How much a decrypted message can be trusted; computed at read time by `TrustGraph` from the session's
/// provenance, the sender recorded at decryption and the current trust inputs (EI 1.23, E4), never stored.
///
/// Readers re-query on `trust` or `decryption` change records, so a verification, an identity change, a
/// deleted device or a better copy of a session shows on the next read (Law 4; backup report modes 5 and 10).
///
/// ```swift
/// let shield = try TrustReader(device: own).authenticity(of: decrypted, sentBy: sender, in: snapshot)
/// ```
package enum MessageAuthenticity: Sendable, Equatable {
    /// Direct session from a device cross-signed by a verified user (or an own trusted device).
    case verified
    /// Direct session from a device cross-signed by a pinned, unverified user.
    case crossSignedUnverifiedUser
    /// Direct session from a device of a user who publishes no identity (legacy client).
    case identitylessDevice
    /// Direct session from a device its owner did not cross-sign, or whose list does not name it yet; shown
    /// collapsed with a warning (spec line 68).
    case notCrossSigned
    /// Session from backup, import or a forward: authenticity cannot be guaranteed.
    case unauthenticatedSource(SessionProvenance)
    /// Session received in a history bundle: "keys shared by" the inviter (S6).
    case sharedByInviter(UserId)
    /// The sending device no longer exists; the recorded keys identify it.
    case deletedDevice(SenderEvidence)
    /// The session belongs to another user's device (bridge impersonation warning).
    case otherUsersDevice(UserId)
    /// The sender's identity changed after this message was received and the change is not acknowledged.
    case senderIdentityChanged
}
