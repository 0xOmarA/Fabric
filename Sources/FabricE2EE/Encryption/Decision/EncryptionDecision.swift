package import FabricCore
package import FabricJSON
internal import FabricProtocol
package import FabricStore

/// What may happen to one outgoing room event (EI 1.17): the single decision every content type and sender
/// path goes through (text, media, reactions, edits, replies, call signalling, verification; Law 18, C94).
///
/// | `RoomEncryption` | Decision |
/// |----------------------|----------|
/// | `encrypted`, `m.megolm.v1.aes-sha2` | `encrypt` |
/// | `encrypted`, any other algorithm | `refuse(.unsupportedAlgorithm(raw))` |
/// | `unencrypted(confirmedBy:)` | `plaintext` |
/// | `unknown` | `awaitState(.encryptionState)` |
///
/// `m.room.redaction` is `serverReadable` in every room: servers must read it to redact. `m.reaction` is
/// `serverReadable` where a message would be encrypted, and only in its bare form (`isBareAnnotation`: its content is
/// exactly `m.relates_to` with `rel_type` `m.annotation`, an `event_id` and a `key`, nothing else at any level); the
/// owner's report R19, 2026-11-17. Its target and key are in the clear relation in any case (the specification keeps
/// `m.relates_to` outside the ciphertext), so encrypting it hides only its type, and costs what other people see: the
/// default push rule `.m.rule.encrypted` notifies every member for it, where `.m.rule.reaction` silences `m.reaction`,
/// and a reaction taken back leaves a redacted `m.room.encrypted` that other clients draw as a deleted message. The
/// exception is about the reaction's form, not about whether the room may be written to: where a message waits
/// (`awaitState`) or is refused (`refuse`), a reaction waits or is refused the same way; and any other `m.reaction`
/// content takes a message's path. An encrypted reaction someone sent is still read. State events never reach the
/// decision (DC sends them through the state endpoints, which carry no `m.room.encrypted`).
///
/// | Event | `RoomEncryption` | Decision |
/// |-------|----------------------|----------|
/// | `m.room.redaction` | any | `serverReadable` |
/// | `m.reaction`, bare | `encrypted`, `m.megolm.v1.aes-sha2` | `serverReadable` |
/// | `m.reaction`, bare | any other | as a message |
/// | `m.reaction` with more, or its content not given | any | as a message |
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
    case plaintext(confirmedBy: SnapshotRef)
    /// The event is one servers must read (`m.room.redaction`) or a bare reaction where a message would be encrypted; it
    /// is sent in clear.
    case serverReadable(EventType)
    /// The room is encrypted with Megolm, under these limits.
    case encrypt(MegolmSettings)
    /// Encryption state is unknown; DC fetches `m.room.encryption` and the send waits for the observation.
    case awaitState(StateNeeded)
    /// Encrypted with an algorithm Fabric does not implement: the send fails visibly, never as plaintext.
    case refuse(EncryptionRefusal)

    /// The decision for an event of `eventType` with `content` (nil where the caller does not have it, which a reaction
    /// reads as a message) in a room whose encryption is `fact`: the room's fact first, then the reaction's form.
    package static func of(_ fact: RoomEncryption, eventType: EventType, content: JSONObject? = nil) -> EncryptionDecision {
        guard eventType.rawValue != redactionType else {
            return .serverReadable(eventType)
        }
        let decision = forMessages(fact)
        guard eventType.rawValue == reactionType, case .encrypt = decision, let content, isBareAnnotation(content) else {
            return decision
        }
        return .serverReadable(eventType)
    }

    /// Whether an event of `wireType` with `content` may leave in clear into an encrypted room: a redaction, or a bare
    /// reaction (`isBareAnnotation`); nothing else. The last check before bytes leave reads this (`ClearSendGuard`).
    package static func goesInClear(_ wireType: EventType, content: JSONObject) -> Bool {
        switch wireType.rawValue {
        case redactionType: true
        case reactionType: isBareAnnotation(content)
        default: false
        }
    }

    /// Whether `content` is a reaction's bare form: exactly `m.relates_to`, holding exactly `rel_type` `m.annotation`, an
    /// `event_id` and a `key`, both strings; nothing else at any level.
    package static func isBareAnnotation(_ content: JSONObject) -> Bool {
        guard content.members.count == 1, case .object(let relation)? = content["m.relates_to"], relation.members.count == 3,
            relation["rel_type"] == .string("m.annotation"), case .string(_)? = relation["event_id"], case .string(_)? = relation["key"]
        else {
            return false
        }
        return true
    }

    /// The decision for a message event of any type that servers need not read, in a room whose encryption is
    /// `fact`; `prepareShares` re-checks it, since it is called for such events only.
    package static func forMessages(_ fact: RoomEncryption) -> EncryptionDecision {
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
                        limits: RotationLimits(period: parameters.rotation.period, messages: parameters.rotation.messages), downgrade: downgrade))
            case .olmV1, .unknown:
                return .refuse(.unsupportedAlgorithm(parameters.algorithm.wireValue))
            }
        }
    }

    /// The event type servers must be able to read.
    private static let redactionType = "m.room.redaction"
    /// The reaction's type, sent in clear in its bare form where a message would be encrypted.
    private static let reactionType = "m.reaction"
}

/// How an encrypted room's Megolm sessions are used (EI 1.19).
package struct MegolmSettings: Sendable, Hashable {
    /// When a session must be replaced.
    package let limits: RotationLimits
    /// Whether the room's encryption state went missing after it was seen (a warning; sends stay encrypted).
    package let downgrade: DowngradeObservation

    /// Settings from their parts.
    package init(limits: RotationLimits, downgrade: DowngradeObservation) {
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
    package init(period: RotationSetting, messages: RotationSetting) {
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
    private static func clamp(_ value: RotationSetting, default fallback: Int64, floor: Int64) -> Int64 {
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
