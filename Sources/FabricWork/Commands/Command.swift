package import FabricCore
package import FabricJSON
package import FabricStore

/// Stable identifier of a command kind, stored in `command.kind` (an open set: a row of a kind this build does
/// not know stays in the inbox until a build that knows it imports it, backbone 4.2).
package struct CommandKindID: Sendable, Hashable, PublicLogValue {
    /// Raw value, `<owner>.<name>`, such as `sync.sendRoomEvent`.
    package let rawValue: String

    /// An identifier from its raw value.
    package init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    /// The raw value; kind identifiers are Fabric constants and log `.public`.
    package var description: String { rawValue }
}

/// The typed payload of one command kind, encoded into the sealed envelope (backbone 4.2).
///
/// Every build keeps the decoders of every version it can still meet (DC 5.6), declared in its handler's
/// `payloadVersions`; a producer writes the lowest version that expresses the payload (`writtenPayloadVersion`),
/// `payloadVersions.current` unless the payload names a lower one, so an older build that reads that version imports it.
package protocol CommandPayload: WrittenVersionPayload, Sendable, Equatable, JSONCodable {
    /// The kind this payload belongs to.
    static var kind: CommandKindID { get }
    /// The versions of this payload's encoding.
    static var payloadVersions: DeclaredPayloadVersions { get }
}

extension CommandPayload {
    /// A command with one encoding is written and read at v1. Later versions require an explicit declaration.
    package static var payloadVersions: DeclaredPayloadVersions { .firstOnly }
}

/// A user or agent action as a producer submits it (backbone 4.1, 4.3).
///
/// ```swift
/// let command = try Command(SendText(room: room, body: text, txnId: .generate()), lane: .serial(.room(room)), origin: .ui)
/// let receipt = try await submitter.submit(command)
/// ```
package struct Command: Sendable, Equatable {
    /// The command's identity; becomes the intent ID on import.
    package let id: CommandID
    /// The kind.
    package let kind: CommandKindID
    /// The version of the payload encoding.
    package let payloadVersion: PayloadVersion
    /// The lane, which the importer uses to keep order behind a command of an unknown kind.
    package let lane: Lane
    /// Where the command came from.
    package let origin: CommandOrigin
    /// The kind's payload in JSON.
    package let payload: JSONValue
    /// The trace carried through import.
    package let trace: TraceID

    /// A new command of a typed payload at the version it names, else its current version, with a fresh identity and
    /// trace.
    package init<Payload: CommandPayload>(_ payload: Payload, lane: Lane, origin: CommandOrigin)
        throws(PayloadVersionRangeError)
    {
        self.init(
            id: CommandID.random(), kind: Payload.kind,
            payloadVersion: try PayloadVersionRange(Payload.payloadVersions).written(payload.writtenPayloadVersion), lane: lane, origin: origin,
            payload: payload.jsonValue(), trace: TraceID.random())
    }

    /// A command from its parts (tests and producers that build the payload JSON themselves).
    package init(
        id: CommandID, kind: CommandKindID, payloadVersion: PayloadVersion, lane: Lane, origin: CommandOrigin,
        payload: JSONValue, trace: TraceID
    ) {
        self.id = id
        self.kind = kind
        self.payloadVersion = payloadVersion
        self.lane = lane
        self.origin = origin
        self.payload = payload
        self.trace = trace
    }

    /// The inbox row of this command written by a process of `role`, stamped `stamp`.
    package func inboxCommand(writtenBy role: ProcessRole, stamp: InboxStamp? = nil) -> InboxCommand {
        InboxCommand(
            id: id, kind: InboxCommandKind(kind.rawValue), payloadVersion: payloadVersion,
            lane: lane.storedText.map(InboxLane.serial) ?? .independent,
            envelope: CommandEnvelope(origin: origin, payload: payload).encoded(), origin: role, trace: trace, stamp: stamp)
    }
}

/// What a submission recorded (returned after the inbox commit).
package struct CommandReceipt: Sendable, Equatable {
    /// The command's identity.
    package let id: CommandID
    /// Where the inbox put it, or that a row with this identity was already there.
    package let placement: InboxAppend

    /// A receipt from its parts.
    package init(id: CommandID, placement: InboxAppend) {
        self.id = id
        self.placement = placement
    }
}

/// Records actions from any process into the inbox; returns after the inbox commit (backbone 4.3).
package protocol CommandSubmitter: Sendable {
    /// Durably records a command.
    func submit(_ command: Command) async throws(CommandSubmitFailure) -> CommandReceipt
}

/// Why a command could not be recorded; the UI keeps the user's input (backbone 5.2, ES 1.8.6).
package enum CommandSubmitFailure: Error, Sendable, Equatable {
    /// The disk is full; nothing was written.
    case diskFull
    /// The sealing key is not available now; nothing was written.
    case sealingKeyUnavailable(Unavailability)
    /// Any other storage failure of the inbox; nothing was written.
    case storage(StoreFailure)

    /// The failure of an inbox write.
    package init(_ failure: StoreFailure) {
        switch failure {
        case .diskFull: self = .diskFull
        case .sealingKeyUnavailable(let reason): self = .sealingKeyUnavailable(reason)
        case .fenced, .positionMoved, .io, .busy, .corrupt, .corruptRow, .corruptProjection, .schemaTooNew,
            .constraint, .projectionOrder:
            self = .storage(failure)
        }
    }
}

/// The plaintext of `command.payload` before sealing: the origin and the kind's payload (backbone 4.2).
///
/// JSON form `{"origin": <CommandOrigin>, "payload": <kind payload>}`.
package struct CommandEnvelope: Sendable, Equatable {
    /// Where the command came from.
    package let origin: CommandOrigin
    /// The kind's payload.
    package let payload: JSONValue

    /// The bytes sealed into the inbox row.
    package func encoded() -> [UInt8] {
        let value: JSONValue = ["origin": origin.jsonValue(), "payload": payload]
        return value.encoded()
    }

    /// Decodes envelope bytes into the origin and a view of the payload.
    package static func decode(_ bytes: [UInt8]) throws(JSONDecodingError) -> DecodedCommandEnvelope {
        let document: JSONDocument
        do {
            document = try JSONDocument.parse(bytes)
        } catch {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "work.commandEnvelope.grammar")))
        }
        let root = document.root
        return DecodedCommandEnvelope(
            origin: try root.decode(CommandOrigin.self, at: "origin"), payload: try root.member("payload"))
    }
}

/// An envelope read from the inbox, its payload still a view for the kind's versioned decoder.
package struct DecodedCommandEnvelope: Sendable {
    /// Where the command came from.
    package let origin: CommandOrigin
    /// The kind's payload.
    package let payload: JSONView
}
