package import FabricCore
internal import FabricProtocol

/// What may happen to one outgoing room event (EI 1.17): the single decision every content type and sender
/// path goes through (text, media, reactions, edits, replies, call signalling, verification; Law 18, C94).
///
/// | `RoomEncryptionFact` | Decision |
/// |----------------------|----------|
/// | `encrypted`, `m.megolm.v1.aes-sha2` | `encrypt` |
/// | `encrypted`, any other algorithm | `refuse(.unsupportedAlgorithm(raw))` |
/// | `unencrypted(confirmedBy:)` | `plaintext` |
/// | `unknown` | `awaitState(.encryptionState)` |
///
/// Two types are `serverReadable` in every room, and no other (`serverReadableTypes`): `m.room.redaction`, which servers
/// must read to redact; and `m.reaction` (the owner's report R19, 2026-11-17), whose target and key are in its clear
/// `m.relates_to` in any case (the specification requires the relation outside the ciphertext), so encrypting it hides
/// only its type and costs what other people see: the default push rule `.m.rule.encrypted` notifies every member for
/// it, where `.m.rule.reaction` silences `m.reaction`, and a reaction taken back leaves a redacted `m.room.encrypted`
/// that other clients cannot tell from a deleted message. Other clients send it in clear for the same reasons. An
/// encrypted reaction someone else sent is still read. State events never reach the decision (DC sends them through
/// the state endpoints, which carry no `m.room.encrypted`).
///
/// ```swift
/// switch EncryptionDecision.of(fact, eventType: type) {
/// case .encrypt(let settings): ...          // prepareShares, then encrypt
/// case .plaintext, .serverReadable: ...     // freeze the plaintext
/// case .awaitState: ...                     // DC fetches m.room.encryption first
/// case .refuse(let refusal): ...            // visible failure, never plaintext
/// }
/// ```
package enum EncryptionDecision: Sendable, Equatable {
    /// The room is confirmed unencrypted by a complete state snapshot.
    case plaintext(confirmedBy: PlaintextConfirmation)
    /// The event type is one of `serverReadableTypes` (`m.room.redaction`, `m.reaction`); it is sent in clear in any room.
    case serverReadable(EventType)
    /// The room is encrypted with Megolm, under these limits.
    case encrypt(MegolmSettings)
    /// Encryption state is unknown; DC fetches `m.room.encryption` and the send waits for the observation.
    case awaitState(StateNeeded)
    /// Encrypted with an algorithm Fabric does not implement: the send fails visibly, never as plaintext.
    case refuse(EncryptionRefusal)

    /// The decision for an event of `eventType` in a room whose encryption is `fact`.
    package static func of(_ fact: RoomEncryptionFact, eventType: EventType) -> EncryptionDecision {
        guard !serverReadableTypes.contains(eventType.rawValue) else {
            return .serverReadable(eventType)
        }
        return forMessages(fact)
    }

    /// The decision for a message event of any type that servers need not read, in a room whose encryption is
    /// `fact`; `prepareShares` re-checks it, since it is called for such events only.
    package static func forMessages(_ fact: RoomEncryptionFact) -> EncryptionDecision {
        switch fact {
        case .unknown:
            return .awaitState(.encryptionState)
        case .unencrypted(let confirmation):
            return .plaintext(confirmedBy: confirmation)
        case .encrypted(let parameters, let downgrade):
            switch parameters.algorithm {
            case .megolmV1:
                return .encrypt(
                    MegolmSettings(
                        limits: RotationLimits(period: parameters.period, messages: parameters.messages), downgrade: downgrade))
            case .olmV1, .unknown:
                return .refuse(.unsupportedAlgorithm(parameters.algorithm.wireValue))
            }
        }
    }

    /// The event types sent in clear in every room, each with its reason in the type's description; nothing else is.
    package static let serverReadableTypes: Set<String> = ["m.room.redaction", "m.reaction"]
}

/// How an encrypted room's Megolm sessions are used (EI 1.19).
package struct MegolmSettings: Sendable, Hashable {
    /// When a session must be replaced.
    package let limits: RotationLimits
    /// Whether the room's encryption state went missing after it was seen (a warning; sends stay encrypted).
    package let downgrade: EncryptionDowngrade

    /// Settings from their parts.
    package init(limits: RotationLimits, downgrade: EncryptionDowngrade) {
        self.limits = limits
        self.downgrade = downgrade
    }
}

/// The clamped rotation limits of a room (EI 1.19): what the room stated, kept inside bounds that a hostile or
/// mistaken state event cannot widen.
///
/// The spec defaults (one week, 100 messages) apply when the event states nothing. A stated period is held to
/// between one hour and one week, and a stated message count to between 1 and 100: rotating more often is
/// always safe, so a room may shorten either limit, never stretch a session past the defaults; the hour floor
/// keeps a room from making every message a new session by time alone.
package struct RotationLimits: Sendable, Hashable {
    /// Rotate once a session is this many milliseconds old on the homeserver's clock.
    package let periodMilliseconds: Int64
    /// Rotate once a session encrypted this many messages.
    package let messageLimit: Int64

    /// The limits for what a room stated.
    package init(period: DeclaredRotation, messages: DeclaredRotation) {
        periodMilliseconds = Self.clamp(period, default: Self.defaultPeriod, floor: Self.minimumPeriod)
        messageLimit = Self.clamp(messages, default: Self.defaultMessages, floor: 1)
    }

    /// The spec's default period: one week.
    package static let defaultPeriod: Int64 = 604_800_000
    /// The spec's default message count.
    package static let defaultMessages: Int64 = 100
    /// The shortest period honoured: one hour.
    package static let minimumPeriod: Int64 = 3_600_000

    /// A stated value held between `floor` and `default`; an unstated or non-positive value is the default.
    private static func clamp(_ value: DeclaredRotation, default fallback: Int64, floor: Int64) -> Int64 {
        switch value {
        case .specDefault:
            fallback
        case .declared(let stated):
            stated > 0 ? min(max(stated, floor), fallback) : fallback
        }
    }
}

/// What a send must wait for before it can be decided.
package enum StateNeeded: Sendable, Hashable {
    /// The room's `m.room.encryption` (DC fetches it from the state endpoint).
    case encryptionState
}

/// Why an encrypted room's send is refused.
package enum EncryptionRefusal: Sendable, Hashable {
    /// The room names an algorithm Fabric does not implement (its wire value).
    case unsupportedAlgorithm(String)
}
