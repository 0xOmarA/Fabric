import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// What a counterpart sees of Fabric's ciphertext, for the index and chain checks of C8 and C41 (EI 1.19, 1.20).
///
/// Megolm indices are read from the room events the server holds (`/messages`), parsing the Megolm message's wire
/// format (version byte, field 1 the message index) as the specification defines it. Olm messages are recorded by a
/// nio extension at the moment nio decrypts them (`ext_bb_capture_*`): for each message to nio's device the sender's
/// identity key, the ratchet key and the chain index, parsed from the Olm wire format (a pre-key message's field 4
/// is the normal message it carries; a normal message's field 1 is the ratchet key, field 2 the chain index). The
/// extension is written into the run folder from `CipherCapture.extensionSource`, so the peers folder needs no
/// file of this package.
enum CipherCapture {
    /// The folder holding the capture extension, written on first use.
    static func extensionFolder(in folder: URL) throws -> URL {
        let directory = folder.appending(path: "bb-peer-extensions", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(extensionSource.utf8).write(to: directory.appending(path: "ext_bb_capture.py", directoryHint: .notDirectory))
        return directory
    }

    /// The Megolm session and message index of an `m.room.encrypted` event's content, `nil` for other events.
    static func megolmIndex(of event: JSONView) -> MegolmUse? {
        guard (try? event.decode(String.self, at: "type")) == "m.room.encrypted", let content = event[JSONKey("content")],
            let session = try? content.decode(String.self, at: "session_id"), let ciphertext = try? content.decode(String.self, at: "ciphertext"),
            let bytes = Data(base64Encoded: padded(ciphertext)).map(Array.init), bytes.count > 2, bytes[0] == 3, bytes[1] == 0x08
        else {
            return nil
        }
        var index = 2
        var value: UInt64 = 0
        var shift: UInt64 = 0
        while index < bytes.count, shift < 64 {
            let byte = bytes[index]
            value |= UInt64(byte & 0x7F) << shift
            index += 1
            if byte < 0x80 {
                return MegolmUse(session: session, index: value, event: (try? event.decode(String.self, at: "event_id")) ?? "")
            }
            shift += 7
        }
        return nil
    }

    /// Base64 text with its padding restored (Matrix uses unpadded Base64).
    private static func padded(_ text: String) -> String {
        text + String(repeating: "=", count: (4 - text.count % 4) % 4)
    }

    /// The nio extension: `ext_bb_capture_start` wraps nio's Olm decryption to record every Olm message addressed to
    /// nio's device; `ext_bb_capture_olm` returns the records; `ext_bb_devices` answers the devices nio knows for a
    /// user after a fresh key query.
    static let extensionSource = #"""
        """Backbone capture for the nio base peer: the Olm messages nio decrypts, parsed from the Olm wire format."""

        import base64

        import nio


        def _varint(data, i):
            shift = 0
            value = 0
            while True:
                byte = data[i]
                i += 1
                value |= (byte & 0x7F) << shift
                if byte < 0x80:
                    return value, i
                shift += 7


        def _fields(data):
            fields = {}
            i = 1
            while i < len(data):
                key, i = _varint(data, i)
                number, wire = key >> 3, key & 7
                if wire == 0:
                    value, i = _varint(data, i)
                elif wire == 2:
                    length, i = _varint(data, i)
                    value = bytes(data[i:i + length])
                    i += length
                else:
                    break
                fields[number] = value
            return fields


        def _unb64(text):
            return base64.b64decode(text + "=" * (-len(text) % 4))


        def _normal(data):
            fields = _fields(data[:-8])
            return base64.b64encode(fields.get(1, b"")).decode(), fields.get(2)


        def _describe(ciphertext):
            body = _unb64(ciphertext["body"])
            if ciphertext["type"] == 0:
                ratchet, index = _normal(_fields(body).get(4, b""))
            else:
                ratchet, index = _normal(body)
            return {"type": ciphertext["type"], "ratchet": ratchet, "chain_index": index}


        async def ext_bb_capture_start(peer, args):
            olm = peer.client.olm
            if getattr(peer, "bb_captured", None) is None:
                peer.bb_captured = []
                original = olm.decrypt_event
                own = olm.account.identity_keys["curve25519"]

                def wrapped(event, room_id=None):
                    if isinstance(event, nio.OlmEvent) and own in event.ciphertext:
                        try:
                            peer.bb_captured.append({"sender_key": event.sender_key, **_describe(event.ciphertext[own])})
                        except Exception as error:  # a message the parser cannot read is recorded, never dropped
                            peer.bb_captured.append({"sender_key": event.sender_key, "error": str(error)})
                    return original(event, room_id)

                olm.decrypt_event = wrapped
            return {}


        async def ext_bb_capture_olm(peer, args):
            return {"messages": list(getattr(peer, "bb_captured", []))}


        async def ext_bb_devices(peer, args):
            user = args["user_id"]
            peer.client.olm.users_for_key_query.add(user)
            peer.require(await peer.client.keys_query())
            return {"devices": sorted(device.id for device in peer.client.device_store.active_user_devices(user))}


        def register(peer):
            peer.commands["ext_bb_capture_start"] = ext_bb_capture_start
            peer.commands["ext_bb_capture_olm"] = ext_bb_capture_olm
            peer.commands["ext_bb_devices"] = ext_bb_devices
        """#
}

/// One Megolm message index a room event used.
struct MegolmUse: Sendable, Hashable {
    /// The Megolm session.
    let session: String
    /// The message index.
    let index: UInt64
    /// The event.
    let event: String
}

/// One Olm message nio decrypted.
struct OlmUse: Sendable, Hashable {
    /// The sender's identity key.
    let sender: String
    /// The ratchet key of the chain.
    let ratchet: String
    /// The message's index in the chain.
    let chainIndex: Int64
}

extension NioPeer {
    /// The devices of `user` nio knows after querying their keys again.
    func devices(of user: UserId) async throws -> [String] {
        try await peer.send("ext_bb_devices", ["user_id": .string(user.rawValue)]).decode([String].self, at: "devices")
    }

    /// Starts recording the Olm messages nio decrypts (needs the capture extension).
    func startCapture() async throws {
        _ = try await peer.send("ext_bb_capture_start")
    }

    /// The Olm messages nio decrypted since `startCapture()`.
    func capturedOlm() async throws -> [OlmUse] {
        try await peer.send("ext_bb_capture_olm").member("messages").elements().map { message in
            OlmUse(
                sender: try message.decode(String.self, at: "sender_key"), ratchet: try message.decode(String.self, at: "ratchet"),
                chainIndex: try message.decode(Int64.self, at: "chain_index"))
        }
    }
}
