package import FabricCore
package import FabricJSON
package import FabricProtocol

/// SDP and ICE candidates on their way between the wire, the session machine and the media engine (ES 1.11).
///
/// A session description carries `a=ice-pwd`, a credential, so signalling content is unloggable under backbone
/// 7.3: no printable conformance, an empty mirror, and the value is reachable only through
/// `revealForEngine()`, which the media engine (FabricCallMedia) calls from a file on the reveal allowlist
/// (lint L5). The session machine moves payloads without reading them; the few operations it needs on their
/// content (embedding early candidates in an offer, telling the end-of-candidates marker apart) are
/// implemented in this file, next to the storage.
///
/// ```swift
/// let offer = SignallingPayload(SessionDescription(type: .offer, sdp: sdp))
/// let sent = offer.embedding([candidate]).description
/// ```
package struct SignallingPayload<Value: Sendable & Equatable>: Sendable, Equatable, CustomReflectable {
    /// The wrapped content; file-private so only this file's helpers and the reveal accessors read it.
    fileprivate let value: Value

    /// Wraps signalling content received from the wire or produced by the engine.
    package init(_ value: Value) {
        self.value = value
    }

    /// The content for the media engine, the one consumer that needs the plain SDP and candidates.
    package func revealForEngine() -> Value { value }

    /// An empty mirror: reflection shows only the type name.
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// Operations on session descriptions that the session machine needs without reading the SDP itself.
extension SignallingPayload where Value == SessionDescription {
    /// Whether the description is an offer or an answer.
    package var descriptionType: SessionDescriptionType { value.type }

    /// The media an offer sends: video when it has a video section that is not disabled and whose direction
    /// sends (`sendrecv`, `sendonly` or no direction, which defaults to `sendrecv`), voice otherwise (ES 1.6.3).
    package var offeredMedia: CallMedia {
        SessionDescriptionLines(value.sdp).sendsVideo ? .video : .voice
    }

    /// The `a=mid` values of the description's audio sections that are not disabled (port 0).
    package var audioSections: Set<String> {
        Set(SessionDescriptionLines(value.sdp).audioSections.compactMap(\.mid))
    }

    /// Whether this offer holds the call from its sender's side (WebRTC's hold, CR-W14-17 (2)): every already
    /// negotiated audio section, the ones named in `negotiatedAudio`, is send-only or inactive. A new section, such as
    /// a send-only `m.screenshare` video, is a share and never a hold. When none of the named sections is in the offer
    /// (a peer that writes no `a=mid`), its audio sections are judged instead; an offer without audio holds nothing.
    package func holds(negotiatedAudio: Set<String>) -> Bool {
        let audio = SessionDescriptionLines(value.sdp).audioSections
        let negotiated = audio.filter { section in section.mid.map(negotiatedAudio.contains) ?? false }
        let judged = negotiated.isEmpty ? audio : negotiated
        return !judged.isEmpty && judged.allSatisfy { !$0.receives }
    }

    /// The description with the early local candidates written into their media sections as `a=candidate`
    /// lines (spec "ICE Candidate Batching": candidates found within about 200 ms go in the invite or answer).
    ///
    /// A candidate whose section cannot be found (no index and no matching `a=mid`) and the end-of-candidates
    /// marker are returned as `unplaced`, so the caller sends them in the first candidate batch instead.
    package func embedding(_ candidates: [SignallingPayload<IceCandidate>]) -> EmbeddedDescription {
        var lines = SessionDescriptionLines(value.sdp)
        let unplaced = candidates.filter { candidate in
            guard !candidate.value.candidate.isEmpty else {
                return true
            }
            switch lines.insert(candidate: candidate.value) {
            case .placed: return false
            case .sectionNotFound: return true
            }
        }
        let description = SessionDescription(type: value.type, sdp: lines.text, extensions: value.extensions)
        return EmbeddedDescription(description: SignallingPayload(description), unplaced: unplaced)
    }
}

/// Operations on single candidates.
extension SignallingPayload where Value == IceCandidate {
    /// The end-of-candidates marker: a candidate whose `candidate` is the empty string (spec "End-of-candidates").
    package static var endOfCandidates: SignallingPayload<IceCandidate> {
        SignallingPayload(IceCandidate(candidate: "", sdpMid: nil, sdpMLineIndex: nil))
    }

    /// Whether this is the end-of-candidates marker or a real candidate.
    package var role: CandidateRole {
        value.candidate.isEmpty ? .endOfCandidates : .candidate
    }
}

/// Operations on candidate lists.
extension SignallingPayload where Value == [IceCandidate] {
    /// One list of the given candidates, in order.
    package init(collecting candidates: [SignallingPayload<IceCandidate>]) {
        self.init(candidates.map(\.value))
    }

    /// The candidates one by one, still wrapped.
    package var elements: [SignallingPayload<IceCandidate>] {
        value.map(SignallingPayload<IceCandidate>.init)
    }
}

/// A description with early candidates embedded, and the candidates that could not be.
package struct EmbeddedDescription: Sendable, Equatable {
    /// The description to send.
    package let description: SignallingPayload<SessionDescription>
    /// Candidates to send in the first batch instead.
    package let unplaced: [SignallingPayload<IceCandidate>]
}

/// Whether a candidate is a real candidate or the end marker.
package enum CandidateRole: Sendable, Equatable {
    /// A candidate to try.
    case candidate
    /// No more candidates follow.
    case endOfCandidates
}

/// One `m.call.*` event Fabric sends, built by the session machine and encoded by the room-send path.
///
/// The event content holds signalling payloads, so the JSON it encodes to is reached only through
/// `revealForSending()`, called by DC's send adapter from a file on the reveal allowlist.
///
/// ```swift
/// let hangup = OutgoingCallSignal(call: key, party: own, kind: .hangup(.userHangup))
/// let draft = hangup.revealForSending()
/// ```
package struct OutgoingCallSignal: Sendable, Equatable {
    /// The room and call the event belongs to; its lane is `call.lane`.
    package let call: CallKey
    /// Fabric's own party for this call.
    package let party: CallPartyID
    /// What the event says.
    package let kind: OutgoingSignalKind

    /// A signal of `kind` for `call` sent as `party`.
    package init(call: CallKey, party: CallPartyID, kind: OutgoingSignalKind) {
        self.call = call
        self.party = party
        self.kind = kind
    }

    /// The event type, `m.call.<kind>`.
    package var eventType: String {
        switch kind {
        case .invite: "m.call.invite"
        case .answer: "m.call.answer"
        case .candidates: "m.call.candidates"
        case .selectAnswer: "m.call.select_answer"
        case .reject: "m.call.reject"
        case .hangup: "m.call.hangup"
        case .negotiate: "m.call.negotiate"
        case .streamMetadataChanged: "m.call.sdp_stream_metadata_changed"
        }
    }

    /// The event type and content to send, always with `version` `"1"` and Fabric's `party_id` (ES 1.6.4).
    package func revealForSending() -> CallEventDraft {
        let identity = CallIdentity(callId: call.call, version: CallVersion.v1, partyId: party.rawValue)
        let content: JSONValue =
            switch kind {
            case .invite(let offer, let lifetime, let target, let streams):
                CallInviteContent(
                    identity: identity, offer: offer.value, lifetime: lifetime.wholeMillisecondsSaturating,
                    invitee: target.invitee, streamMetadata: streams.metadata
                ).jsonValue()
            case .answer(let answer, let streams):
                CallAnswerContent(identity: identity, answer: answer.value, streamMetadata: streams.metadata).jsonValue()
            case .candidates(let candidates):
                CallCandidatesContent(identity: identity, candidates: candidates.value).jsonValue()
            case .selectAnswer(let selected):
                CallSelectAnswerContent(identity: identity, selectedPartyId: selected.rawValue).jsonValue()
            case .reject:
                CallRejectContent(identity: identity).jsonValue()
            case .hangup(let reason):
                CallHangupContent(identity: identity, reason: reason).jsonValue()
            case .negotiate(let description, let lifetime, let streams):
                CallNegotiateContent(
                    identity: identity, sessionDescription: description.value,
                    lifetime: lifetime.wholeMillisecondsSaturating, streamMetadata: streams.metadata
                ).jsonValue()
            case .streamMetadataChanged(let streams):
                CallStreamMetadataChangedContent(identity: identity, streamMetadata: streams.metadata).jsonValue()
            }
        return CallEventDraft(type: eventType, content: content)
    }
}

/// What an outgoing call event says.
///
/// The invite, the answer and every negotiation describe the streams they send in `sdp_stream_metadata`
/// (spec "Streams"), and a mute change without renegotiation is `m.call.sdp_stream_metadata_changed`.
package enum OutgoingSignalKind: Sendable, Equatable {
    /// `m.call.invite` with the offer, its lifetime, who it is for and the streams it sends.
    case invite(offer: SignallingPayload<SessionDescription>, lifetime: Duration, target: InviteTarget, streams: [DescribedStream])
    /// `m.call.answer` with the streams it sends.
    case answer(SignallingPayload<SessionDescription>, streams: [DescribedStream])
    /// `m.call.candidates`; the empty candidate ends the list.
    case candidates(SignallingPayload<[IceCandidate]>)
    /// `m.call.select_answer` naming the answer's party.
    case selectAnswer(CallPartyID)
    /// `m.call.reject`.
    case reject
    /// `m.call.hangup` with its reason.
    case hangup(CallHangupReason)
    /// `m.call.negotiate` with the new description, its lifetime and the streams it sends.
    case negotiate(SignallingPayload<SessionDescription>, lifetime: Duration, streams: [DescribedStream])
    /// `m.call.sdp_stream_metadata_changed` with the streams' new mute states.
    case streamMetadataChanged([DescribedStream])
}

/// Who an invite is for.
package enum InviteTarget: Sendable, Hashable {
    /// Any member of the room other than the sender (no `invitee`).
    case anyMember
    /// One user (`invitee`).
    case user(UserId)

    /// The `invitee` member, absent for any member.
    var invitee: UserId? {
        switch self {
        case .anyMember: nil
        case .user(let user): user
        }
    }
}

/// The type and content of one call event, ready for the room-send path.
package struct CallEventDraft: Sendable, Equatable {
    /// The event type.
    package let type: String
    /// The content object.
    package let content: JSONValue
}

/// The lines of one SDP, edited in place to embed candidates and read for the media it sends.
private struct SessionDescriptionLines {
    /// The lines without their terminators.
    private var lines: [Substring]
    /// The terminator the description uses (`\r\n` as RFC 8866 requires, or `\n`).
    private let terminator: String
    /// Whether the text ended with a terminator, so `text` gives it back the same way.
    private let trailingTerminator: TrailingTerminator

    /// Splits `sdp` into lines.
    ///
    /// Swift reads `\r\n` as one `Character`, distinct from `\n`, so lines are split on either character
    /// rather than on `\n` alone.
    init(_ sdp: String) {
        terminator = sdp.contains("\r\n") ? "\r\n" : "\n"
        trailingTerminator = sdp.last.map(Self.isTerminator) == true ? .present : .absent
        let split = sdp.split(omittingEmptySubsequences: false, whereSeparator: Self.isTerminator)
        lines =
            switch trailingTerminator {
            case .present: Array(split.dropLast())
            case .absent: split
            }
    }

    /// Whether `character` ends a line: `\n`, or `\r\n`, which Swift reads as one character.
    private static func isTerminator(_ character: Character) -> Bool {
        character == "\n" || character == "\r\n"
    }

    /// The text with the original terminators.
    var text: String {
        let joined = lines.joined(separator: terminator)
        return switch trailingTerminator {
        case .present: joined + terminator
        case .absent: joined
        }
    }

    /// Whether a video section sends video.
    var sendsVideo: Bool {
        let sessionDirection = Self.direction(in: lines.prefix { !$0.hasPrefix("m=") }) ?? .sends
        return sections.contains { section in
            let media = lines[section.start]
            let fields = media.dropFirst(2).split(separator: " ")
            guard fields.first == "video", fields.dropFirst().first != "0" else {
                return false
            }
            let direction = Self.direction(in: lines[(section.start + 1)..<section.end]) ?? sessionDirection
            return direction == .sends
        }
    }

    /// The audio sections that are not disabled, with their `a=mid` and whether they receive.
    var audioSections: [AudioSection] {
        let sessionDirection = Self.receiving(in: lines.prefix { !$0.hasPrefix("m=") }) ?? true
        return sections.compactMap { section in
            let fields = lines[section.start].dropFirst(2).split(separator: " ")
            guard fields.first == "audio", fields.dropFirst().first != "0" else {
                return nil
            }
            let body = lines[(section.start + 1)..<section.end]
            let mid = body.first { $0.hasPrefix("a=mid:") }.map { String($0.dropFirst("a=mid:".count)) }
            return AudioSection(mid: mid, receives: Self.receiving(in: body) ?? sessionDirection)
        }
    }

    /// Inserts `candidate` at the end of its media section, or reports that its section was not found so
    /// the caller sends it in the first candidate batch instead.
    mutating func insert(candidate: IceCandidate) -> CandidatePlacement {
        let sections = sections
        let byIndex = candidate.sdpMLineIndex.flatMap { index in
            index >= 0 && index < sections.count ? sections[Int(index)] : nil
        }
        let byMid = candidate.sdpMid.flatMap { mid in
            sections.first { section in lines[section.start..<section.end].contains { $0 == "a=mid:\(mid)" } }
        }
        guard let section = byIndex ?? byMid else {
            return .sectionNotFound
        }
        let line = candidate.candidate.hasPrefix("a=") ? candidate.candidate : "a=\(candidate.candidate)"
        lines.insert(Substring(line), at: section.end)
        return .placed
    }

    /// The media sections, as half-open line ranges starting at their `m=` line.
    private var sections: [SectionRange] {
        let starts = lines.indices.filter { lines[$0].hasPrefix("m=") }
        return starts.enumerated().map { offset, start in
            SectionRange(start: start, end: offset + 1 < starts.count ? starts[offset + 1] : lines.count)
        }
    }

    /// Whether the last direction attribute among `lines` receives (`sendrecv`, `recvonly`), if there is one.
    private static func receiving(in lines: some Sequence<Substring>) -> Bool? {
        lines.reduce(nil) { found, line in
            switch line {
            case "a=sendrecv", "a=recvonly": true
            case "a=sendonly", "a=inactive": false
            default: found
            }
        }
    }

    /// The last direction attribute among `lines`, if any.
    private static func direction(in lines: some Sequence<Substring>) -> SectionDirection? {
        lines.reduce(nil) { found, line in
            switch line {
            case "a=sendrecv", "a=sendonly": .sends
            case "a=recvonly", "a=inactive": .doesNotSend
            default: found
            }
        }
    }
}

/// One audio section of a description as the hold rule reads it.
private struct AudioSection {
    /// Its `a=mid`, when it has one.
    let mid: String?
    /// Whether its sender receives on it: false for `sendonly` and `inactive`, which hold the call.
    let receives: Bool
}

/// Whether an SDP's text ended with a line terminator, kept so an edited description ends the same way.
private enum TrailingTerminator {
    /// The last character was `\n` or `\r\n`.
    case present
    /// The text ended mid-line, or was empty.
    case absent
}

/// Where `SessionDescriptionLines.insert(candidate:)` put a candidate.
private enum CandidatePlacement {
    /// Written as an `a=candidate` line at the end of its media section.
    case placed
    /// Neither its `sdpMLineIndex` nor its `sdpMid` names a section of the description.
    case sectionNotFound
}

/// A half-open range of SDP lines.
private struct SectionRange {
    /// The `m=` line.
    let start: Int
    /// One past the last line of the section.
    let end: Int
}

/// Whether a media section sends.
private enum SectionDirection {
    /// `sendrecv` or `sendonly`.
    case sends
    /// `recvonly` or `inactive`.
    case doesNotSend
}

/// Durations written as whole milliseconds into event content.
extension Duration {
    /// The duration in whole milliseconds, saturating at the ends of `Int64` instead of trapping.
    var wholeMillisecondsSaturating: Int64 {
        let milliseconds = components.attoseconds / 1_000_000_000_000_000
        let (product, overflow) = components.seconds.multipliedReportingOverflow(by: 1000)
        guard !overflow else {
            return components.seconds < 0 ? .min : .max
        }
        let (sum, sumOverflow) = product.addingReportingOverflow(milliseconds)
        return sumOverflow ? (product < 0 ? .min : .max) : sum
    }
}
