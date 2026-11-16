package import FabricCore
package import FabricJSON

/// The content of an `m.call.invite` event.
package struct CallInviteContent: JSONCodable, Sendable, Hashable {
    /// The members every call event has.
    package var identity: CallIdentity
    /// The SDP offer.
    package var offer: SessionDescription
    /// How long the offer is valid, in milliseconds.
    package var lifetime: Int64
    /// The one user the call is for; absent means any member but the sender.
    package var invitee: UserId?
    /// What each stream of the offer is for, when the sender supports it.
    package var streamMetadata: StreamMetadata?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// An invite.
    package init(
        identity: CallIdentity, offer: SessionDescription, lifetime: Int64, invitee: UserId? = nil,
        streamMetadata: StreamMetadata? = nil, extensions: JSONObject = JSONObject()
    ) {
        self.identity = identity
        self.offer = offer
        self.lifetime = lifetime
        self.invitee = invitee
        self.streamMetadata = streamMetadata
        self.extensions = extensions
    }

    /// Decodes an invite; `offer` and `lifetime` are required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        identity = try CallIdentity.read(from: &fields)
        offer = try fields.required("offer", as: SessionDescription.self)
        lifetime = WireNumber.milliseconds(try fields.required("lifetime", as: Int64.self))
        invitee = fields.lenient("invitee", as: UserId.self)
        streamMetadata = fields.lenient("sdp_stream_metadata", as: StreamMetadata.self)
        extensions = try fields.extensions()
    }

    /// Encodes the invite.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        identity.write(into: &writer)
        writer.write("offer", offer)
        writer.write("lifetime", lifetime)
        writer.writeIfPresent("invitee", invitee)
        writer.writeIfPresent("sdp_stream_metadata", streamMetadata)
        return writer.finish(extensions: extensions)
    }
}

/// The content of an `m.call.answer` event.
package struct CallAnswerContent: JSONCodable, Sendable, Hashable {
    /// The members every call event has.
    package var identity: CallIdentity
    /// The SDP answer.
    package var answer: SessionDescription
    /// What each stream of the answer is for, when the sender supports it.
    package var streamMetadata: StreamMetadata?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// An answer.
    package init(
        identity: CallIdentity, answer: SessionDescription, streamMetadata: StreamMetadata? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.identity = identity
        self.answer = answer
        self.streamMetadata = streamMetadata
        self.extensions = extensions
    }

    /// Decodes an answer; `answer` is required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        identity = try CallIdentity.read(from: &fields)
        answer = try fields.required("answer", as: SessionDescription.self)
        streamMetadata = fields.lenient("sdp_stream_metadata", as: StreamMetadata.self)
        extensions = try fields.extensions()
    }

    /// Encodes the answer.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        identity.write(into: &writer)
        writer.write("answer", answer)
        writer.writeIfPresent("sdp_stream_metadata", streamMetadata)
        return writer.finish(extensions: extensions)
    }
}

/// The content of an `m.call.candidates` event.
package struct CallCandidatesContent: JSONCodable, Sendable, Hashable {
    /// The members every call event has.
    package var identity: CallIdentity
    /// The ICE candidates; one with an empty `candidate` ends the candidate list.
    package var candidates: [IceCandidate]
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A candidate batch.
    package init(identity: CallIdentity, candidates: [IceCandidate], extensions: JSONObject = JSONObject()) {
        self.identity = identity
        self.candidates = candidates
        self.extensions = extensions
    }

    /// Decodes a candidate batch; `candidates` is required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        identity = try CallIdentity.read(from: &fields)
        candidates = try fields.required("candidates", as: [IceCandidate].self)
        extensions = try fields.extensions()
    }

    /// Encodes the candidate batch.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        identity.write(into: &writer)
        writer.write("candidates", candidates)
        return writer.finish(extensions: extensions)
    }
}

/// One ICE candidate of an `m.call.candidates` event.
package struct IceCandidate: JSONCodable, Sendable, Hashable {
    /// The candidate line; empty means no more candidates will follow.
    package var candidate: String
    /// The media stream identification tag.
    package var sdpMid: String?
    /// The index of the media description the candidate belongs to.
    package var sdpMLineIndex: Int64?
    /// Members this type does not model, such as `usernameFragment`, kept verbatim.
    package var extensions: JSONObject

    /// A candidate.
    package init(
        candidate: String, sdpMid: String? = nil, sdpMLineIndex: Int64? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.candidate = candidate
        self.sdpMid = sdpMid
        self.sdpMLineIndex = sdpMLineIndex
        self.extensions = extensions
    }

    /// Decodes a candidate; `candidate` is required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        candidate = try fields.required("candidate", as: String.self)
        sdpMid = fields.lenient("sdpMid", as: String.self)
        sdpMLineIndex = fields.lenient("sdpMLineIndex", as: Int64.self).map(WireNumber.count)
        extensions = try fields.extensions()
    }

    /// Encodes the candidate.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("candidate", candidate)
        writer.writeIfPresent("sdpMid", sdpMid)
        writer.writeIfPresent("sdpMLineIndex", sdpMLineIndex)
        return writer.finish(extensions: extensions)
    }
}

/// The content of an `m.call.hangup` event.
package struct CallHangupContent: JSONCodable, Sendable, Hashable {
    /// The members every call event has.
    package var identity: CallIdentity
    /// Why the call ended; version 0 events may omit it.
    package var reason: CallHangupReason?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A hangup.
    package init(identity: CallIdentity, reason: CallHangupReason? = nil, extensions: JSONObject = JSONObject()) {
        self.identity = identity
        self.reason = reason
        self.extensions = extensions
    }

    /// Decodes a hangup.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        identity = try CallIdentity.read(from: &fields)
        reason = fields.lenient("reason", as: CallHangupReason.self)
        extensions = try fields.extensions()
    }

    /// Encodes the hangup.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        identity.write(into: &writer)
        writer.writeIfPresent("reason", reason)
        return writer.finish(extensions: extensions)
    }
}

