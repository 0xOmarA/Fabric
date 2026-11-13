import FabricAPI
import FabricCore
import FabricE2EE
@testable import FabricHostKit
import FabricJSON
import FabricNotify
import FabricPlatform
import FabricRuntime
import FabricTestScratchTesting
import FabricTestServer
import FabricWork
import Foundation
import Testing

// The audit reads `LogTap`, which exists in debug builds only (backbone 7.6), so the suite and its readings do too:
// the release build of the report suites (`scripts/test.sh report`) compiles every test target without them.
#if DEBUG
/// BB-A17's run-time audit (C63; backbone 7.1, 7.6; attacks R1-P17) on a `HostRig`, read from a `LogTap`: every Fabric
/// emission of both roles in process, at every level and with every value in full, private ones included, so the check
/// is stronger than a unified log kept with private data. The compile-time half (every wrapper fails to compile in
/// `os.Logger` and through `Log`) is `scripts/check-unloggable.sh`; the unified log of real processes is the report
/// `SecretsLogShowReportTests`.
@Suite(.scratchDirectory)
struct SecretsAuditSystemTests {
    /// The user signs in with a password through the app's sign-in sheet and gets a refresh token with a 60 s access
    /// token; the app refreshes it twice as the rig's clocks pass half of each lifetime; Bob invites the user to an
    /// encrypted room, the app joins it, requests a verification of Bob, sends a marker body and decrypts Bob's; the app
    /// quits and the agent owns the account and decrypts another of Bob's markers; each role logs the audit canary
    /// (`debug`, `.private`). No emission the tap heard holds the password, any access or refresh token the server
    /// handed out, or a marker body: every emission is searched, whatever task made it, so a value logged from a task
    /// outside the rig's crash world (a detached task, a thread of its own) is found too. Both canaries are heard from
    /// the rig's crash world, so the check can fail.
    ///
    /// Bob carries a display name and names the room, both distinctive, and every emission is also exported as "Export
    /// Logs…" writes it (`LogExportFile`, its line format and secret scan) from what the unified log shows in clear: the
    /// export holds none of the secrets, the bodies, the display name or the room name. The notifications the app and
    /// the agent posts for Bob's message, a banner that names him and the room, is among the emissions (`NotificationLog`),
    /// so the audit covers the notification lines; the poster's coalescing is passed after each of Bob's messages.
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
                rig.model.appendState(
                    type: "m.room.member", stateKey: bob.userId.rawValue, content: ["membership": "join", "displayname": .string(markers.displayName)],
                    from: bob.userId, in: room)
                rig.model.appendState(type: "m.room.name", stateKey: "", content: ["name": .string(markers.roomName)], from: bob.userId, in: room)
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
                try await rig.time.advance(by: PresentationReconciler.coalescing)
                let receivedByApp = try await app.eventStates([received], account: account)
                try await app.command("logCanary", ["text": .string(markers.appCanary)])
                _ = try await app.quit()
                let agent = try await rig.launch(.agent)
                _ = try await agent.waitForOwning(account)
                try await rig.time.settle()
                let receivedByAgent = try await bob.send(text: markers.receivedByAgent, in: room)
                try await rig.time.settle()
                try await rig.time.advance(by: PresentationReconciler.coalescing)
                let decryptedByAgent = try await agent.eventStates([receivedByAgent], account: account)
                try await agent.command("logCanary", ["text": .string(markers.agentCanary)])
                let everything = tap.records
                let heard = everything.filter { $0.origin == .crashWorld(rig.root.standardizedFileURL) }
                let secrets = [server.password] + server.issuedTokens + markers.bodies
                let leaks = everything.filter { record in secrets.contains { record.text.contains($0) } }
                let exported = try AuditExport.write(everything, to: rig.root.appending(path: "audit-export.log"))
                let exportedLeaks = (secrets + markers.names).filter { exported.contains($0) }
                let notificationLines = heard.filter { $0.category == .notifications && $0.text.contains("process: event ") }.map(\.text)

