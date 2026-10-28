import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// The call events of the spec's VoIP module (`voip_events.md`) as nio sends them.
enum CallEvents {
    /// An `m.call.invite` of `version` with `lifetime` milliseconds; `partyID` is left out when `nil` (a v0 invite).
    static func invite(callID: String, lifetime: Int, version: JSONValue = "1", partyID: String? = "bob-party") -> JSONValue {
        var members: [JSONObject.Member] = [
            JSONObject.Member(key: "call_id", value: .string(callID)), JSONObject.Member(key: "lifetime", value: .number(JSONNumber(lifetime))),
            JSONObject.Member(key: "version", value: version),
            JSONObject.Member(key: "offer", value: ["type": "offer", "sdp": "v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n"]),
        ]
        if let partyID {
            members.append(JSONObject.Member(key: "party_id", value: .string(partyID)))
        }
        return .object(JSONObject(members: members))
    }

    /// An `m.call.hangup` of the call.
    static func hangup(callID: String, partyID: String = "bob-party") -> JSONValue {
        ["call_id": .string(callID), "version": "1", "party_id": .string(partyID), "reason": "user_hangup"]
    }

    /// An `m.call.answer` of the call from another party.
    static func answer(callID: String, partyID: String) -> JSONValue {
        ["call_id": .string(callID), "version": "1", "party_id": .string(partyID), "answer": ["type": "answer", "sdp": "v=0\r\n"]]
    }

    /// An `m.call.reject` of the call from another party.
    static func reject(callID: String, partyID: String) -> JSONValue {
        ["call_id": .string(callID), "version": "1", "party_id": .string(partyID)]
    }
}
