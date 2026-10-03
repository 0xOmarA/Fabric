package import FabricCore
package import FabricJSON

/// The members every `m.call.*` content carries (spec `voip_events.md`, `call_event.yaml`).
///
/// `party_id` is optional here because version 0 events do not have one, and ES needs invites without it
/// to decode (ES 5.1).
package struct CallIdentity: Sendable, Hashable {
    /// The call the event belongs to.
    package var callId: CallID
    /// The version of the VoIP protocol the sender speaks.
    package var version: CallVersion
    /// The sender's party ID for this call; absent from version 0 events.
    package var partyId: String?

    /// A call identity.
    package init(callId: CallID, version: CallVersion = CallVersion.v1, partyId: String? = nil) {
        self.callId = callId
        self.version = version
        self.partyId = partyId
    }

    /// Reads the common members; `call_id` and `version` are required.
    package static func read(from fields: inout ContentFields) throws(JSONDecodingError) -> CallIdentity {
        CallIdentity(
            callId: try fields.required("call_id", as: CallID.self),
            version: try fields.required("version", as: CallVersion.self),
            partyId: fields.lenient("party_id", as: String.self))
    }

    /// Writes the common members.
    package func write(into writer: inout ContentWriter) {
        writer.write("call_id", callId)
        writer.write("version", version)
        writer.writeIfPresent("party_id", partyId)
    }
}

/// The `version` of a VoIP event, which senders write as a string or as a number.
///
/// The spec says any value other than `0` or `"1"`, the number `1` included, is treated as `"1"`, so the
/// wire value is kept as received and `protocolLevel` is the one place that interprets it (ES 5.1).
package struct CallVersion: JSONCodable, Sendable, Hashable {
    /// The version `"1"`, as a client sends it.
    package static let v1 = CallVersion(wireValue: .string("1"))

    /// The value as received, a JSON string or number.
    package let wireValue: JSONValue

    /// A version from a wire value.
    package init(wireValue: JSONValue) {
        self.wireValue = wireValue
    }

    /// Decodes a string or a number; any other JSON kind fails the item.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch json.kind {
        case .string, .number:
            wireValue = try json.value()
        case .null, .boolean, .object, .array:
            throw JSONDecodingError(.typeMismatch(expected: .string, found: json.kind))
        }
    }

    /// Encodes the wire value as received.
    package func jsonValue() -> JSONValue {
        wireValue
    }

    /// How a client treats events of this version.
    package var protocolLevel: CallProtocolLevel {
        switch wireValue {
        case .number(let number) where number.text == "0": .legacy
        case .null, .bool, .number, .string, .array, .object: .current
        }
    }
}

/// The protocol generation a `version` selects.
package enum CallProtocolLevel: Sendable, Hashable {
    /// Version 0: no `party_id`, no `m.call.select_answer`.
    case legacy
    /// Version `"1"` and every other value, which the spec says to treat the same.
    case current
}

/// An SDP offer or answer with its type (WebRTC `RTCSessionDescriptionInit`).
package struct SessionDescription: JSONCodable, Sendable, Hashable {
    /// Whether this is an offer or an answer.
    package var type: SessionDescriptionType
    /// The session description text.
    package var sdp: String
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A session description.
    package init(type: SessionDescriptionType, sdp: String, extensions: JSONObject = JSONObject()) {
        self.type = type
        self.sdp = sdp
        self.extensions = extensions
    }

    /// Decodes a session description; both members are required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        type = try fields.required("type", as: SessionDescriptionType.self)
        sdp = try fields.required("sdp", as: String.self)
        extensions = try fields.extensions()
    }

    /// Encodes the session description.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("type", type)
        writer.write("sdp", sdp)
        return writer.finish(extensions: extensions)
    }
}

/// The `type` of a session description.
package enum SessionDescriptionType: OpenStringEnum {
    /// `offer`.
    case offer
    /// `answer`.
    case answer
    /// A type WebRTC adds, such as `pranswer`.
    case unknown(String)

    /// The known types.
    package static var knownCases: [SessionDescriptionType] { [.offer, .answer] }

    /// The wire value.
    package var wireValue: String {
        switch self {
        case .offer: "offer"
        case .answer: "answer"
        case .unknown(let value): value
        }
    }
}

/// The `sdp_stream_metadata` object: what each WebRTC stream of a call is for, in the order sent.
package struct StreamMetadata: JSONCodable, Sendable, Hashable {
    /// The described streams.
    package var streams: [StreamDescription]

    /// A metadata object.
    package init(streams: [StreamDescription]) {
        self.streams = streams
    }

    /// Decodes the metadata; every stream needs a `purpose`.
    package init(json: JSONView) throws(JSONDecodingError) {
        var streams: [StreamDescription] = []
        for member in try json.members() {
            do {
                streams.append(try StreamDescription(streamId: member.key.rawValue, json: member.value))
            } catch {
                throw error.prefixed(with: .key(member.key))
            }
        }
        self.streams = streams
    }

    /// Encodes the metadata.
    package func jsonValue() -> JSONValue {
        let members = streams.map { JSONObject.Member(key: JSONKey($0.streamId), value: $0.jsonValue()) }
        return .object(JSONObject(members: members))
    }
}

/// The description of one stream in `sdp_stream_metadata`.
package struct StreamDescription: Sendable, Hashable {
    /// The WebRTC stream ID the description is stored under.
    package var streamId: String
    /// What the stream carries; a stream of an unknown purpose is ignored.
    package var purpose: StreamPurpose
    /// Whether the sender's audio is muted, when given.
    package var audioMuted: Bool?
    /// Whether the sender's video is muted, when given.
    package var videoMuted: Bool?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A stream description.
    package init(
        streamId: String, purpose: StreamPurpose, audioMuted: Bool? = nil, videoMuted: Bool? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.streamId = streamId
        self.purpose = purpose
        self.audioMuted = audioMuted
        self.videoMuted = videoMuted
        self.extensions = extensions
    }

    /// Decodes the description stored under `streamId`; `purpose` is required.
    package init(streamId: String, json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        self.streamId = streamId
        purpose = try fields.required("purpose", as: StreamPurpose.self)
        audioMuted = fields.lenient("audio_muted", as: Bool.self)
        videoMuted = fields.lenient("video_muted", as: Bool.self)
        extensions = try fields.extensions()
    }

    /// Encodes the description without its stream ID, which is the key it is stored under.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("purpose", purpose)
        writer.writeIfPresent("audio_muted", audioMuted)
        writer.writeIfPresent("video_muted", videoMuted)
        return writer.finish(extensions: extensions)
    }
}

/// The `purpose` of a stream.
package enum StreamPurpose: OpenStringEnum {
    /// `m.usermedia`: camera and microphone.
    case userMedia
    /// `m.screenshare`: a shared screen.
    case screenShare
    /// A purpose Fabric does not know; the stream is ignored.
    case unknown(String)

    /// The known purposes.
    package static var knownCases: [StreamPurpose] { [.userMedia, .screenShare] }

    /// The wire value.
    package var wireValue: String {
        switch self {
        case .userMedia: "m.usermedia"
        case .screenShare: "m.screenshare"
        case .unknown(let value): value
        }
    }
}