                // Assert
                #expect(server.refreshes == 2)
                #expect(server.issuedTokens.count == 6)
                #expect(receivedByApp.map(\.body) == [markers.received])
                #expect(decryptedByAgent.map(\.body) == [markers.receivedByAgent])
                #expect(leaks.isEmpty, "emissions holding a secret: \(leaks.prefix(5).map(\.text))")
                #expect(exportedLeaks.isEmpty, "the export holds: \(exportedLeaks)")
                #expect(notificationLines.contains { $0.hasPrefix("notification posted by the agent process: event ") }, "\(notificationLines)")
                #expect(heard.filter { $0.text.contains(markers.appCanary) }.map(\.level) == [.debug])
                #expect(heard.filter { $0.text.contains(markers.agentCanary) }.map(\.level) == [.debug])
            }
        }
    }

    /// Backbone 7.1's flood bound (attack R1-P17): nothing is logged per event above `debug` or per page above `info`,
    /// so catching up with an undecryptable backlog writes a handful of `notice`-or-above emissions however long it is.
    /// Bob floods an encrypted room with events no key will ever open (well-formed Megolm messages of 50 sessions never
    /// shared), first 100, then 1,000, each while the server holds the app's `/sync`. The server delivers each as
    /// tuwunel does: the released `/sync` gives the newest 20 (`SyncFilterLimits.liveCount`), `limited`, and the
    /// notification gap fill (PN 1.7.7) pages the rest in through 100-event `/messages` pages, every one of them inside
    /// the measured window, which ends when the rig is settled after the fill. Every event of both backlogs is placed,
    /// and the app's `notice`-or-above emissions while it handles each are the same lines (level, category and words;
    /// only the counts in them differ) and at most 20: ten times the backlog, and the further pages it takes, add no
    /// line, so a 5,000-event backlog (BB-A17) writes no more either. The sizes are 100 and 1,000 rather than BB-A17's 5,000 so
    /// the run stays under 10 s; the bound is the equality, which a line per page or per event would break at any size.
    ///
    /// The lines are compared as a multiset, not in the order the tap heard them, and the health changes apart from the
    /// rest: the delivery watchdog's own task samples the sync loop (PN 1.10.2), so whether it sees the released `/sync`
    /// receiving at all, and whether its `healthy` comes before or after the batch's crypto lines, follow scheduling,
    /// not the backlog. Each delivery starts and ends settled and healthy, and its one answered `/sync` is all the
    /// watchdog can see, so its health changes are none or exactly `catchingUp(slowLink)` then `healthy` for Alice's
    /// account, word for word: a health line per page or per event, a problem (a catch-up shown as `syncStalled`,
    /// against PN 1.10.1's "catchingUp is progress, never a problem") or a change from any other source fails it.
    @Test func undecryptableBacklogPagedInByTheGapFillWritesTheSameNoticesForAThousandEventsAsForAHundred() async throws {
        try await LogTap.listen { tap in
            try await HostRig.with(named: "secrets-backlog", timelineLimit: 20) { rig in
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
                let small = try await backlog.deliver(100, sessions: 50, through: app)
                let large = try await backlog.deliver(1_000, sessions: 50, through: app)

                // Assert
                #expect(small.placed == 100)
                #expect(large.placed == 1_000)
                #expect(small.pages >= 1, "the 80 events behind a 20-event /sync take at least one page of 100")
                #expect(large.pages >= 10, "the 980 events behind a 20-event /sync take at least ten pages of 100")
                #expect(large.lines == small.lines)
                #expect([[], backlog.catchUpAndBack].contains(small.healthChanges), "health changes: \(small.healthChanges.map(\.words))")
                #expect([[], backlog.catchUpAndBack].contains(large.healthChanges), "health changes: \(large.healthChanges.map(\.words))")
                #expect(large.notices.count <= 20, "notice-or-above emissions: \(large.notices.map(\.text))")
            }
        }
    }
}

