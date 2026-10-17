import FabricCore
import FabricCrypto
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// BB-A17 (C63; backbone 7.1, 7.6; attacks R1-P17): secrets and user text never reach the unified log, and an
/// undecryptable backlog does not flood it. The compile-time half (every wrapper fails to compile in a logger) is
/// `scripts/check-unloggable.sh`, W0.2's; this is the run-time audit of PLAN W13.1.
@Suite(.serialized, .scratchDirectory)
struct SecretsAuditSystemTests {
    /// `secretsAndUserTextNeverReachLogs`: both host roles run from the audit bundle (`AuditBundle`: debug entries and
    /// private data of Fabric's subsystem persisted) on a server with 60 s access tokens. The user logs in with a
    /// password and a refresh token through the app host; the owner refreshes the token (twice or more, every answer
    /// recorded at the proxy); the user sets up recovery (the recovery key the sheet shows is noted in the root) and
    /// enables key backup; a verification request goes to Bob; the app sends an encrypted message with a marker body
    /// and decrypts Bob's marker; the agent takes over and decrypts another of Bob's markers; then Bob floods the room
    /// with 5,000 events no key will ever open (50 Megolm sessions never shared), sent while the agent is stopped so they
    /// wait as a backlog for its wake. Every entry of the run's processes, of
    /// every subsystem, is read back from `OSLogStore`: none holds the password, any access or refresh token the
    /// server issued, the recovery key in either form or a marker body; the control canary each host logged at
    /// `debug` with `.private` is found, so the check could fail; and catching up with the backlog wrote at most 20
    /// persisted lines (`notice` or above) of Fabric's subsystem (backbone 7.1; the system frameworks' own lines, such
    /// as CFNetwork's per-request notices, are not Fabric's to bound).
    ///
    /// Weaker oracle: Olm and Megolm key material never leaves Fabric in a form a counterpart can read back, so it is
    /// covered by the recovery key (which opens it all) and by the compile-time wrapper check rather than searched for
    /// byte by byte.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(30)))
    func secretsAndUserTextNeverReachLogs() async throws {
        // Arrange
        let audit = try AuditBundle.assembleHost()
        let variant = InstanceVariant(
            suite: "system", tokens: .shortLived(access: .seconds(60), refresh: .seconds(3_600), grace: .seconds(30), expiredRefresh: .softLogout))

        // Act
        let run = try await SystemScenario.with(variant: variant, binary: .at(audit.executable)) { scenario in
            try await AuditRun.perform(in: scenario)
        }

        // Assert
        let leaks = run.log.leaks(of: run.secrets)
        let backlogLines = run.log.persistedLines(from: run.backlog.start, to: run.backlog.end).filter { $0.subsystem == AuditLog.fabricSubsystem }
        #expect(leaks.isEmpty, "secrets in the log: \(leaks.prefix(10))")
        #expect(run.secrets.filter { $0.name.hasPrefix("refreshed") }.count >= 4, "secrets searched: \(run.secrets.map(\.name))")
        #expect(run.log.entries.filter { $0.subsystem == AuditLog.fabricSubsystem && $0.level == .debug }.count > 100)
        #expect(backlogLines.count <= 20, "Fabric's persisted lines during the backlog: \(backlogLines.count): \(backlogLines)")
    }
}

