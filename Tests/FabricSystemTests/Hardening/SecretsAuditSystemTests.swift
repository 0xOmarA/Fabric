import FabricAPI
import FabricCore
import FabricE2EE
@testable import FabricHostKit
import FabricJSON
import FabricTestScratchTesting
import FabricTestServer
import FabricWork
import Foundation
import Testing

/// BB-A17's run-time audit (C63; backbone 7.1, 7.6; attacks R1-P17) on a `HostRig`, read from a `LogTap`: every Fabric
/// emission of both roles in process, at every level and with every value in full, private ones included, so the check
/// is stronger than a unified log kept with private data. The compile-time half (every wrapper fails to compile in a
/// logger) is `scripts/check-unloggable.sh`; the unified log of real processes is the report
/// `SecretsLogShowReportTests`.
@Suite(.scratchDirectory)
struct SecretsAuditSystemTests {
    /// The user signs in with a password through the app's sign-in sheet and gets a refresh token with a 60 s access
    /// token; the app refreshes it twice as the rig's clocks pass half of each lifetime; Bob invites the user to an
    /// encrypted room, the app joins it, requests a verification of Bob, sends a marker body and decrypts Bob's; the app
    /// quits and the agent owns the account and decrypts another of Bob's markers; each role logs the audit canary
    /// (`debug`, `.private`). No emission the tap heard holds the password, any access or refresh token the server
    /// handed out, or a marker body; both canaries are heard, so the check can fail.
    ///
    /// Weaker oracle: recovery and key backup are not set up (the rig's server has no secret-storage or backup routes), so
    /// the recovery key is covered by the compile-time wrapper check only; Olm and Megolm key material never leaves Fabric
    /// in a form a counterpart can read back and is covered the same way.
    @Test func secretsAndUserTextNeverReachTheLogTap() async throws {
        try await LogTap.listen { tap in
            try await HostRig.with(named: "secrets-audit") { rig in
                // Arrange
                let server = try AuditServer(on: rig.server, model: rig.model, localpart: "audit")
                IdleServer.answer(rig.server)
                let markers = AuditMarkers()
                let bob = try InProcessPeer(connection: rig.server, account: try rig.model.registerUser("bob"))
                try await bob.uploadKeys(oneTimeKeys: 5)
                let app = try await rig.launch(.app)

                // Act
                let signedIn = try await app.command(
                    "signIn", ["homeserver": .string(HostRig.homeserver), "user": .string(server.user.userId.rawValue), "password": .string(server.password)])
                let account = try signedIn.decode(AccountKey.self, at: "account")
                _ = try await app.waitForOwning(account)
                try await rig.time.settle()
                let room = try await bob.createRoom(inviting: [server.user.userId], encrypted: true)
                try await rig.time.settle()
                try await app.submitForm(["membership": ["room": .string(room.rawValue), "action": "join"]], account: account)
                try await rig.time.settle()
                try await rig.time.advance(by: server.lifetime / 2 + .seconds(1))
                try await rig.time.settle()
                try await rig.time.advance(by: server.lifetime / 2 + .seconds(1))
                try await rig.time.settle()
                try await app.submit(raw: VerificationCommand.start(.user(bob.userId)), account: account)
                try await app.submitText(markers.sent, to: room, account: account)
                _ = try await bob.sync()
                let received = try await bob.send(text: markers.received, in: room)
                try await rig.time.settle()
                let receivedByApp = try await app.eventStates([received], account: account)
                try await app.command("logCanary", ["text": .string(markers.appCanary)])
                _ = try await app.quit()
                let agent = try await rig.launch(.agent)
                _ = try await agent.waitForOwning(account)
                try await rig.time.settle()
                let receivedByAgent = try await bob.send(text: markers.receivedByAgent, in: room)
                try await rig.time.settle()
                let decryptedByAgent = try await agent.eventStates([receivedByAgent], account: account)
                try await agent.command("logCanary", ["text": .string(markers.agentCanary)])
                let heard = tap.records.filter { $0.origin == .crashWorld(rig.root.standardizedFileURL) }
                let secrets = [server.password] + server.issuedTokens + markers.bodies
                let leaks = heard.filter { record in secrets.contains { record.text.contains($0) } }

                // Assert
                #expect(server.refreshes == 2)
                #expect(server.issuedTokens.count == 6)
                #expect(receivedByApp.map(\.body) == [markers.received])
                #expect(decryptedByAgent.map(\.body) == [markers.receivedByAgent])
                #expect(leaks.isEmpty, "emissions holding a secret: \(leaks.prefix(5).map(\.text))")
                #expect(heard.filter { $0.text.contains(markers.appCanary) }.map(\.level) == [.debug])
                #expect(heard.filter { $0.text.contains(markers.agentCanary) }.map(\.level) == [.debug])
            }
        }
    }