/// The `reason` of an `m.call.hangup`.
package enum CallHangupReason: OpenStringEnum {
    /// `ice_timeout`.
    case iceTimeout
    /// `ice_failed`.
    case iceFailed
    /// `invite_timeout`.
    case inviteTimeout
    /// `user_hangup`.
    case userHangup
    /// `user_media_failed`.
    case userMediaFailed
    /// `user_busy`.
    case userBusy
    /// `unknown_error`.
    case unknownError
    /// A reason a later spec adds.
    case unknown(String)

    /// The known reasons.
    package static var knownCases: [CallHangupReason] {
        [.iceTimeout, .iceFailed, .inviteTimeout, .userHangup, .userMediaFailed, .userBusy, .unknownError]
    }

    /// The wire value.
    package var wireValue: String {
        switch self {
        case .iceTimeout: "ice_timeout"
        case .iceFailed: "ice_failed"
        case .inviteTimeout: "invite_timeout"
        case .userHangup: "user_hangup"
        case .userMediaFailed: "user_media_failed"
        case .userBusy: "user_busy"
        case .unknownError: "unknown_error"
        case .unknown(let value): value
        }
    }
}

/// The content of an `m.call.negotiate` event.
package struct CallNegotiateContent: JSONCodable, Sendable, Hashable {
    /// The members every call event has.
    package var identity: CallIdentity
    /// The new offer or answer.
    package var sessionDescription: SessionDescription
    /// How long the negotiation offer is valid, in milliseconds.
    package var lifetime: Int64
    /// What each stream is for, when the sender supports it.
    package var streamMetadata: StreamMetadata?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A negotiation.
    package init(
        identity: CallIdentity, sessionDescription: SessionDescription, lifetime: Int64,
        streamMetadata: StreamMetadata? = nil, extensions: JSONObject = JSONObject()
    ) {
        self.identity = identity
        self.sessionDescription = sessionDescription
        self.lifetime = lifetime
        self.streamMetadata = streamMetadata
        self.extensions = extensions
    }

    /// Decodes a negotiation; `description` and `lifetime` are required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        identity = try CallIdentity.read(from: &fields)
        sessionDescription = try fields.required("description", as: SessionDescription.self)
        lifetime = WireNumber.milliseconds(try fields.required("lifetime", as: Int64.self))
        streamMetadata = fields.lenient("sdp_stream_metadata", as: StreamMetadata.self)
        extensions = try fields.extensions()
    }

    /// Encodes the negotiation.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        identity.write(into: &writer)
        writer.write("description", sessionDescription)
        writer.write("lifetime", lifetime)
        writer.writeIfPresent("sdp_stream_metadata", streamMetadata)
        return writer.finish(extensions: extensions)
    }
}

/// The content of an `m.call.reject` event.
package struct CallRejectContent: JSONCodable, Sendable, Hashable {
    /// The members every call event has.
    package var identity: CallIdentity
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A rejection.
    package init(identity: CallIdentity, extensions: JSONObject = JSONObject()) {
        self.identity = identity
        self.extensions = extensions
    }

    /// Decodes a rejection.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        identity = try CallIdentity.read(from: &fields)
        extensions = try fields.extensions()
    }

    /// Encodes the rejection.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        identity.write(into: &writer)
        return writer.finish(extensions: extensions)
    }
}

/// The content of an `m.call.select_answer` event.
package struct CallSelectAnswerContent: JSONCodable, Sendable, Hashable {
    /// The members every call event has.
    package var identity: CallIdentity
    /// The party ID of the answer the caller selected.
    package var selectedPartyId: String
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A selection.
    package init(identity: CallIdentity, selectedPartyId: String, extensions: JSONObject = JSONObject()) {
        self.identity = identity
        self.selectedPartyId = selectedPartyId
        self.extensions = extensions
    }

    /// Decodes a selection; `selected_party_id` is required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        identity = try CallIdentity.read(from: &fields)
        selectedPartyId = try fields.required("selected_party_id", as: String.self)
        extensions = try fields.extensions()
    }

    /// Encodes the selection.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        identity.write(into: &writer)
        writer.write("selected_party_id", selectedPartyId)
        return writer.finish(extensions: extensions)
    }
}

/// The content of an `m.call.sdp_stream_metadata_changed` event.
package struct CallStreamMetadataChangedContent: JSONCodable, Sendable, Hashable {
    /// The members every call event has.
    package var identity: CallIdentity
    /// The new description of the streams.
    package var streamMetadata: StreamMetadata
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A metadata change.
    package init(identity: CallIdentity, streamMetadata: StreamMetadata, extensions: JSONObject = JSONObject()) {
        self.identity = identity
        self.streamMetadata = streamMetadata
        self.extensions = extensions
    }

    /// Decodes a metadata change; `sdp_stream_metadata` is required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        identity = try CallIdentity.read(from: &fields)
        streamMetadata = try fields.required("sdp_stream_metadata", as: StreamMetadata.self)
        extensions = try fields.extensions()
    }

    /// Encodes the metadata change.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        identity.write(into: &writer)
        writer.write("sdp_stream_metadata", streamMetadata)
        return writer.finish(extensions: extensions)
    }
}
