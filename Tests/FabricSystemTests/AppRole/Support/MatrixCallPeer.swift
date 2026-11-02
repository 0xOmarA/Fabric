import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// The aiortc call peer (`Tests/Peers/calls/call_peer.py`) with its Matrix transport (ES 1.13.2, E7): nio against
/// tuwunel signs in as a registered user, and every `m.call.*` event of the rooms it syncs reaches aiortc's call
/// machine, which answers invites by itself and sends a 440 Hz tone. ES-S5 calls it from the bundled app.
///
/// ```swift
/// let callee = try await MatrixCallPeer.start(account: user, homeserver: instance.baseURL)
/// let room = try await callee.createRoom(inviting: caller)
/// ```
struct MatrixCallPeer: Sendable {
    /// The JSON-line connection.
    let peer: JSONLinePeer
    /// The account the peer signs in as.
    let account: TestAccount

    /// Starts the peer, logs it in as `account` on `homeserver` and lets it answer every invite.
    static func start(account: TestAccount, homeserver: URL) async throws -> MatrixCallPeer {
        let environment = HarnessEnvironment.current
        let script = environment.peersDirectory.appending(path: "calls/call_peer.py", directoryHint: .notDirectory)
        let directory = try await HarnessPool.shared.allocateDirectory(suite: "call-peer")
        let process = try ManagedProcess.launch(
            ProcessSpec(
                name: "call-peer", executable: environment.python,
                arguments: [script.path(percentEncoded: false), "--transport", "matrix", "--user", account.userID.rawValue],
                environment: ["PYTHONUNBUFFERED": "1", "PYTHONDONTWRITEBYTECODE": "1", "TMPDIR": directory.path(percentEncoded: false)],
                logFile: directory.appending(path: "call-peer.log", directoryHint: .notDirectory), input: .commands, output: .lines))
        let peer = JSONLinePeer(process: process)
        do {
            _ = try await peer.send(
                "login",
                [
                    "homeserver": .string(homeserver.absoluteString), "user_id": .string(account.userID.rawValue),
                    "device_id": .string(account.deviceID.rawValue), "access_token": .string(account.accessToken),
                ])
            _ = try await peer.send("configure", ["auto_answer": true])
        } catch {
            await peer.stop()
            throw error
        }
        return MatrixCallPeer(peer: peer, account: account)
    }

    /// Creates an unencrypted room with `user` invited.
    func createRoom(inviting user: UserId) async throws -> RoomId {
        let result = try await peer.send("create_room", ["encrypted": false, "invite": [.string(user.rawValue)]])
        return try result.decode(RoomId.self, at: "room_id")
    }

    /// Sends a text message and returns its event.
    func sendText(_ body: String, to room: RoomId) async throws -> EventId {
        try await peer.send("send_text", ["room": .string(room.rawValue), "body": .string(body)]).decode(EventId.self, at: "event_id")
    }

    /// Starts nio's sync loop, through which call events reach the call machine.
    func startSync() async throws {
        _ = try await peer.send("start_sync")
    }

    /// The call's statistics: audio frames heard, packets in and out.
    func stats() async throws -> JSONView {
        try await peer.send("stats")
    }

    /// Waits for the peer's `audio_heard` event, which it emits once its call has received `AUDIO_HEARD_FRAMES` (50)
    /// audio frames from the other side, and returns the frames it names. There is no deadline: a call that never
    /// delivers audio leaves the wait to the runner's no-progress watchdog, and a peer that ends fails it.
    func heardAudio() async throws -> Int64 {
        try await peer.waitForEvent(named: "audio_heard").data.decode(Int64.self, at: "frames")
    }

    /// Stops the peer.
    func stop() async {
        await peer.stop()
    }
}
