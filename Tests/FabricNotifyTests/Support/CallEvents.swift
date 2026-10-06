import FabricCore
import FabricJSON

/// `m.call.*` events as other clients send them (spec `voip_events.md`), with an audio-only offer.
enum CallEvents {
    /// An offer SDP with one audio section.
    static let sdp = "v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=mid:0\r\na=sendrecv\r\n"

    /// An `m.call.invite` content of version 1.
    static func inviteContent(_ call: String, lifetime: Int64 = 60_000) -> JSONValue {
        ["call_id": .string(call), "version": "1", "party_id": "CALLER", "lifetime": .number(JSONNumber(lifetime)), "offer": ["type": "offer", "sdp": .string(sdp)]]
    }

    /// An `m.call.invite` event.
    static func invite(_ id: String, from sender: UserId, call: String, lifetime: Int64 = 60_000, age: Int64? = 1_000) -> TestEvent {
        .event(id, from: sender, type: "m.call.invite", content: inviteContent(call, lifetime: lifetime), age: age)
    }

    /// An `m.call.hangup` event.
    static func hangup(_ id: String, from sender: UserId, call: String) -> TestEvent {
        .event(id, from: sender, type: "m.call.hangup", content: ["call_id": .string(call), "version": "1", "party_id": "CALLER", "reason": "user_hangup"])
    }

    /// An `m.call.answer` event.
    static func answer(_ id: String, from sender: UserId, call: String) -> TestEvent {
        .event(id, from: sender, type: "m.call.answer", content: ["call_id": .string(call), "version": "1", "party_id": "ANSWER", "answer": ["type": "answer", "sdp": .string(sdp)]])
    }
}
