import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// Room keys nio holds back from Fabric's device and releases later (PN-S8, PN-S9, PN-S16, PN-S53; PN 1.7.6), through
/// the sync engine's peer extension `Tests/Peers/sync/ext_sync_keys.py`: each message goes out in a Megolm session of its
/// own, shared with every device of the room except Fabric's, and `release` sends the kept room key to Fabric's device
/// over nio's Olm session.
///
/// The extension is copied into the scenario's peer-extension folder (the one `SystemScenario.peer` already loads for
/// the backbone's capture), so peers started afterwards carry its commands and the scenario still stops them.
enum KeyWithholding {
    /// Makes peers started after this call carry the key-withholding commands.
    static func enable(in scenario: SystemScenario) throws {
        let folder = try CipherCapture.extensionFolder(in: scenario.folder)
        let source = HarnessEnvironment.current.peersDirectory.appending(path: "sync/ext_sync_keys.py", directoryHint: .notDirectory)
        let target = folder.appending(path: "ext_sync_keys.py", directoryHint: .notDirectory)
        if !FileManager.default.fileExists(atPath: target.path(percentEncoded: false)) {
            try FileManager.default.copyItem(at: source, to: target)
        }
    }

    /// Sends `bodies` into `room` from `peer`, each in its own session withheld from `account`'s device; returns the
    /// messages with their sessions.
    static func send(_ bodies: [String], to room: RoomId, from peer: NioPeer, withholdingFrom account: SystemAccount, mentioning: Bool = false)
        async throws -> [WithheldMessage]
    {
        var arguments: [JSONObject.Member] = [
            JSONObject.Member(key: "room", value: .string(room.rawValue)), JSONObject.Member(key: "count", value: .number(JSONNumber(bodies.count))),
            JSONObject.Member(key: "user_id", value: .string(account.user.userID.rawValue)),
            JSONObject.Member(key: "device_id", value: .string(account.user.deviceID.rawValue)),
            JSONObject.Member(key: "bodies", value: .array(bodies.map { .string($0) })),
        ]
        if mentioning {
            arguments.append(JSONObject.Member(key: "mentions", value: [.string(account.user.userID.rawValue)]))
        }
        let result = try await peer.peer.send("ext_sync_send_withheld", .object(JSONObject(members: arguments)))
        return try result.member("sent").elements().map { element in
            WithheldMessage(event: try element.decode(EventId.self, at: "event_id"), session: try element.decode(String.self, at: "session_id"))
        }
    }

    /// Releases the room keys of `messages` to `account`'s device.
    static func release(_ messages: [WithheldMessage], from peer: NioPeer, to account: SystemAccount) async throws {
        _ = try await peer.peer.send(
            "ext_sync_release_held",
            [
                "session_ids": .array(messages.map { .string($0.session) }), "user_id": .string(account.user.userID.rawValue),
                "device_id": .string(account.user.deviceID.rawValue),
            ])
    }
}

/// A message whose room key nio withheld.
struct WithheldMessage: Sendable, Equatable {
    /// The event.
    let event: EventId
    /// Its Megolm session.
    let session: String
}
