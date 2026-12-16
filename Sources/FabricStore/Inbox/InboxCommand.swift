package import FabricCore

/// A command as a producer writes it into the inbox (backbone 4.2).
///
/// FabricStore stores the command's kind, lane and envelope without interpreting them: FabricWork owns the
/// meaning of kinds, lanes and payload versions, and decides what it can import (backbone 4.2, DC 5.6).
package struct InboxCommand: Sendable, Equatable {
    /// The command's identity; becomes the intent ID on import.
    package let id: CommandID
    /// The command kind (`CommandKindID` raw value, an open set).
    package let kind: InboxCommandKind
    /// The version of the kind's payload encoding.
    package let payloadVersion: PayloadVersion
    /// The lane, in FabricWork's `LaneKey` encoding.
    package let lane: InboxLane
    /// The command envelope (its `CommandOrigin` and the kind's payload) as plaintext JSON; sealed on write.
    package let envelope: [UInt8]
    /// The role of the writing process.
    package let origin: ProcessRole
    /// The trace carried through import.
    package let trace: TraceID
    /// When and by which build it was written (inbox version 2); nil only from a writer that has no clock to read.
    package let stamp: InboxStamp?

    /// A command from its parts.
    package init(
        id: CommandID, kind: InboxCommandKind, payloadVersion: PayloadVersion, lane: InboxLane, envelope: [UInt8],
        origin: ProcessRole, trace: TraceID, stamp: InboxStamp? = nil
    ) {
        self.id = id
        self.kind = kind
        self.payloadVersion = payloadVersion
        self.lane = lane
        self.envelope = envelope
        self.origin = origin
        self.trace = trace
        self.stamp = stamp
    }
}

/// When and by which build a command was written (inbox version 2, U-A-1): this Mac's wall clock, the machine's
/// continuous clock in its boot session (the clock a connectivity bound is judged on, so the act's wait runs from its
/// writing, not from its import), and the writing build's stamp. A row without one was written by a build before
/// version 2.
package struct InboxStamp: Sendable, Hashable {
    /// This Mac's wall clock, Unix milliseconds.
    package let wall: Int64
    /// The boot session of `continuous`; nil when it could not be read.
    package let boot: [UInt8]?
    /// The machine's continuous clock since boot, milliseconds; nil with `boot`.
    package let continuous: Int64?
    /// The writing build's stamp (the bundle's build ID).
    package let build: [UInt8]

    /// A stamp from its parts.
    package init(wall: Int64, boot: [UInt8]?, continuous: Int64?, build: [UInt8]) {
        self.wall = wall
        self.boot = boot
        self.continuous = continuous
        self.build = build
    }
}

/// One inbox row as read back, possibly written by another build.
package struct InboxRow: Sendable, Equatable {
    /// Arrival order; lane order within a lane.
    package let sequence: InboxSequence
    /// The command's identity.
    package let id: CommandID
    /// The kind, which this build may not know.
    package let kind: InboxCommandKind
    /// The payload version, which may be newer than this build writes.
    package let payloadVersion: PayloadVersion
    /// The lane.
    package let lane: InboxLane
    /// The unsealed envelope.
    package let envelope: [UInt8]
    /// The writing process's role, as that build named it.
    package let origin: InboxOrigin
    /// The trace.
    package let trace: TraceID
    /// When and by which build it was written; nil for a row a build before inbox version 2 wrote.
    package let stamp: InboxStamp?
}

/// An inbox row, or the reason it cannot be read; an unreadable row is never treated as absent (C26).
package enum InboxEntry: Sendable, Equatable {
    /// The row decoded and unsealed.
    case readable(InboxRow)
    /// The row exists but its envelope or a column failed to decode.
    case unreadable(InboxSequence, CommandID, RowLocation)
}

/// What appending a command did.
package enum InboxAppend: Sendable, Equatable {
    /// The command is in the inbox at this position.
    case appended(InboxSequence)
    /// A row with the same command ID was already there; nothing was written.
    case alreadyPresent
}

/// The identity of one command (backbone 4.2, 7.4): 16 random bytes, logged `.public`.
package struct CommandID: Sendable, Hashable, PublicLogValue {
    /// The bytes.
    package let bytes: [UInt8]

    /// Validates 16 bytes.
    package init(bytes: [UInt8]) throws(IdentifierLengthError) {
        guard bytes.count == 16 else {
            throw .wrongLength(bytes.count)
        }
        self.bytes = bytes
    }

    /// A new random command ID.
    package static func random() -> CommandID {
        CommandID(validated: RandomBytes.sixteen())
    }

    /// The 32 lower-case hex digits.
    package var description: String { Hexadecimal.encode(bytes) }

    /// Wraps bytes known to be valid.
    private init(validated bytes: [UInt8]) {
        self.bytes = bytes
    }
}

/// A command kind's raw identifier (`CommandKindID` in FabricWork), stored as text.
package struct InboxCommandKind: Sendable, Hashable {
    /// The raw value, such as `sync.sendRoomEvent`.
    package let rawValue: String

    /// A kind identifier.
    package init(_ rawValue: String) {
        self.rawValue = rawValue
    }
}

/// The version of a payload encoding: a positive integer bumped whenever the payload or steps change
/// (backbone 4.2, attack R3-INTEGRITY-10).
package struct PayloadVersion: Sendable, Hashable, Comparable {
    /// The version number.
    package let value: Int64

    /// Validates a positive version.
    package init(_ value: Int64) throws(SchemaVersionError) {
        guard value >= 1 else {
            throw .notPositive(value)
        }
        self.value = value
    }

    /// Orders by number.
    package static func < (lhs: PayloadVersion, rhs: PayloadVersion) -> Bool { lhs.value < rhs.value }
}

/// A command's lane in the inbox (`command.lane`, NULL for independent commands).
package enum InboxLane: Sendable, Hashable {
    /// No ordering constraint.
    case independent
    /// Serial with other commands of this lane key (FabricWork's `LaneKey` encoding).
    case serial(String)
}

/// The role a writing process recorded; an older build reads a role it does not know as `unknown`, never as
/// a default (backbone 3.8).
package enum InboxOrigin: Sendable, Hashable {
    /// A role this build knows.
    case role(ProcessRole)
    /// A role a newer build wrote.
    case unknown(String)
}

/// The position of a row in the inbox (`command.seq`).
package struct InboxSequence: Sendable, Hashable, Comparable {
    /// The sequence number.
    package let value: Int64

    /// A position.
    package init(value: Int64) {
        self.value = value
    }

    /// Orders by arrival.
    package static func < (lhs: InboxSequence, rhs: InboxSequence) -> Bool { lhs.value < rhs.value }
}
