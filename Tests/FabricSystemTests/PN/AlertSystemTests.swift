import FabricCore
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Notifications that are not room events, and what the agent learns becoming visible to the app (PN 1.7.3 alert
/// sources, 1.8.7; PN-S49, PN-S50; EI multi-process 13; attack R1-B10): the agent-only system variants of W8.5's
/// integration tests.
@Suite(.serialized, .scratchDirectory)
struct AlertSystemTests {
    /// PN-S49, with only the agent running. `cancelled`: another device of the user (nio, logged in as the user) asks to
    /// verify: one `verificationRequest` notification; Verify on it asks for the flow's activation; the device cancels
    /// and the notification is withdrawn. `expired`: the same request, then the proxy shifts the `Date` header eleven
    /// minutes ahead: the notification is withdrawn by its homeserver-clock deadline. `inRoom`: bob sends an in-room
    /// request addressed to the user in a DM: exactly one notification, the alert, and none for the request event.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(5)), arguments: VerificationCase.casesOfThisRun)
    func verificationRequestWhileAppClosedIsNotified(request: VerificationCase) async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signedIn("verify", through: agent)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let center = CenterRecords(file: scenario.center)

            // Act
            let outcome = try await request.run(scenario: scenario, account: account, agent: agent, bob: bob, room: room, center: center)

            // Assert
            #expect(outcome.alerts == 1)
            #expect(outcome.withdrawn)
            #expect(outcome.eventNotifications == 0)
            #expect(outcome.activated == request.expectsActivation)
        }
    }

    /// PN-S50, with only the agent running: bob's cross-signing identity changes after the user saw it; a reply typed
    /// into the notification of bob's DM parks `blockedByPolicy`: one `responseNotSent` alert. An app launches and the
    /// user acknowledges the change (EI's `e2ee.pin` command, no retry): the reply is sent and the alert withdrawn.
    /// bob signs his device with each identity he publishes, as a client does on bootstrap, so the default policy
    /// shares the reply's key with it (C64) and bob can read the reply.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(6)))
    func blockedNotificationReplyRaisesNotSentAlert() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signedIn("blocked", through: agent)
            let bob = try await scenario.peer("bob")
            try await bob.syncOnce()
            _ = try await bob.peer.send("ext_ei_xsign_bootstrap", ["password": .string(bob.account.password)])
            _ = try await bob.peer.send("ext_ei_xsign_sign_device", ["device_id": .string(bob.account.deviceID.rawValue)])
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .encrypted)
            _ = try await bob.peer.send("start_sync", ["timeout_ms": 1_000])
            let center = CenterRecords(file: scenario.center)
            try await bob.sendText("before-change-s50", to: room)
            try await center.waitForEvents(["before-change-s50"])
            _ = try await bob.peer.send("ext_ei_xsign_bootstrap", ["password": .string(bob.account.password)])
            _ = try await bob.peer.send("ext_ei_xsign_sign_device", ["device_id": .string(bob.account.deviceID.rawValue)])
            let changed = try await bob.sendText("after-change-s50", to: room)
            try await scenario.waitForPlaced([changed], account: account, through: agent)
            let notification = try #require(try await center.waitForEvents(["after-change-s50"])["after-change-s50"]?.first)

            // Act
            try await agent.respond(to: notification, action: "reply", text: "reply-s50")
            let alert = try await center.waitForAdd("the not-sent alert") { $0.kind == .notSentAlert }
            let app = try await scenario.launch(.app)
            try await app.waitForOwning(account.key)
            try await app.command(
                "submit",
                ["account": .string(account.key.rawValue), "raw": ["kind": "e2ee.pin", "payloadVersion": 1, "payload": ["action": "acknowledge", "user": .string(bob.account.userID.rawValue)]]])
            let reply = try await bob.waitForMessage(body: "reply-s50", timeout: .seconds(90))
            try await eventually("the alert is withdrawn", timeout: .seconds(60), interval: .milliseconds(200)) {
                try !center.state().isDelivered(alert.request.identifier)
            }

            // Assert
            #expect(try center.adds(of: .notSentAlert).identifiers.count == 1)
            #expect(try reply.data.decode(String.self, at: "sender") == account.user.userID.rawValue)
            #expect(alert.presenter == "agent")
        }
    }

    /// EI multi-process 13: with only the agent running, it decrypts nio's encrypted DM, shows a verification request
    /// from another device of the user, and sends a reply typed into a notification; an app host then started with its
    /// runtime held (no sync of its own, reading only what the agent committed) sees the decrypted body, the sent reply
    /// in the room's timeline, and the verification alert's row.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(5)))
    func agentOnlyKeyVerificationAndReplyVisibleInAppWithoutRestart() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signedIn("visible", through: agent)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .encrypted)
            _ = try await bob.peer.send("start_sync", ["timeout_ms": 1_000])
            let center = CenterRecords(file: scenario.center)
            let secret = try await bob.sendText("secret-ei13", to: room)
            let posted = try await center.waitForEvents(["secret-ei13"])
            try await SecondDevicePeer.with(account, in: scenario) { device in
                try await device.requestVerification(of: account, transaction: "ei13")
            }
            try await center.waitForAdd("the verification alert") { $0.kind == .verificationAlert }
            try await agent.respond(to: try #require(posted["secret-ei13"]?.first), action: "reply", text: "reply-ei13")
            _ = try await bob.waitForMessage(body: "reply-ei13", timeout: .seconds(90))
            try await scenario.waitForOwnEvent("reply-ei13", in: room, account: account, through: agent)
            try await agent.quit()

            // Act
            let app = try await scenario.launch(.app, arguments: ["--runtime", "held"])
            let decrypted = try await app.eventStates([secret], account: account.key)
            let timeline = try await app.timeline(of: room, account: account.key)
            let alerts = try StoreRows(account, in: scenario).alerts()

            // Assert
            #expect(decrypted.first?.body == "secret-ei13")
            #expect(timeline.contains { $0.body == "reply-ei13" })
            #expect(alerts.contains { $0.kind == .verificationRequest })
        }
    }
}

