import FabricCore
import FabricJSON
import FabricProtocol
import FabricVoIP

/// `m.call.*` contents as other clients send them (spec `voip_events.md` examples), with SDP that has one
/// audio section and optionally a sending video section.
enum CallContent {
    /// An offer or answer SDP: audio, and video when `video` is true.
    static func sdp(video: Bool) -> String {
        let audio = "m=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=mid:0\r\na=sendrecv\r\n"
        let videoSection = video ? "m=video 9 UDP/TLS/RTP/SAVPF 96\r\nc=IN IP4 0.0.0.0\r\na=mid:1\r\na=sendrecv\r\n" : ""
        return "v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\n" + audio + videoSection
    }

    /// An `m.call.invite`; `party` absent for version 0, `invitee` absent for any member.
    static func invite(
        _ call: String, party: String?, version: JSONValue = "1", lifetime: Int64 = 60_000, invitee: UserId? = nil,
        video: Bool = false
    ) -> JSONValue {
        var members = identity(call, party: party, version: version)
        members.append(.init(key: "lifetime", value: .number(JSONNumber(lifetime))))
        members.append(.init(key: "offer", value: ["type": "offer", "sdp": .string(sdp(video: video))]))
        if let invitee {
            members.append(.init(key: "invitee", value: .string(invitee.rawValue)))
        }
        return .object(JSONObject(members: members))
    }

    /// An `m.call.answer`.
    static func answer(_ call: String, party: String?, version: JSONValue = "1") -> JSONValue {
        .object(
            JSONObject(
                members: identity(call, party: party, version: version) + [
                    .init(key: "answer", value: ["type": "answer", "sdp": .string(sdp(video: false))])
                ]))
    }

    /// An `m.call.select_answer` naming `selected`.
    static func selectAnswer(_ call: String, party: String, selected: String) -> JSONValue {
        .object(
            JSONObject(
                members: identity(call, party: party, version: "1") + [
                    .init(key: "selected_party_id", value: .string(selected))
                ]))
    }

    /// An `m.call.reject`.
    static func reject(_ call: String, party: String) -> JSONValue {
        .object(JSONObject(members: identity(call, party: party, version: "1")))
    }

    /// An `m.call.hangup`, with `reason` when given.
    static func hangup(_ call: String, party: String?, version: JSONValue = "1", reason: String? = nil) -> JSONValue {
        let reasonMember: [JSONObject.Member] = reason.map { [.init(key: "reason", value: .string($0))] } ?? []
        return .object(JSONObject(members: identity(call, party: party, version: version) + reasonMember))
    }

    /// An `m.call.candidates` with `count` host candidates.
    static func candidates(_ call: String, party: String, count: Int) -> JSONValue {
        let list: [JSONValue] = (0..<count).map { index in
            [
                "candidate": .string("candidate:\(index) 1 udp 2122260223 192.0.2.\(index + 1) 5\(index)000 typ host"),
                "sdpMid": "0", "sdpMLineIndex": 0,
            ]
        }
        return .object(JSONObject(members: identity(call, party: party, version: "1") + [.init(key: "candidates", value: .array(list))]))
    }

    /// The common members.
    private static func identity(_ call: String, party: String?, version: JSONValue) -> [JSONObject.Member] {
        [.init(key: "call_id", value: .string(call)), .init(key: "version", value: version)]
            + (party.map { [JSONObject.Member(key: "party_id", value: .string($0))] } ?? [])
    }
}

/// Decoded call signals for the session tests, built from the same contents.
enum Signals {
    /// The signal `content` of `type` decodes to when `sender` sends it; a content that does not decode is a broken
    /// test.
    static func decode(_ type: String, _ content: JSONValue, from sender: UserId) -> CallSignal {
        let bytes = content.encoded()
        guard let document = try? JSONDocument.parse(bytes),
            case .signal(let signal) = CallSignal.decode(type: type, content: document.root, sender: sender)
        else {
            preconditionFailure("test call content decodes: \(type)")
        }
        return signal
    }
}
