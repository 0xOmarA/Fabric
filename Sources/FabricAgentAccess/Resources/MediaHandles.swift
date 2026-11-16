package import FabricCore
package import FabricJSON
package import FabricMCP
internal import Foundation

/// Which file of an event a media handle names (agent access 4.8, 9).
package enum MediaFile: String, Sendable, Hashable {
    /// The attachment itself.
    case main
    /// The sender's thumbnail of it.
    case thumbnail
}

/// What a media handle seals (agent access 4.8): the event, which file, the generation of the approval it was issued
/// under, and the agent start and expiry it lives until. It never carries the file's source: each read resolves the
/// event again from the account store under the client's current grant, so a redacted or hidden event is not read, and
/// the encryption key never leaves the store inside a handle. Possession is not authorisation.
package struct MediaReference: Sendable, Hashable, TokenState {
    /// The event that carries the attachment.
    package let event: EventId
    /// Which file.
    package let file: MediaFile
    /// The generation of the grant the handle was issued under (4.3): a handle of an earlier approval, or of one the
    /// user since changed, is not read.
    package let approval: Int64
    /// The agent start the handle was issued in (4.7's epoch bytes).
    package let epoch: [UInt8]
    /// Its expiry, as an offset from that start.
    package let expires: Duration

    /// A reference.
    package init(event: EventId, file: MediaFile, approval: Int64, epoch: [UInt8], expires: Duration) {
        self.event = event
        self.file = file
        self.approval = approval
        self.epoch = epoch
        self.expires = expires
    }

    /// Decodes `{event, file, approval, epoch, expires_ms}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        guard let event = try? EventId(try json.decode(String.self, at: "event")), let file = MediaFile(rawValue: try json.decode(String.self, at: "file")),
            let epoch = try? Base64URL.decode(try json.decode(String.self, at: "epoch"))
        else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "agentAccess.mediaHandle")))
        }
        self.event = event
        self.file = file
        self.epoch = Array(epoch)
        approval = try json.decode(Int64.self, at: "approval")
        expires = .milliseconds(WireNumber.milliseconds(try json.decode(Int64.self, at: "expires_ms")))
    }

    /// Encodes `{event, file, approval, epoch, expires_ms}`.
    package func jsonValue() -> JSONValue {
        let millis = expires.components.seconds.multipliedReportingOverflow(by: 1_000).partialValue
            .addingReportingOverflow(expires.components.attoseconds / 1_000_000_000_000_000).partialValue
        return [
            "event": .string(event.rawValue), "file": .string(file.rawValue), "approval": approval.jsonValue(),
            "epoch": .string(Base64URL.encode(Data(epoch))), "expires_ms": millis.jsonValue(),
        ]
    }
}

/// Media handles (agent access 4.8, 9): `m1.` sealed under the account's token key, bound to the client and the account,
/// so another client's or account's handle, or a tampered one, is `cursor_invalid`; one of another approval or agent
/// start, or past its hour, is `cursor_expired`.
package enum MediaHandle {
    /// How long a handle is read: an hour from the `read_messages` answer that gave it, within one agent start.
    package static let lifetime: Duration = .seconds(3_600)

    /// The handle of `file` of `event` for the client and account of `tokens`, issued under `grant` now.
    package static func issue(
        _ event: EventId, file: MediaFile, grant: AccessGrant, tokens: AccessTokens, clock: MediaHandleClock
    ) throws(ToolError) -> String {
        let reference = MediaReference(
            event: event, file: file, approval: grant.generation, epoch: clock.epoch.bytes, expires: clock.elapsed() + lifetime)
        return try seal(reference, tokens: tokens)
    }

    /// The handle of `reference` for the client and account of `tokens`.
    package static func seal(_ reference: MediaReference, tokens: AccessTokens) throws(ToolError) -> String {
        try tokens.seal(reference, for: .mediaHandle).text
    }

    /// The reference `text` seals for the client and account of `tokens`.
    package static func open(_ text: String, tokens: AccessTokens) throws(ToolError) -> MediaReference {
        try tokens.open(text, as: MediaReference.self, for: .mediaHandle)
    }

    /// The reference `text` seals, still valid under `grant` now: `cursor_expired` for a handle of another approval
    /// (the grant's generation moved: revoked and approved again, narrowed or changed), of an earlier agent start, or
    /// past its expiry.
    package static func open(_ text: String, tokens: AccessTokens, grant: AccessGrant, clock: MediaHandleClock) throws(ToolError) -> MediaReference {
        let reference = try open(text, tokens: tokens)
        guard reference.approval == grant.generation, reference.epoch == clock.epoch.bytes, reference.expires > clock.elapsed() else {
            throw .cursorExpired
        }
        return reference
    }

    /// The canonical URI of `handle` (agent access 9).
    package static func uri(of handle: String) -> String {
        "fabric://media/\(URITemplate.percentEncode(handle))"
    }
}