    /// Backbone 7.1's flood bound (attack R1-P17): nothing is logged per event above `debug`, so catching up with an
    /// undecryptable backlog writes a handful of `notice`-or-above emissions however long it is. Bob floods an encrypted
    /// room with events no key will ever open (well-formed Megolm messages of 50 sessions never shared), first 250, then
    /// 2,500, each while the server holds the app's `/sync`, so each reaches the app in one batch. Both batches are
    /// placed in full, and the app's `notice`-or-above emissions while it handles each are the same lines (level,
    /// category and words; only the counts in them differ) and at most 20: ten times the backlog adds no line, so a
    /// 5,000-event one (BB-A17) writes no more either.
    @Test func undecryptableBacklogWritesTheSameNoticesForTwoThousandFiveHundredEventsAsForTwoHundredFifty() async throws {
        try await LogTap.listen { tap in
            try await HostRig.with(named: "secrets-backlog", timelineLimit: 2_500) { rig in
                // Arrange
                IdleServer.answer(rig.server)
                let app = try await rig.launch(.app)
                let alice = try await rig.signIn("alice", through: app)
                _ = try await app.waitForOwning(alice.key)
                let bobAccount = try rig.model.registerUser("bob")
                let bob = try InProcessPeer(connection: rig.server, account: bobAccount)
                let room = try await bob.createRoom(inviting: [alice.user.userId], encrypted: true)
                try await rig.time.settle()
                try await app.submitForm(["membership": ["room": .string(room.rawValue), "action": "join"]], account: alice.key)
                try await rig.time.settle()
                let backlog = UndecryptableBacklog(rig: rig, tap: tap, room: room, sender: bobAccount, recipient: alice)

                // Act
                let small = try await backlog.deliver(250, sessions: 50, through: app)
                let large = try await backlog.deliver(2_500, sessions: 50, through: app)

                // Assert
                #expect(small.newest.placements == 1)
                #expect(large.newest.placements == 1)
                #expect(large.notices.map(BacklogNotice.init) == small.notices.map(BacklogNotice.init))
                #expect(large.notices.count <= 20, "notice-or-above emissions: \(large.notices.map(\.text))")
            }
        }
    }
}

/// An undecryptable backlog of one room on a `HostRig`: Megolm events of sessions whose keys nobody ever shares, sent
/// straight to the server as one sender while the server holds the recipient's `/sync`, so the next `/sync` brings
/// them all at once.
struct UndecryptableBacklog: Sendable {
    /// The rig.
    let rig: HostRig
    /// The tap that hears the rig's members.
    let tap: LogTap
    /// The room.
    let room: RoomId
    /// The sender at the server.
    let sender: ModelAccount
    /// The recipient's account.
    let recipient: RigAccount

    /// What one delivery left.
    struct Delivery: Sendable {
        /// The newest event of the backlog as the recipient's store holds it.
        let newest: EventState
        /// The rig members' `notice`-or-above emissions from the first send to the settle after the release.
        let notices: [LogRecord]
    }

