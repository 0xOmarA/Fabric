package import FabricCore
package import FabricJSON
package import FabricProtocol

/// One `m.call.*` event, decoded once and normalised for every consumer: the call-state projection reduces
/// signals into records, and the session registry drives its machines with them (ES 1.6.3, 1.6.4).
///
/// Normalisation follows V11 of ES 1.6: `version` is read as received and folded into `CallProtocolLevel`
/// (`0` legacy, everything else current); a hangup without `reason` reads as `user_hangup` (spec); a negative
/// lifetime reads as zero; the offer's media kind is computed here, where the SDP is still plain, and from
/// then on SDP and candidates travel as `SignallingPayload`.
///
/// ```swift
/// switch CallSignal.decode(type: type, content: content, sender: sender) {
/// case .signal(let signal): ...
/// case .notACall, .malformed: ...
/// }
/// ```
package struct CallSignal: Sendable, Equatable {
    /// The call the event belongs to.
    package let call: CallID
    /// The sending user and party.
    package let sender: CallParty
    /// The protocol generation of the event's `version`.
    package let level: CallProtocolLevel
    /// What the event says.
    package let kind: CallSignalKind

    /// A signal; tests and the decoder build them.
    package init(call: CallID, sender: CallParty, level: CallProtocolLevel, kind: CallSignalKind) {
        self.call = call
        self.sender = sender
        self.level = level
        self.kind = kind
    }

    /// Decodes the content of an event of `type` sent by `sender`.
    ///
    /// A type outside `m.call.*`, or one Fabric does not use for calls (`m.call.member` and other MatrixRTC
    /// types, which v1.19 does not have), is `notACall`; a call type whose content fails its grammar (a
    /// redacted call event among them) is `malformed`.
    package static func decode(type: String, content: JSONView, sender: UserId) -> CallSignalDecoding {
        let eventType: EventType
        do {
            eventType = try EventType(type)
        } catch {
            return .notACall
        }
        let decoded: EventContent
        do {
            decoded = try EventContent(type: eventType, json: content)
        } catch {
            return Self.isCallType(type) ? .malformed(error) : .notACall
        }
        do {
            return try signal(from: decoded, sender: sender).map(CallSignalDecoding.signal) ?? .notACall
        } catch {
            return .malformed(error)
        }
    }

    /// Whether `type` names one of the call events v1.19 defines.
    package static func isCallType(_ type: String) -> Bool {
        callTypes.contains(type)
    }

    /// The `m.call.*` types of the v1.19 VoIP module.
    package static let callTypes: Set<String> = [
        "m.call.invite", "m.call.answer", "m.call.candidates", "m.call.hangup", "m.call.negotiate",
        "m.call.reject", "m.call.select_answer", "m.call.sdp_stream_metadata_changed",
    ]

    /// The signal of a decoded content, or `nil` for a content that is not a call event.
    private static func signal(from content: EventContent, sender: UserId) throws(JSONDecodingError) -> CallSignal? {
        let identity: CallIdentity
        let kind: CallSignalKind
        switch content {
        case .callInvite(let invite):
            identity = invite.identity
            kind = .invite(
                InviteSignal(
                    offer: SignallingPayload(invite.offer), lifetime: .milliseconds(max(invite.lifetime, 0)),
                    target: invite.invitee.map(InviteTarget.user) ?? .anyMember,
                    media: SignallingPayload(invite.offer).offeredMedia, streams: RemoteStreamDescription(invite.streamMetadata)))
        case .callAnswer(let answer):
            identity = answer.identity
            kind = .answer(AnswerSignal(answer: SignallingPayload(answer.answer), streams: RemoteStreamDescription(answer.streamMetadata)))
        case .callCandidates(let candidates):
            identity = candidates.identity
            kind = .candidates(SignallingPayload(candidates.candidates))
        case .callHangup(let hangup):
            identity = hangup.identity
            kind = .hangup(hangup.reason ?? .userHangup)
        case .callNegotiate(let negotiate):
            identity = negotiate.identity
            kind = .negotiate(
                NegotiateSignal(
                    description: SignallingPayload(negotiate.sessionDescription),
                    lifetime: .milliseconds(max(negotiate.lifetime, 0)), streams: RemoteStreamDescription(negotiate.streamMetadata)))
        case .callReject(let reject):
            identity = reject.identity
            kind = .reject
        case .callSelectAnswer(let select):
            identity = select.identity
            kind = .selectAnswer(try party(select.selectedPartyId, key: "selected_party_id"))
        case .callStreamMetadataChanged(let change):
            identity = change.identity
            kind = .streamMetadataChanged(change.streamMetadata.streams.map(DescribedStream.init))
        default:
            return nil
        }
        return CallSignal(
            call: identity.callId,
            sender: CallParty(user: sender, party: try identity.partyId.map { text throws(JSONDecodingError) in try party(text, key: "party_id") }),
            level: identity.version.protocolLevel, kind: kind)
    }

    /// A party ID from content text; an empty one fails the content.
    private static func party(_ text: String, key: JSONKey) throws(JSONDecodingError) -> CallPartyID {
        do {
            return try CallPartyID(text)
        } catch {
            throw JSONDecodingError(path: [.key(key)], failure: .constraint(JSONConstraintViolation(rule: "call.partyId")))
        }
    }
}