/// The agent start and clock media handles are issued and checked on (agent access 4.7, 4.8): the confirmations' epoch,
/// so no local instant leaves the process and every handle ends with the agent start that issued it.
package struct MediaHandleClock: Sendable {
    /// This agent start.
    package let epoch: AgentStartEpoch
    /// The clock the expiries run on.
    private let time: TimeSource

    /// The clock of the start `epoch`, read on `time`.
    package init(epoch: AgentStartEpoch, time: TimeSource) {
        self.epoch = epoch
        self.time = time
    }

    /// The time since the start.
    func elapsed() -> Duration {
        epoch.elapsed(on: time)
    }
}

/// The media read bound (agent access 9, 12.2): one media read at a time per process, at most `AccessLimits.mediaRead`
/// bytes each, so a read's footprint is bounded; a larger attachment is `too_large` with its size, and the next read
/// waits for the one running.
package actor MediaReadGate {
    /// Moved when a read ends, so a waiting read starts.
    private let ended = WakeSignal()
    /// Whether a read runs now.
    private var running = false

    /// A gate with no read running.
    package init() {}

    /// Runs `read` of an attachment of `size` bytes once no other read runs; a size over the bound is `too_large`
    /// before anything is read.
    package func read<Value: Sendable>(size: Int64, _ read: @Sendable () async throws(ToolError) -> Value) async throws(ToolError) -> Value {
        guard size <= Int64(AccessLimits.mediaRead) else {
            throw .attachmentTooLarge(bytes: size)
        }
        while running {
            let generation = ended.generation
            await ended.wait(since: generation)
        }
        running = true
        defer {
            running = false
            ended.notify()
        }
        return try await read()
    }

    /// Whether a read runs now.
    package var isReading: Bool {
        running
    }
}

/// A media resource URI as a result carries it (agent access 9, 15.4): `fabric://media/` and a sealed handle.
package struct MediaURIText: SchemaValue, Hashable {
    /// The URI.
    package let text: String

    /// The URI of `handle`.
    package init(_ handle: String) {
        text = MediaHandle.uri(of: handle)
    }

    /// Text read back.
    private init(text: String) {
        self.text = text
    }

    /// `string`.
    package static var schema: JSONSchema {
        JSONSchema(["type": "string", "description": "A fabric://media/ resource URI Fabric gave this client."])
    }

    /// Decodes a string (the kit reads outputs back).
    package init(schemaJSON: JSONView) throws(SchemaFault) {
        guard schemaJSON.kind == .string, let text = try? schemaJSON.string() else {
            throw .invalid(JSONPointer.root, .type(.string))
        }
        self.init(text: text)
    }

    /// The text.
    package func schemaJSON() -> JSONValue {
        .string(text)
    }
}

/// The `resource_link` blocks of a result (agent access 5.10, 7.6): one per media URI its structured content holds, so
/// bytes never appear inline and a model fetches a file only when it decides to. Each link is named with Fabric's
/// neutral word, never the file's own name (4.9).
package enum MediaLinks {
    /// The name every link carries.
    package static let name = "Attachment"
    /// The scheme and host of a media URI.
    static let prefix = "fabric://media/"

    /// The media URIs of `value`, in the order they appear: every `uri` member of a `media` object.
    package static func of(_ value: JSONValue) -> [String] {
        switch value {
        case .array(let items):
            return items.flatMap(of)
        case .object(let object):
            var found: [String] = []
            for member in object.members {
                if member.key == "media", case .object(let media) = member.value, case .string(let uri)? = media["uri"], uri.hasPrefix(prefix) {
                    found.append(uri)
                } else {
                    found += of(member.value)
                }
            }
            return found
        case .null, .bool, .number, .string:
            return []
        }
    }
}
