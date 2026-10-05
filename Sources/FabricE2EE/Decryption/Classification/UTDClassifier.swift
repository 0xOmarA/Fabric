package import FabricCore
package import FabricCrypto
package import FabricProtocol

/// Why an event cannot be read (EI 1.20): a pure function of the stored facts about it.
///
/// The facts are the withheld notice for its session, the held copy's first index, our membership and the
/// room's history visibility when it was sent (DC's `membershipAt`), `identity_binding.device_since`, the key
/// backup's state for the session, and whether the sender device's Olm channel is being repaired. Precedence:
/// a held copy that starts too late, then a withheld notice, then the backup, then what the event's time and our
/// membership say, then a broken channel; only when membership and device age are both known and admit the
/// event is the key simply not received yet. Anything less certain is `unknown`, never a guess (backbone 5.5).
///
/// ```swift
/// let reason = UTDClassifier.classify(facts)
/// ```
package enum UTDClassifier {
    /// The reason the facts establish.
    package static func classify(_ facts: UTDFacts) -> UndecryptableReason {
        if case .ratchetedPast(let first) = facts.session {
            return .ratchetedPastIndex(firstKnown: first)
        }
        if let code = facts.withheld {
            return .withheld(code)
        }
        switch facts.backup {
        case .copyUnusable(let failure): return .backupCopyUnusable(failure)
        case .fetchPending: return .awaitingBackup
        case .noUsableBackup: break
        }
        if case .known(.notVisible) = facts.membership {
            return .sentBeforeJoin
        }
        if case .known(let since) = facts.deviceSince, facts.sentAt < since {
            return .sentBeforeThisDevice
        }
        if case .repairing = facts.channel {
            return .olmChannelBroken
        }
        guard case .known(.visible) = facts.membership, case .known = facts.deviceSince else {
            return .unknown
        }
        return .keyNotYetReceived
    }
}

/// The stored facts about one event that has no usable session copy.
package struct UTDFacts: Sendable, Equatable {
    /// What is held of the event's session.
    package let session: HeldSession
    /// The code of a withheld notice for the session, if one arrived.
    package let withheld: WithheldCode?
    /// Our membership when the event was sent.
    package let membership: Knowledge<MembershipAtEvent>
    /// When this device started receiving (`device_since`, the first committed sync batch).
    package let deviceSince: Knowledge<ServerInstant>
    /// The event's `origin_server_ts`.
    package let sentAt: ServerInstant
    /// The key backup's state for the session.
    package let backup: BackupForSession
    /// The sender device's Olm channel to this device.
    package let channel: OlmChannelHealth

    /// Facts from their parts.
    package init(
        session: HeldSession, withheld: WithheldCode?, membership: Knowledge<MembershipAtEvent>,
        deviceSince: Knowledge<ServerInstant>, sentAt: ServerInstant, backup: BackupForSession, channel: OlmChannelHealth
    ) {
        self.session = session
        self.withheld = withheld
        self.membership = membership
        self.deviceSince = deviceSince
        self.sentAt = sentAt
        self.backup = backup
        self.channel = channel
    }
}

/// What is held of an event's session.
package enum HeldSession: Sendable, Equatable {
    /// No copy.
    case absent
    /// A copy that starts after the event's index.
    case ratchetedPast(MessageIndex)
}

/// Whether a device's Olm channel to this device is being repaired (EI 1.15).
package enum OlmChannelHealth: Sendable, Equatable {
    /// No repair is in flight.
    case healthy
    /// An undecryptable Olm message from the device started a repair that is still in flight.
    case repairing
}