/// What one call event says.
package enum CallSignalKind: Sendable, Equatable {
    /// `m.call.invite`.
    case invite(InviteSignal)
    /// `m.call.answer` with the answer SDP and the answerer's streams.
    case answer(AnswerSignal)
    /// `m.call.candidates`.
    case candidates(SignallingPayload<[IceCandidate]>)
    /// `m.call.select_answer` naming the selected answer's party.
    case selectAnswer(CallPartyID)
    /// `m.call.reject`.
    case reject
    /// `m.call.hangup` with its reason.
    case hangup(CallHangupReason)
    /// `m.call.negotiate`.
    case negotiate(NegotiateSignal)
    /// `m.call.sdp_stream_metadata_changed` with the sender's new stream list; it replaces the description of a
    /// call whose peer describes its streams (spec "Streams").
    case streamMetadataChanged([DescribedStream])
}

/// The parts of an invite the projection and the sessions read.
package struct InviteSignal: Sendable, Equatable {
    /// The offer.
    package let offer: SignallingPayload<SessionDescription>
    /// The declared lifetime, never negative.
    package let lifetime: Duration
    /// Who the invite is for.
    package let target: InviteTarget
    /// Voice or video, from the offer's sending sections.
    package let media: CallMedia
    /// The caller's streams (`sdp_stream_metadata` absent means a single stream).
    package let streams: RemoteStreamDescription

    /// An invite.
    package init(
        offer: SignallingPayload<SessionDescription>, lifetime: Duration, target: InviteTarget, media: CallMedia,
        streams: RemoteStreamDescription
    ) {
        self.offer = offer
        self.lifetime = lifetime
        self.target = target
        self.media = media
        self.streams = streams
    }
}

/// The parts of a negotiation the sessions read.
package struct NegotiateSignal: Sendable, Equatable {
    /// The new offer or answer.
    package let description: SignallingPayload<SessionDescription>
    /// The declared lifetime, never negative.
    package let lifetime: Duration
    /// The sender's streams after the negotiation, when it describes them.
    package let streams: RemoteStreamDescription

    /// A negotiation.
    package init(description: SignallingPayload<SessionDescription>, lifetime: Duration, streams: RemoteStreamDescription) {
        self.description = description
        self.lifetime = lifetime
        self.streams = streams
    }
}

/// The parts of an answer the sessions read.
package struct AnswerSignal: Sendable, Equatable {
    /// The answer.
    package let answer: SignallingPayload<SessionDescription>
    /// The answerer's streams; absent metadata fixes the single-stream rule for the whole call once this answer
    /// is selected.
    package let streams: RemoteStreamDescription

    /// An answer.
    package init(answer: SignallingPayload<SessionDescription>, streams: RemoteStreamDescription) {
        self.answer = answer
        self.streams = streams
    }
}

/// The outcome of decoding one event as a call signal.
package enum CallSignalDecoding: Sendable, Equatable {
    /// A call event.
    case signal(CallSignal)
    /// Not a v1.19 call event.
    case notACall
    /// A call type whose content does not decode (including redacted call events).
    case malformed(JSONDecodingError)
}
