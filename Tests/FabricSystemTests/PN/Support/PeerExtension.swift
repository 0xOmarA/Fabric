import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// PN's own nio command, written into the scenario's peer-extension folder from `source` (as the backbone's capture
/// is), so the peers folder needs no file of this package: `ext_pn_send_withheld_event` sends any event type encrypted
/// in a Megolm session of its own whose key nio shares with every device of the room except one, keeping the key for
/// `ext_sync_release_held` (it shares that command's key store, so `KeyWithholding.release` releases both).
enum PeerExtension {
    /// Writes the extension (and enables the key-withholding commands it builds on) before peers start.
    static func enable(in scenario: SystemScenario) throws {
        try KeyWithholding.enable(in: scenario)
        let folder = try CipherCapture.extensionFolder(in: scenario.folder)
        try Data(source.utf8).write(to: folder.appending(path: "ext_pn_events.py", directoryHint: .notDirectory))
    }

    /// Sends an event of `type` with `content` into the encrypted `room`, its key withheld from `account`'s device.
    static func sendWithheld(_ type: String, _ content: JSONValue, to room: RoomId, from peer: NioPeer, withholdingFrom account: SystemAccount)
        async throws -> WithheldMessage
    {
        let result = try await peer.peer.send(
            "ext_pn_send_withheld_event",
            [
                "room": .string(room.rawValue), "type": .string(type), "content": content, "user_id": .string(account.user.userID.rawValue),
                "device_id": .string(account.user.deviceID.rawValue),
            ])
        return WithheldMessage(event: try result.decode(EventId.self, at: "event_id"), session: try result.decode(String.self, at: "session_id"))
    }

    /// The extension's Python source.
    static let source = #"""
        """PN system-test commands for the nio base peer: any event type sent with its room key withheld from one device."""


        async def ext_pn_send_withheld_event(peer, args):
            client = peer.client
            room = args["room"]
            if room not in client.rooms:
                await peer._sync_and_keys(0, None)
            client.olm.outbound_group_sessions.pop(room, None)
            client.olm.create_outbound_group_session(room)
            session = client.olm.outbound_group_sessions[room]
            if not hasattr(peer, "sync_held_keys"):
                peer.sync_held_keys = {}
            peer.sync_held_keys[session.id] = {
                "algorithm": "m.megolm.v1.aes-sha2",
                "room_id": room,
                "session_id": session.id,
                "session_key": session.session_key,
            }
            session.users_shared_with.add((args["user_id"], args["device_id"]))
            response = peer.require(await client.room_send(room, args["type"], args["content"], ignore_unverified_devices=True))
            return {"event_id": response.event_id, "session_id": session.id}


        def register(peer):
            peer.commands["ext_pn_send_withheld_event"] = ext_pn_send_withheld_event
        """#
}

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
