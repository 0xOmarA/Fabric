package import FabricCore
package import FabricJSON
internal import FabricMCP

/// Which file of an event a media handle names (agent access 4.8, 9).
package enum MediaFile: String, Sendable, Hashable {
    /// The attachment itself.
    case main
    /// The server's thumbnail of it.
    case thumbnail
}

/// What a media handle seals (agent access 4.8): the event, which file and, for an encrypted attachment, its encryption
/// info, so a read never needs the client to name an `mxc` URL. Possession is not authorisation: each read resolves
/// the event's room under the client's current grant.
package struct MediaReference: Sendable, Hashable, TokenState {
    /// The event that carries the attachment.
    package let event: EventId
    /// Which file.
    package let file: MediaFile
    /// The attachment's `EncryptedFile` object, when it is encrypted.
    package let encryption: JSONValue?

    /// A reference.
    package init(event: EventId, file: MediaFile, encryption: JSONValue?) {
        self.event = event
        self.file = file
        self.encryption = encryption
    }

    /// Decodes `{event, file, encryption?}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        guard let event = try? EventId(try json.decode(String.self, at: "event")), let file = MediaFile(rawValue: try json.decode(String.self, at: "file"))
        else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "agentAccess.mediaHandle")))
        }
        self.event = event
        self.file = file
        encryption = try json["encryption"]?.value()
    }

    /// Encodes `{event, file, encryption?}`.
    package func jsonValue() -> JSONValue {
        var object: JSONObject = ["event": .string(event.rawValue), "file": .string(file.rawValue)]
        if let encryption {
            object["encryption"] = encryption
        }
        return .object(object)
    }
}

/// Media handles (agent access 4.8): `m1.` sealed under the account's token key, bound to the client and the account,
/// so another client's or account's handle, or a tampered one, is `cursor_invalid`.
package enum MediaHandle {
    /// The handle of `reference` for the client and account of `tokens`.
    package static func seal(_ reference: MediaReference, tokens: AccessTokens) throws(ToolError) -> String {
        try tokens.seal(reference, for: .mediaHandle).text
    }

    /// The reference `text` seals for the client and account of `tokens`.
    package static func open(_ text: String, tokens: AccessTokens) throws(ToolError) -> MediaReference {
        try tokens.open(text, as: MediaReference.self, for: .mediaHandle)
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
            throw .tooLarge(bytes: size)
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