/// The verification requests of PN-S49.
enum VerificationCase: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// The requesting device cancels.
    case cancelled
    /// The request expires on the homeserver clock.
    case expired
    /// An in-room request in a DM.
    case inRoom

    /// The name in test results.
    var testDescription: String {
        rawValue
    }

    /// The cases this run checks: all of them, but `inRoom` under the sweep's `hostile` profile, which moves every
    /// timeline event's timestamp ten years ahead, so EI rightly ignores the in-room request as one from the future
    /// (EI S9: more than 5 minutes ahead).
    static var casesOfThisRun: [VerificationCase] {
        allCases.filter { $0 != .inRoom || !HarnessEnvironment.current.profileSweep.runs(.hostile) }
    }

    /// Whether Verify is pressed (and an activation expected).
    var expectsActivation: Bool {
        self == .cancelled
    }

    /// Runs the case.
    func run(scenario: SystemScenario, account: SystemAccount, agent: SystemHost, bob: NioPeer, room: RoomId, center: CenterRecords)
        async throws -> VerificationOutcome
    {
        switch self {
        case .cancelled, .expired:
            return try await SecondDevicePeer.with(account, in: scenario) { device in
                try await device.requestVerification(of: account, transaction: "s49-\(rawValue)")
                let alert = try await center.waitForAdd("the verification alert") { $0.kind == .verificationAlert }
                var activated = false
                if case .cancelled = self {
                    try await agent.respond(to: alert, action: "verify")
                    activated = !(agent.channel.events(named: "launch") + agent.channel.events(named: "activation")).isEmpty
                    try await device.cancelVerification(of: account, transaction: "s49-\(rawValue)")
                } else {
                    try await scenario.proxy.setProfiles([.skewedAge(age: .zero, timestamp: .zero, date: .seconds(660))])
                    try await bob.sendText("tick-s49", to: room)
                }
                try await eventually("the alert is withdrawn", timeout: .seconds(90), interval: .milliseconds(200)) {
                    try !center.state().isDelivered(alert.request.identifier)
                }
                return VerificationOutcome(
                    alerts: try center.adds(of: .verificationAlert).identifiers.count, withdrawn: true, eventNotifications: 0, activated: activated)
            }
        case .inRoom:
            _ = try await bob.peer.send("ext_ei_verify_identity", ["password": .string(bob.account.password)])
            let request = try await bob.send(
                "m.room.message",
                [
                    "msgtype": "m.key.verification.request", "body": "bob wants to verify", "to": .string(account.user.userID.rawValue),
                    "from_device": .string(bob.account.deviceID.rawValue), "methods": ["m.sas.v1"],
                ], to: room)
            try await scenario.waitForPlaced([request], account: account, through: agent)
            let alert = try await center.waitForAdd("the verification alert") { $0.kind == .verificationAlert }
            try await bob.send(
                "m.key.verification.cancel", ["code": "m.user", "reason": "cancelled", "m.relates_to": ["rel_type": "m.reference", "event_id": .string(request.rawValue)]],
                to: room)
            try await eventually("the alert is withdrawn", timeout: .seconds(90), interval: .milliseconds(200)) {
                try !center.state().isDelivered(alert.request.identifier)
            }
            let eventAdds = try center.adds(of: .event).filter { $0.text.contains("bob wants to verify") }
            return VerificationOutcome(
                alerts: try center.adds(of: .verificationAlert).identifiers.count, withdrawn: true, eventNotifications: eventAdds.count, activated: false)
        }
    }
}