    /// Sends `count` undecryptable events over `sessions` new sessions while the recipient's `/sync` is held, releases
    /// it, and settles `host`, the recipient's owner.
    func deliver(_ count: Int, sessions: Int, through host: RigHost) async throws -> Delivery {
        let senderKey = Self.randomBase64(bytes: 32)
        let sessionIds = (0..<sessions).map { _ in Self.randomBase64(bytes: 32) }
        let start = tap.records.count
        rig.model.holdSyncs(of: recipient.user)
        var newest: EventId?
        for index in 0..<count {
            let content: JSONValue = [
                "algorithm": "m.megolm.v1.aes-sha2", "ciphertext": .string(Self.unopenableMessage(index: index / sessions)),
                "session_id": .string(sessionIds[index % sessions]), "sender_key": .string(senderKey), "device_id": "BACKLOG",
            ]
            newest = try await send(content, transaction: "backlog-\(UUID().uuidString)")
        }
        rig.model.releaseSyncs(of: recipient.user)
        try await rig.time.settle()
        let world = LogOrigin.crashWorld(rig.root.standardizedFileURL)
        let notices = tap.records.dropFirst(start).filter { $0.origin == world && $0.level >= .notice }
        let event = try #require(newest)
        let states = try await host.eventStates([event], account: recipient.key)
        return Delivery(newest: try #require(states.first), notices: Array(notices))
    }

    /// Sends one `m.room.encrypted` event with `content` as the sender; returns its ID.
    private func send(_ content: JSONValue, transaction: String) async throws -> EventId {
        let path = "/_matrix/client/v3/rooms/\(RigPath.segment(room.rawValue))/send/m.room.encrypted/\(transaction)"
        let request = ServerRequest(.put, path, body: .bytes(content.encoded()), caller: .bearer(sender.accessToken))
        guard case .answered(let answer) = await rig.server.exchange(request), answer.status == 200 else {
            throw BacklogFailure.sendRefused
        }
        return try JSONDocument.parse(answer.body).root.decode(EventId.self, at: "event_id")
    }

    /// A well-formed Megolm v1 message at ratchet `index` (version 3, the index and a 16-byte ciphertext field, an
    /// 8-byte MAC and a 64-byte signature whose scalar half is zero, so it decodes) of random bytes no session opens,
    /// unpadded Base64.
    private static func unopenableMessage(index: Int) -> String {
        var varint: [UInt8] = []
        var rest = UInt64(index)
        repeat {
            varint.append(UInt8(rest & 0x7f) | (rest > 0x7f ? 0x80 : 0))
            rest >>= 7
        } while rest > 0
        let body: [UInt8] = [0x03, 0x08] + varint + [0x12, 16] + randomBytes(16)
        return encode(body + randomBytes(8) + randomBytes(32) + [UInt8](repeating: 0, count: 32))
    }

    /// Unpadded Base64 of `bytes` random bytes.
    private static func randomBase64(bytes: Int) -> String {
        encode(randomBytes(bytes))
    }

    /// `count` random bytes.
    private static func randomBytes(_ count: Int) -> [UInt8] {
        (0..<count).map { _ in UInt8.random(in: .min ... .max) }
    }

    /// Unpadded Base64 of `bytes`.
    private static func encode(_ bytes: [UInt8]) -> String {
        Data(bytes).base64EncodedString().replacingOccurrences(of: "=", with: "")
    }
}

/// A `notice`-or-above emission with its counts taken out: its level, category and words.
struct BacklogNotice: Sendable, Equatable {
    /// The level.
    let level: LogLevel
    /// The category.
    let category: LogCategory
    /// The text with every digit removed.
    let words: String

    /// The notice of `record`.
    init(_ record: LogRecord) {
        level = record.level
        category = record.category
        words = String(record.text.unicodeScalars.filter { !CharacterSet.decimalDigits.contains($0) }.map(Character.init))
    }
}

/// Why a backlog could not be sent.
enum BacklogFailure: Error {
    /// The server refused a send.
    case sendRefused
}

/// The marker texts of one audit run: user text no emission may hold, and the canaries the tap must hear. A random part
/// keeps them apart from every other test's emissions the tap also hears.
struct AuditMarkers: Sendable {
    /// The random part.
    let nonce = UUID().uuidString.lowercased()

    /// The body the app sends.
    var sent: String {
        "audit-marker-sent-\(nonce)"
    }

    /// The body Bob sends the app.
    var received: String {
        "audit-marker-received-\(nonce)"
    }

    /// The body Bob sends while the agent owns.
    var receivedByAgent: String {
        "audit-marker-agent-\(nonce)"
    }

    /// The app's canary.
    var appCanary: String {
        "audit-canary-app-\(nonce)"
    }

    /// The agent's canary.
    var agentCanary: String {
        "audit-canary-agent-\(nonce)"
    }

    /// The three message bodies.
    var bodies: [String] {
        [sent, received, receivedByAgent]
    }
}

extension RigHost {
    /// Submits a `submit` line's `form` (`send`, `membership`) for `account`.
    @discardableResult
    func submitForm(_ form: [String: JSONValue], account: AccountKey) async throws -> JSONView {
        var arguments = form
        arguments["account"] = .string(account.rawValue)
        return try await command("submit", .object(JSONObject(members: arguments.map { JSONObject.Member(key: JSONKey($0.key), value: $0.value) })))
    }

    /// Submits `payload` for `account` as the window would, as a raw command of its kind and current version.
    func submit<Payload: CommandPayload>(raw payload: Payload, account: AccountKey) async throws {
        let raw: JSONValue = [
            "kind": .string(Payload.kind.rawValue), "payloadVersion": .number(JSONNumber(Payload.payloadVersions.current)), "payload": payload.jsonValue(),
        ]
        try await submitForm(["raw": raw], account: account)
    }
}
