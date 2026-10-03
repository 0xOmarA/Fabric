package import FabricCore
package import FabricProtocol
package import FabricStore

/// What the store knows about a room's encryption: the sticky tri-state of DC 9.4 (backbone 5.5; C62, C86,
/// C94).
///
/// There is no boolean anywhere on the path to a send: EI's single decision switches over these three cases,
/// and only `unencrypted` lets plaintext out. `encrypted` is never left: every observation that would weaken
/// it (a snapshot without the event, an invalid or redacted event) only records `downgrade`, which the room
/// shows as a warning. `observing(_:)` is the one transition function; `RoomEncryptionStore` persists its
/// result in `room_encryption`, where an absent row is `unknown`.
///
/// ```swift
/// switch facts.encryption(of: room, in: txn) {
/// case .unknown: ...                              // fetch m.room.encryption first (C86)
/// case .unencrypted(let confirmation): ...        // plaintext, confirmed by a complete snapshot
/// case .encrypted(let settings, let downgrade): ...
/// }
/// ```
package enum RoomEncryption: Sendable, Hashable {
    /// No authoritative source has been seen.
    case unknown
    /// A complete snapshot or the state endpoint showed no valid `m.room.encryption`.
    case unencrypted(confirmedBy: SnapshotRef)
    /// A valid `m.room.encryption` was seen; this case is never left.
    case encrypted(EncryptionSettings, downgrade: DowngradeObservation)

    /// The value after `observation`, by the table of DC 9.4.
    ///
    /// A valid event moves `unknown` and `unencrypted` to `encrypted`; an encrypted room keeps the settings of
    /// the first event it saw, so a later event with another algorithm cannot change what sends use. Evidence
    /// of absence confirms `unencrypted` only from `unknown` (a repeated confirmation keeps the first), and
    /// marks an encrypted room's downgrade. An invalid or redacted event makes an unencrypted room `unknown`
    /// again, because the confirmation it rested on no longer describes the current state.
    package func observing(_ observation: EncryptionObservation) -> RoomEncryption {
        switch (self, observation) {
        case (.unknown, .validEvent(let settings)), (.unencrypted, .validEvent(let settings)):
            .encrypted(settings, downgrade: .none)
        case (.encrypted, .validEvent):
            self
        case (.unknown, .confirmedAbsent(let confirmation)):
            .unencrypted(confirmedBy: confirmation)
        case (.unencrypted, .confirmedAbsent):
            self
        case (.encrypted(let settings, _), .confirmedAbsent), (.encrypted(let settings, _), .invalidOrRedacted):
            .encrypted(settings, downgrade: .encryptionStateMissingOrInvalid)
        case (.unknown, .invalidOrRedacted), (.unencrypted, .invalidOrRedacted):
            .unknown
        }
    }
}

/// The settings a room's first valid `m.room.encryption` event carried (DC 9.4).
package struct EncryptionSettings: Sendable, Hashable {
    /// The algorithm; an algorithm Fabric does not implement stays `unknown(raw)`, so EI refuses the send
    /// instead of choosing plaintext (EI 1.17).
    package let algorithm: EncryptionAlgorithm
    /// When an outbound Megolm session must be replaced: the limits the first event stated, kept in
    /// `room_encryption` from the moment the room became encrypted, so a later redaction of that event (which
    /// strips its content) leaves them unchanged.
    package let rotation: MegolmRotation
    /// The event the settings came from (`room_encryption.settings_event_nid`).
    package let event: EventNid

    /// Settings from their parts.
    package init(algorithm: EncryptionAlgorithm, rotation: MegolmRotation, event: EventNid) {
        self.algorithm = algorithm
        self.rotation = rotation
        self.event = event
    }

    /// The settings of a decoded content of `event`.
    package init(content: RoomEncryptionContent, event: EventNid) {
        self.init(algorithm: content.algorithm, rotation: MegolmRotation(content: content), event: event)
    }
}

/// The rotation limits of an encrypted room (`rotation_period_ms`, `rotation_period_msgs`).
package struct MegolmRotation: Sendable, Hashable {
    /// `rotation_period_ms`: a week when unspecified.
    package let period: RotationSetting
    /// `rotation_period_msgs`: 100 when unspecified.
    package let messages: RotationSetting

    /// Limits from their parts.
    package init(period: RotationSetting, messages: RotationSetting) {
        self.period = period
        self.messages = messages
    }

    /// The limits a decoded content states.
    package init(content: RoomEncryptionContent) {
        self.init(period: RotationSetting(content.rotationPeriodMs), messages: RotationSetting(content.rotationPeriodMsgs))
    }

    /// No limit specified: the spec defaults apply.
    package static let specDefaults = MegolmRotation(period: .specDefault, messages: .specDefault)
}

/// One rotation limit as the event stated it. EI validates and clamps the value when it rotates (EI 1.19).
package enum RotationSetting: Sendable, Hashable {
    /// The event did not state the limit, or stated it in a form that does not decode.
    case specDefault
    /// The integer the event stated.
    case declared(Int64)

    /// The setting of an optional content member or `room_encryption` rotation column.
    init(_ value: Int64?) {
        self = value.map(RotationSetting.declared) ?? .specDefault
    }

    /// The value of the `room_encryption` rotation column: the declared integer, NULL for the spec default.
    var stored: Int64? {
        switch self {
        case .specDefault: nil
        case .declared(let value): value
        }
    }
}

/// The authoritative evidence behind `unencrypted` (backbone 5.5 `SnapshotRef`): which source confirmed the
/// absence of `m.room.encryption`, and in which commit.
package struct SnapshotRef: Sendable, Hashable {
    /// The source.
    package let evidence: EncryptionEvidence
    /// The commit that recorded it.
    package let commit: CommitSeq

    /// A confirmation from its parts.
    package init(evidence: EncryptionEvidence, commit: CommitSeq) {
        self.evidence = evidence
        self.commit = commit
    }
}

/// One observation the encryption state machine consumes (DC 9.4's rows).
package enum EncryptionObservation: Sendable, Hashable {
    /// A valid `m.room.encryption` with state key `""`, from any source, the timeline included.
    case validEvent(EncryptionSettings)
    /// A complete snapshot without the key, or `GET /state/m.room.encryption/` answered 404.
    case confirmedAbsent(SnapshotRef)
    /// The room's `m.room.encryption` became invalid or was redacted.
    case invalidOrRedacted
}

/// What one observation did to a room's encryption state.
package enum EncryptionChange: Sendable, Hashable {
    /// The value stayed the same.
    case unchanged(RoomEncryption)
    /// The value moved.
    case changed(from: RoomEncryption, to: RoomEncryption)

    /// The value after the observation.
    package var current: RoomEncryption {
        switch self {
        case .unchanged(let value), .changed(_, let value): value
        }
    }
}