/// What a PN-S49 case observed.
struct VerificationOutcome: Sendable {
    /// Distinct verification alerts.
    let alerts: Int
    /// The alert was withdrawn.
    let withdrawn: Bool
    /// Event notifications for the request.
    let eventNotifications: Int
    /// Verify asked for an activation.
    let activated: Bool
}

/// A nio peer logged in as Fabric's user on a second device (another Fabric device's stand-in), with EI's verification
/// driver: it publishes the user's cross-signing identity and signs itself with it (as the W8.5 integration variant's
/// driver does), and the body runs once the agent's store holds the device signed by that identity's self-signing key,
/// so its requests are judged as coming from a cross-signed own device (EI 1.24) whatever order the key change and
/// the agent's queries took; started and stopped around the body so it never outlives it.
struct SecondDevicePeer: Sendable {
    /// The peer.
    let peer: NioPeer

    /// Runs `body` with a second device of `account`'s user.
    static func with<Result: Sendable>(_ account: SystemAccount, in scenario: SystemScenario, _ body: (SecondDevicePeer) async throws -> Result) async throws -> Result {
        let session = try await SecondSession.login(account.user, in: scenario)
        let extensions = HarnessEnvironment.current.peersDirectory.appending(path: "EI", directoryHint: .isDirectory)
        let peer = try await NioPeer.start(account: session.account, homeserver: scenario.instance.baseURL, extensions: [extensions])
        do {
            try await peer.syncOnce()
            let identity = try await peer.peer.send("ext_ei_verify_identity", ["password": .string(account.user.password)])
            try await scenario.waitForCrossSigned(
                session.account.deviceID, of: account, selfSigning: try identity.decode(String.self, at: "self_signing"))
            let result = try await body(SecondDevicePeer(peer: peer))
            await peer.stop()
            return result
        } catch {
            await peer.stop()
            throw error
        }
    }

    /// Sends `m.key.verification.request` to `account`'s device (EI 1.24: a request from an own device).
    func requestVerification(of account: SystemAccount, transaction: String) async throws {
        let now = Int64(Date().timeIntervalSince1970 * 1_000)
        _ = try await peer.peer.send(
            "ext_ei_verify_send",
            [
                "type": "m.key.verification.request", "user": .string(account.user.userID.rawValue), "device": .string(account.user.deviceID.rawValue),
                "content": [
                    "from_device": .string(peer.account.deviceID.rawValue), "methods": ["m.sas.v1"], "timestamp": .number(JSONNumber(now)),
                    "transaction_id": .string(transaction),
                ],
            ])
    }

    /// Sends `m.key.verification.cancel` for `transaction` to `account`'s device.
    func cancelVerification(of account: SystemAccount, transaction: String) async throws {
        _ = try await peer.peer.send(
            "ext_ei_verify_send",
            [
                "type": "m.key.verification.cancel", "user": .string(account.user.userID.rawValue), "device": .string(account.user.deviceID.rawValue),
                "content": ["code": "m.user", "reason": "cancelled by the test", "transaction_id": .string(transaction)],
            ])
    }
}

extension SystemScenario {
    /// Waits until `account`'s store holds `device` of the account's user with a signature by the self-signing key
    /// `selfSigning` (unpadded base64), and that key as the user's valid self-signing key: the owner queried the
    /// user's keys after the device signed itself. A query having happened is not enough, since the one that ran
    /// after the device's own keys appeared can precede its cross-signature.
    func waitForCrossSigned(_ device: DeviceId, of account: SystemAccount, selfSigning: String) async throws {
        let rows = StoreRows(account, in: self)
        let query = """
            SELECT COUNT(*) FROM device AS d JOIN user_ref AS u ON u.user_nid = d.user_nid
            WHERE u.user_id = '\(account.user.userID.rawValue)' AND d.device_id = '\(device.rawValue)' AND d.listing = 1
              AND instr(CAST(d.signed_json AS TEXT), 'ed25519:\(selfSigning)') > 0
              AND EXISTS (
                SELECT 1 FROM cross_signing_key AS k
                WHERE k.user_nid = d.user_nid AND k.usage = 2 AND k.validity = 1 AND instr(CAST(k.signed_json AS TEXT), '\(selfSigning)') > 0)
            """
        try await eventually("the second device is stored cross-signed", timeout: .seconds(60), interval: .milliseconds(200)) {
            try rows.integer(query) == 1
        }
    }

    /// Waits until `account`'s timeline of `room`, read through `host`, holds an event whose body is `body`.
    func waitForOwnEvent(_ body: String, in room: RoomId, account: SystemAccount, through host: SystemHost) async throws {
        try await eventually("\(body) is in the timeline", timeout: .seconds(90), interval: .milliseconds(200)) {
            ((try? await host.timeline(of: room, account: account.key)) ?? []).contains { $0.body == body }
        }
    }
}
