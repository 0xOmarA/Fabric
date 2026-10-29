package import FabricCore
package import FabricProtocol

/// The one rule of which encrypted history may be shared with people who join later (EI 1.30, S5; spec "Shareable
/// encryption sessions"): a session created while the room's history visibility is `shared` or `world_readable` (or
/// absent, whose spec default is `shared`) carries `shared_history`, and any other visibility, including one not
/// known yet, gives a session that is never shared, which can only share less.
///
/// The same rule decides the flag a new outbound session carries (`SharePrerequisites`, `PreparedSessionCheck`),
/// whether an invite shares a history bundle (`ShareHistoryKind`), and the room fact the details panel shows
/// (`display`, the spec's indication that encrypted messages may be shared with future members). The rotation on a
/// visibility change across that boundary (S5) keeps the active session's flag equal to the fact before any send.
///
/// ```swift
/// let flag = HistorySharingRule.sessions(under: visibility)                           // .shared or .notShared
/// let fact = HistorySharingRule.display(encryption: .encrypted, visibility: visibility)  // .sharedWithNewMembers
/// ```
package enum HistorySharingRule {
    /// The `shared_history` flag of a session created under `visibility`.
    package static func sessions(under visibility: Knowledge<HistoryVisibility>) -> SharedHistory {
        switch visibility {
        case .known(.shared), .known(.worldReadable), .confirmedAbsent: .shared
        case .known(.joined), .known(.invited), .known(.unknown), .unknown, .unavailable: .notShared
        }
    }

    /// What a room with `encryption` and `visibility` tells the user about sharing its encrypted history: shared with
    /// new members only when the room is encrypted and its sessions are shared; not shared in an unencrypted room or
    /// under a visibility that keeps history from new members; unknown while either input has not arrived.
    package static func display(encryption: HistorySharingEncryption, visibility: Knowledge<HistoryVisibility>) -> HistorySharingDisplay {
        switch (encryption, visibility) {
        case (.unencrypted, _):
            .notShared
        case (.unknown, _), (.encrypted, .unknown), (.encrypted, .unavailable):
            .unknown
        case (.encrypted, .known), (.encrypted, .confirmedAbsent):
            switch sessions(under: visibility) {
            case .shared: .sharedWithNewMembers
            case .notShared: .notShared
            }
        }
    }
}

/// Whether a room is encrypted, as the history-sharing fact reads it (DC 9.4's sticky state).
package enum HistorySharingEncryption: Sendable, Hashable {
    /// The room is encrypted.
    case encrypted
    /// The room is confirmed unencrypted.
    case unencrypted
    /// No authoritative source has been seen.
    case unknown
}

/// Whether a room's encrypted messages may be shared with people who join later (EI 1.30; DESIGN 3.13's encryption
/// row): the fact the room details read.
package enum HistorySharingDisplay: Sendable, Hashable {
    /// Unencrypted, or encrypted under a visibility that keeps history from new members (`joined`, `invited`, or one
    /// Fabric does not know).
    case notShared
    /// Encrypted, and its sessions carry `shared_history`, so an inviter's client may send them to a new member.
    case sharedWithNewMembers
    /// The room's encryption or history visibility has not arrived yet.
    case unknown
}