/// One audit run in a scenario whose hosts run from the audit bundle: the actions of BB-A17, then the log read back.
enum AuditRun {
    /// Logs in with a refresh token, lets the owner refresh, sets up recovery and backup, requests a verification, sends
    /// and decrypts markers in both roles, floods the room with an undecryptable backlog, logs each role's canary and
    /// reads the run's entries once both canaries are in the store.
    static func perform(in scenario: SystemScenario) async throws -> AuditOutcome {
        let start = Date()
        try await scenario.proxy.addRule(AuditTraffic.tokenAnswers, .record)
        let agent = try await scenario.launch(.agent)
        let app = try await scenario.launch(.app)
        let login = try await AuditTraffic.login(in: scenario)
        let account = try await AuditTraffic.provision(login, through: app, in: scenario)
        let bob = try await scenario.peer("bob")
        let observed = AuditTraffic.observed(account, through: bob, login: login)
        let room = try await AuditTraffic.sharedRoom(observed, with: bob, login: login, in: scenario)
        let markers = AuditMarkers()
        try await AuditTraffic.waitForRefreshes(2, in: scenario)
        try await app.setUpRecovery(observed, in: scenario)
        try await app.succeededIdentity("enableBackup", account: observed)
        try await AuditTraffic.requestVerification(of: bob, by: app, account: account)
        try await app.submitText(markers.sent, to: room, account: account.key)
        try await AuditTraffic.waitForEncryptedMessage(from: account, in: room, seenBy: bob, in: scenario)
        let received = try await bob.sendText(markers.received, to: room)
        try await scenario.waitForDecrypted([received], account: account, through: app)
        try await app.quit()
        try await agent.waitForOwning(account.key)
        let receivedByAgent = try await bob.sendText(markers.receivedByAgent, to: room)
        try await scenario.waitForDecrypted([receivedByAgent], account: account, through: agent)
        try await agent.controller.stop()
        let newest = try await AuditTraffic.undecryptableBacklog(5_000, sessions: 50, from: bob.account, in: room, scenario: scenario)
        let backlogStart = Date()
        try await agent.controller.resume()
        try await agent.command("wake")
        try await scenario.waitForPlaced([newest], account: account, through: agent, timeout: .seconds(300))
        let backlogEnd = Date()
        try await agent.command("logCanary", ["text": .string(markers.agentCanary)])
        let late = try await scenario.launch(.app)
        try await late.command("logCanary", ["text": .string(markers.appCanary)])
        let log = try await AuditLog.waitForCanaries([markers.agentCanary, markers.appCanary], since: start, pids: [agent.pid, app.pid, late.pid])
        return AuditOutcome(
            log: log, secrets: try await AuditSecrets.collect(login: login, markers: markers, scenario: scenario),
            backlog: DateInterval(start: backlogStart, end: backlogEnd))
    }
}

/// What an audit run produced.
struct AuditOutcome: Sendable {
    /// The run's entries.
    let log: AuditLog
    /// The values no entry may hold.
    let secrets: [AuditSecret]
    /// When the undecryptable backlog arrived and was stored.
    let backlog: DateInterval
}

/// A password login that asked for a refresh token, as the server answered it.
struct AuditLogin: Sendable {
    /// The user.
    let user: UserId
    /// The device.
    let device: DeviceId
    /// The access token.
    let accessToken: String
    /// The refresh token.
    let refreshToken: String
    /// The access token's lifetime in milliseconds.
    let expiresIn: Int64
    /// The login answer's `Date` header.
    let issuedAt: String
    /// The password the user typed.
    let password: String
}

/// The marker texts of one audit run: user text and canaries no log may hold, or must hold.
struct AuditMarkers: Sendable {
    /// A random part every marker carries, so no earlier run's entry can match.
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

    /// The agent host's canary.
    var agentCanary: String {
        "audit-canary-agent-\(nonce)"
    }

    /// The app host's canary.
    var appCanary: String {
        "audit-canary-app-\(nonce)"
    }
}

/// The values of a run the audit searches for.
enum AuditSecrets {
    /// The password, the login's tokens, every token pair the proxy saw the server hand out at a refresh, every recovery
    /// key the root's notes hold (display text, without its spaces, and Base64) and the three marker bodies.
    static func collect(login: AuditLogin, markers: AuditMarkers, scenario: SystemScenario) async throws -> [AuditSecret] {
        var secrets = [
            AuditSecret(name: "password", text: login.password), AuditSecret(name: "login access token", text: login.accessToken),
            AuditSecret(name: "login refresh token", text: login.refreshToken), AuditSecret(name: "sent marker", text: markers.sent),
            AuditSecret(name: "received marker", text: markers.received), AuditSecret(name: "agent marker", text: markers.receivedByAgent),
        ]
        for (index, answer) in try await scenario.proxy.recordedResponses().enumerated() where answer.path.hasSuffix("/refresh") && answer.status == 200 {
            let root = try JSONDocument.parse(Array(answer.body.utf8)).root
            secrets.append(AuditSecret(name: "refreshed access token \(index)", text: try root.decode(String.self, at: "access_token")))
            if let refresh = try? root.decode(String.self, at: "refresh_token") {
                secrets.append(AuditSecret(name: "refreshed refresh token \(index)", text: refresh))
            }
        }
        let notes = scenario.root.appending(path: "host-recovery-keys.jsonl", directoryHint: .notDirectory)
        for line in try String(contentsOf: notes, encoding: .utf8).split(separator: "\n") {
            let root = try JSONDocument.parse(Array(line.utf8)).root
            if let display = try? root.decode(String.self, at: "recoveryKey") {
                secrets.append(AuditSecret(name: "recovery key", text: display))
                secrets.append(AuditSecret(name: "recovery key without spaces", text: display.replacingOccurrences(of: " ", with: "")))
            }
            if let base64 = try? root.decode(String.self, at: "key") {
                secrets.append(AuditSecret(name: "recovery key bytes", text: base64))
            }
        }
        return secrets
    }
}