/// An undecryptable backlog of one room on a `HostRig`: Megolm events of sessions whose keys nobody ever shares, sent
/// straight to the server as one sender while the server holds the recipient's `/sync`. The next `/sync` brings the
/// newest of them, `limited` (the rig's server gives at most its timeline limit), and the recipient's notification gap
/// fill pages the others in through `/messages`.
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
        /// How many events of the backlog the recipient's store holds placed once in the room's main sequence.
        let placed: Int
        /// How many `/messages` pages of the room the server answered from the release to the settle.
        let pages: Int
        /// The rig members' `notice`-or-above emissions from the first send to the settle after the gap fill.
        let notices: [LogRecord]

        /// The health changes among `notices` as lines, in the order the tap heard them: every change `HealthBoard`
        /// published, from any source, so a line that `catchUpAndBack` does not hold is seen whoever caused it.
        var healthChanges: [BacklogNotice] {
            notices.filter(BacklogNotice.isHealthChange).map(BacklogNotice.init)
        }

        /// Every other notice as a line, sorted, so lines that different tasks wrote compare as a multiset.
        var lines: [BacklogNotice] {
            notices.filter { !BacklogNotice.isHealthChange($0) }.map(BacklogNotice.init).sorted()
        }
    }

    /// The health changes one answered `/sync` lets the delivery watchdog publish for the recipient, in order: bytes
    /// that arrive before the response completes are `catchingUp(slowLink)`, and the completion is `healthy` again
    /// (PN 1.10.1, 1.10.2). A watchdog whose samples all fall before the bytes or after the completion publishes neither.
    var catchUpAndBack: [BacklogNotice] {
        [DeliveryHealth.catchingUp(.slowLink), .healthy].map { BacklogNotice(healthChangedTo: $0, account: recipient.key) }
    }

    /// Sends `count` undecryptable events over `sessions` new sessions while the recipient's `/sync` is held, releases
    /// it, and settles the rig, by which time the `limited` `/sync` and every gap-fill page it led to are handled; then
    /// reads, from `host`, the recipient's owner, where each event of the backlog is.
    func deliver(_ count: Int, sessions: Int, through host: RigHost) async throws -> Delivery {
        let senderKey = Self.randomBase64(bytes: 32)
        let sessionIds = (0..<sessions).map { _ in Self.randomBase64(bytes: 32) }
        let start = tap.records.count
        rig.model.holdSyncs(of: recipient.user)
        var sent: [EventId] = []
        for index in 0..<count {
            let content: JSONValue = [
                "algorithm": "m.megolm.v1.aes-sha2", "ciphertext": .string(Self.unopenableMessage(index: index / sessions)),
                "session_id": .string(sessionIds[index % sessions]), "sender_key": .string(senderKey), "device_id": "BACKLOG",
            ]
            sent.append(try await send(content, transaction: "backlog-\(UUID().uuidString)"))
        }
        let exchangesBefore = rig.server.exchanges.count
        rig.model.releaseSyncs(of: recipient.user)
        try await rig.time.settle()
        let world = LogOrigin.crashWorld(rig.root.standardizedFileURL)
        let notices = tap.records.dropFirst(start).filter { $0.origin == world && $0.level >= .notice }
        let pages = rig.server.exchanges.dropFirst(exchangesBefore).filter { isPage(of: $0.request) }.count
        let states = try await host.eventStates(sent, account: recipient.key)
        return Delivery(placed: states.filter { $0.placements == 1 }.count, pages: pages, notices: Array(notices))
    }

    /// Whether `request` is a `/messages` page of the room.
    private func isPage(of request: ServerRequest) -> Bool {
        let prefix = "/_matrix/client/v3/rooms/"
        guard request.method == .get, request.path.hasPrefix(prefix), request.path.hasSuffix("/messages") else {
            return false
        }
        return String(request.path.dropFirst(prefix.count).dropLast("/messages".count)).removingPercentEncoding == room.rawValue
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

/// A `notice`-or-above emission with its counts taken out: its level, category and words. Ordered by level, category
/// and words, so a delivery's lines sort into one order whichever task wrote each first.
struct BacklogNotice: Sendable, Equatable, Comparable {
    /// The level.
    let level: LogLevel
    /// The category.
    let category: LogCategory
    /// The text with every digit removed.
    let words: String

    /// The notice of `record`.
    init(_ record: LogRecord) {
        self.init(level: record.level, category: record.category, text: record.text)
    }

    /// The line `HealthBoard` writes when `account`'s delivery health becomes `health`: a change is a `notice` of
    /// the notifications category (backbone 7.1), the health's shape as `\(cases:)` gives it and the account in full,
    /// as the tap hears hashed values.
    init(healthChangedTo health: DeliveryHealth, account: AccountKey) {
        self.init(
            level: .notice, category: .notifications,
            text: "delivery health changed: \(LogCases.fullText(of: health)) for account \(account.rawValue)")
    }

    /// A notice of `text` at `level` in `category`, with every digit of `text` removed.
    private init(level: LogLevel, category: LogCategory, text: String) {
        self.level = level
        self.category = category
        words = String(text.unicodeScalars.filter { !CharacterSet.decimalDigits.contains($0) }.map(Character.init))
    }

    /// Whether `record` is a delivery health change (`HealthBoard`, PN 1.10), from whichever source caused it: the
    /// check on its words, not this filter, holds a delivery's changes to the watchdog's catch-up and back.
    static func isHealthChange(_ record: LogRecord) -> Bool {
        record.category == .notifications && record.text.hasPrefix("delivery health changed: ")
    }

    /// By level, then category, then words.
    static func < (lhs: BacklogNotice, rhs: BacklogNotice) -> Bool {
        if lhs.level != rhs.level {
            return lhs.level < rhs.level
        }
        if lhs.category != rhs.category {
            return lhs.category.rawValue < rhs.category.rawValue
        }
        return lhs.words < rhs.words
    }
}
#endif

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

    /// Bob's display name.
    var displayName: String {
        "Audit Display \(nonce)"
    }

    /// The room's name.
    var roomName: String {
        "Audit Room \(nonce)"
    }

    /// The names, user content an export never shows.
    var names: [String] {
        [displayName, roomName]
    }
}

#if DEBUG
/// The audit's emissions as "Export Logs…" writes them: each as the unified log shows it without its private data,
/// through the export's own line format and secret scan. It reads `LogRecord`s, which exist in debug builds only, as
/// the audit that calls it does.
enum AuditExport {
    /// Writes `records` to `file` and returns its text.
    static func write(_ records: [LogRecord], to file: URL) throws -> String {
        let entries = records.map { record in
            LogExportEntry(
                date: Date(timeIntervalSince1970: 1_791_000_000), processIdentifier: 1, process: "Fabric", category: record.category.rawValue,
                level: level(record.level), message: record.publicText)
        }
        _ = try LogExportFile.write(entries, scope: .thisProcess, to: file)
        return try String(contentsOf: file, encoding: .utf8)
    }

    /// The export's level of `level`.
    private static func level(_ level: LogLevel) -> LogExportLevel {
        switch level {
        case .debug: .debug
        case .info: .info
        case .notice: .notice
        case .error: .error
        case .fault: .fault
        }
    }
}
#endif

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
