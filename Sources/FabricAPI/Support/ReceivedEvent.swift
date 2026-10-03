package import FabricJSON
package import FabricProtocol

/// A room event in a response, kept lenient: decoding never fails the response that carries it, a malformed
/// event stays inert with its exact bytes (C47). It is the type the generated models use for the spec's
/// `ClientEvent`, so every endpoint that returns events shares one decoder.
package struct ReceivedEvent: JSONCodable, Equatable {
    /// The event, valid or kept inert with its bytes and the reason it failed.
    package let event: Decoded<TimelineEvent>

    /// Wraps an already decoded event.
    package init(event: Decoded<TimelineEvent>) {
        self.event = event
    }

    /// Decodes an event that carries its own `room_id`; the result is never an error.
    package init(json: JSONView) throws(JSONDecodingError) {
        event = TimelineEvent.decode(json, room: .envelope)
    }

    /// The event's own bytes parsed again. The bytes come from a document that parsed once, so parsing
    /// them again succeeds; only nesting beyond the materialisation depth limit of FabricJSON yields
    /// `null`, which no server response approaches.
    package func jsonValue() -> JSONValue {
        (try? event.raw.document().root.value()) ?? .null
    }
}