/// The traffic of the audit run.
enum AuditTraffic {
    /// The answers whose tokens the audit must know: logins and refreshes.
    static let tokenAnswers = ProxyMatch(path: "^/_matrix/client/v3/(login|refresh)$")

    /// Registers a user and logs a device in with its password and `refresh_token: true`, directly at the server.
    static func login(in scenario: SystemScenario) async throws -> AuditLogin {
        let user = try await scenario.instance.registerUser(prefix: "audit")
        let response = try await scenario.instance.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/login",
                body: [
                    "type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(user.userID.rawValue)], "password": .string(user.password),
                    "refresh_token": true,
                ]),
            as: nil
        ).requiring(status: 200..<300, path: "login")
        let root = try response.document().root
        guard let date = response.headers["date"] else {
            throw HarnessFailure.malformed(what: "login answer", reason: "no Date header")
        }
        return AuditLogin(
            user: user.userID, device: try root.decode(DeviceId.self, at: "device_id"), accessToken: try root.decode(String.self, at: "access_token"),
            refreshToken: try root.decode(String.self, at: "refresh_token"), expiresIn: try root.decode(Int64.self, at: "expires_in_ms"), issuedAt: date,
            password: user.password)
    }

    /// Signs `login` in through `host` with the proxy as homeserver, waits until the host owns it and committed its
    /// first batch; returns the account.
    static func provision(_ login: AuditLogin, through host: SystemHost, in scenario: SystemScenario) async throws -> SystemAccount {
        let result = try await host.command(
            "provision",
            [
                "user": .string(login.user.rawValue), "device": .string(login.device.rawValue), "accessToken": .string(login.accessToken),
                "refreshToken": .string(login.refreshToken), "expiresInMilliseconds": .number(JSONNumber(login.expiresIn)), "issuedAt": .string(login.issuedAt),
                "homeserver": .string(scenario.homeserver.absoluteString),
            ])
        let user = TestAccount(userID: login.user, deviceID: login.device, accessToken: login.accessToken, password: login.password)
        let account = SystemAccount(user: user, key: try result.decode(AccountKey.self, at: "account"))
        try await host.waitForOwning(account.key)
        try await scenario.waitForFirstBatch(of: account, through: host)
        return account
    }

    /// The account as the test's own oracle requests see it: its user, device and password with Bob's token, because
    /// the account's access token lives 60 s and the owner replaces it at every refresh; `/keys/query` answers the
    /// same for any asking user.
    static func observed(_ account: SystemAccount, through bob: NioPeer, login: AuditLogin) -> SystemAccount {
        SystemAccount(
            user: TestAccount(userID: login.user, deviceID: login.device, accessToken: bob.account.accessToken, password: login.password),
            key: account.key)
    }

    /// An encrypted room Bob creates with the account invited and joined (with the newest access token the server
    /// handed the account), once the account's device keys are published and Bob has synced.
    static func sharedRoom(_ observed: SystemAccount, with bob: NioPeer, login: AuditLogin, in scenario: SystemScenario) async throws -> RoomId {
        try await scenario.waitForDeviceKeys(of: observed)
        let room = try await bob.createRoom(name: "Audit", encryption: .encrypted, invite: [login.user])
        try await eventually("the account joins the audit room", timeout: .seconds(60), interval: .milliseconds(250)) {
            for token in try await accessTokens(login, in: scenario).reversed() {
                let response = try await scenario.instance.request(
                    RawAdminRequest(method: .post, path: "/_matrix/client/v3/join/\(room.rawValue)", body: [:]),
                    as: TestAccount(userID: login.user, deviceID: login.device, accessToken: token, password: login.password))
                if (200..<300).contains(response.status) {
                    return true
                }
            }
            return false
        }
        try await bob.syncOnce()
        return room
    }

    /// Every access token the server handed the account so far, oldest first: the login's and each refresh's.
    static func accessTokens(_ login: AuditLogin, in scenario: SystemScenario) async throws -> [String] {
        let refreshed = try await scenario.proxy.recordedResponses().filter { $0.path.hasSuffix("/refresh") && $0.status == 200 }.compactMap {
            try? JSONDocument.parse(Array($0.body.utf8)).root.decode(String.self, at: "access_token")
        }
        return [login.accessToken] + refreshed
    }

    /// Waits until the proxy recorded `count` more successful refresh answers than it had when the wait began.
    static func waitForRefreshes(_ count: Int, in scenario: SystemScenario) async throws {
        let before = try await refreshes(in: scenario)
        try await eventually("the owner refreshes its token \(count) more times", timeout: .seconds(Int64(count) * 75), interval: .milliseconds(500)) {
            try await refreshes(in: scenario) >= before + count
        }
    }

    /// The successful refresh answers recorded so far.
    private static func refreshes(in scenario: SystemScenario) async throws -> Int {
        try await scenario.proxy.recordedResponses().filter { $0.path.hasSuffix("/refresh") && $0.status == 200 }.count
    }

    /// Starts a verification of Bob from the user's device (EI 1.18, the security sheet's "Verify"), and waits until Bob
    /// is invited to the chat the request goes to.
    static func requestVerification(of bob: NioPeer, by host: SystemHost, account: SystemAccount) async throws {
        try await bob.syncOnce()
        let start: JSONValue = ["start": ["target": "user", "user": .string(bob.account.userID.rawValue)]]
        try await host.command(
            "submit", ["account": .string(account.key.rawValue), "raw": ["kind": "e2ee.verification", "payloadVersion": 1, "payload": start]])
        _ = try await eventuallyFinds("bob is invited to the verification chat", timeout: .seconds(90), interval: .milliseconds(200)) {
            try await bob.syncOnce().invited.first
        }
    }

    /// Waits until the server holds an encrypted event of `account`'s user in `room`, read as `bob`.
    static func waitForEncryptedMessage(from account: SystemAccount, in room: RoomId, seenBy bob: NioPeer, in scenario: SystemScenario) async throws {
        try await eventually("the app's encrypted message reaches the server", timeout: .seconds(90), interval: .milliseconds(200)) {
            try await scenario.serverMessages(in: room, as: bob.account).contains { event in
                (try? event.decode(String.self, at: "type")) == "m.room.encrypted"
                    && (try? event.decode(String.self, at: "sender")) == account.user.userID.rawValue
            }
        }
    }

    /// Sends `count` Megolm events from `sender` into `room` directly at the server, encrypted by `sessions` outbound
    /// sessions whose keys nobody ever shares (what a backlog from a device that never sent this one its keys looks
    /// like), eight at a time; returns the newest event (the last one sent).
    static func undecryptableBacklog(_ count: Int, sessions: Int, from sender: TestAccount, in room: RoomId, scenario: SystemScenario) async throws
        -> EventId
    {
        var outbound = try (0..<sessions).map { _ in try Megolm.newOutbound() }
        let senderKey = Self.randomBase64(bytes: 32)
        var contents: [JSONValue] = []
        for index in 0..<count {
            let slot = index % sessions
            let payload: JSONValue = ["type": "m.room.message", "content": ["msgtype": "m.text", "body": "withheld"], "room_id": .string(room.rawValue)]
            let encryption = try Megolm.encrypt(outbound[slot], payload.encoded())
            contents.append([
                "algorithm": "m.megolm.v1.aes-sha2", "ciphertext": .string(encryption.message.base64),
                "session_id": .string(outbound[slot].sessionId.value), "sender_key": .string(senderKey), "device_id": "AUDITBOB",
            ])
            outbound[slot] = encryption.successor
        }
        let parallel = 8
        var sent = 0
        while sent < count - 1 {
            let batch = contents[sent..<min(sent + parallel, count - 1)]
            try await withThrowingTaskGroup(of: EventId.self) { group in
                for content in batch {
                    group.addTask { try await scenario.sendDirect("m.room.encrypted", content, to: room, as: sender) }
                }
                try await group.waitForAll()
            }
            sent += batch.count
        }
        return try await scenario.sendDirect("m.room.encrypted", contents[count - 1], to: room, as: sender)
    }

    /// Unpadded Base64 of `bytes` random bytes.
    private static func randomBase64(bytes: Int) -> String {
        Data((0..<bytes).map { _ in UInt8.random(in: 0...255) }).base64EncodedString().replacingOccurrences(of: "=", with: "")
    }
}
