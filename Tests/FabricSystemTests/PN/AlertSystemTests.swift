import FabricAPI
import FabricCore
import FabricE2EE
@testable import FabricHostKit
import FabricJSON
import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import Foundation
import Testing

/// Notifications that are not room events, and what the agent learns becoming visible to the app (PN 1.7.3 alert
/// sources, 1.8.7; PN-S49, PN-S50; EI multi-process 13; EI S9; attack R1-B10) on the in-process `HostRig`: the account's
/// other device (`CatchUpRig.otherDevice`) publishes the user's cross-signing identity and signs itself with it, so its
/// requests come from a cross-signed own device (EI 1.24); bob is an `InProcessPeer` that encrypts with Megolm. Every
/// read follows a settle, and the homeserver-clock deadlines are crossed by shifting the server's `Date` header.
@Suite(.scratchDirectory)
struct AlertSystemTests {
    /// PN-S49, with only the agent running. `cancelled`: the user's other device asks to verify: one
    /// `verificationRequest` alert; Verify on it asks for the flow's activation; the device cancels and the alert is
    /// withdrawn. `expired`: the same request, then the server's `Date` header jumps eleven minutes ahead on the sync
    /// that brings bob's next message while no clock of the agent moves: only the alert's own deadline on the
    /// homeserver clock (`notify_alert.expires_at`, PN 1.7.3) can withdraw it, and it does. `inRoom`: bob sends an
    /// in-room request addressed to the user in their DM: exactly one notification, the alert, and none for the request
    /// event; bob's cancel withdraws it. `inRoomFromTheFuture`: the
    /// same request served with an `origin_server_ts` ten minutes ahead of the homeserver clock (a hostile or skewed
    /// server, EI S9: more than 5 minutes ahead is ignored): no alert and no notification at all.
    @Test(arguments: VerificationCase.allCases)
    func verificationRequestWhileTheAppIsClosedIsNotifiedOnTheRig(request: VerificationCase) async throws {
        try await HostRig.with(named: "s49-\(request.rawValue)") { rig in
            // Arrange
            let catchUp = try await CatchUpRig.make(in: rig, role: .agent)
            let room = try await catchUp.pairRooms(1)[0]

            // Act
            let outcome = try await request.run(catchUp, room: room)

            // Assert
            #expect(outcome.alerts == request.expectedAlerts)
            #expect(outcome.withdrawn == request.expectsWithdrawal)
            #expect(outcome.eventNotifications == 0)
            #expect(outcome.activated == request.expectsActivation)
            #expect(outcome.presenters.allSatisfy { $0 == "agent" })
        }
    }

    /// PN-S50, with only the agent running: bob's cross-signing identity changes after the user saw it; a reply typed
    /// into the notification of bob's DM parks `blockedByPolicy`: one `responseNotSent` alert, and nothing reaches bob.
    /// An app launches and the user acknowledges the change (EI's `e2ee.pin` command, no retry): the reply is sent,
    /// bob decrypts it, and the alert is withdrawn.
    @Test func blockedNotificationReplyRaisesOneNotSentAlertUntilTheChangeIsAcknowledged() async throws {
        try await HostRig.with(named: "s50-blocked") { rig in
            // Arrange
            let keys = try await RigKeys.make(in: rig, role: .agent)
            let catchUp = keys.catchUp
            let bob = catchUp.bob
            try await bob.publishCrossSigning()
            try await catchUp.settlePresented()
            try await bob.send(text: "before-change-s50", in: keys.room)
            try await catchUp.settlePresented()
            let owner = try #require(await catchUp.owner.member.runtime.coordinator.runtime(of: catchUp.account.key))
            let peer = bob.userId
            let now = catchUp.owner.time.timeSource.continuousNow
            let context = CommitContext(attention: .none, now: now, receivedAt: now)
            rig.time.stimulus()
            try await CrashPoints.withScope(catchUp.owner.scope) {
                _ = try await owner.writer.write(.commandImport(TraceID.random()), context: context) { txn throws(StoreFailure) in
                    guard case .interned(let nid) = try txn.lookup(peer), case .found(let pin) = try IdentityPins.pin(of: nid, in: txn) else {
                        throw .constraint(ConstraintName(kind: .storeInvariant, detail: "expected the sender's master pin"))
                    }
                    _ = try IdentityPins.adoptVerified(peer, master: pin.masterKey, in: &txn)
                }
            }
            let notification = try #require(try rig.center.eventAdds(byText: ["before-change-s50"])["before-change-s50"]?.first)
            try await bob.publishCrossSigning()
            try await catchUp.settlePresented()

            // Act
            try await catchUp.owner.respond(to: notification, action: "reply", text: "reply-s50")
            try await catchUp.settlePresented()
            let alerts = try rig.center.adds(of: .notSentAlert)
            try await bob.sync()
            let readBeforeAcknowledging = await RigAlerts.bodies(from: catchUp.account.user.userId, in: keys.room, of: bob)
            let app = try await rig.launch(.app)
            _ = try await app.waitForOwning(catchUp.account.key)
            try await catchUp.settlePresented()
            try await app.command(
                "submit",
                [
                    "account": .string(catchUp.account.key.rawValue),
                    "raw": [
                        "kind": "e2ee.pin", "payloadVersion": 1, "payload": ["action": "acknowledge", "user": .string(bob.userId.rawValue)],
                    ],
                ])
            try await catchUp.settlePresented()
            try await bob.sync()
            let read = await RigAlerts.bodies(from: catchUp.account.user.userId, in: keys.room, of: bob)
            let alert = try #require(alerts.first)

            // Assert
            #expect(alerts.identifiers.count == 1)
            #expect(alert.presenter == "agent")
            #expect(!readBeforeAcknowledging.contains("reply-s50"))
            #expect(read.filter { $0 == "reply-s50" }.count == 1)
            #expect(try !rig.center.state().isDelivered(alert.request.identifier))
            #expect(try rig.center.adds(of: .notSentAlert).identifiers.count == 1)
        }
    }

    /// EI multi-process 13: with only the agent running, it decrypts bob's encrypted DM, shows a verification request
    /// from the user's other device, and sends a reply typed into a notification, which bob decrypts; the agent quits,
    /// and an app started with its runtime held (no sync of its own, reading only what the agent committed) sees the
    /// decrypted body, the sent reply in the room's timeline, and the verification alert's row.
    @Test func agentOnlyKeyVerificationAndReplyAreVisibleInAHeldAppMember() async throws {
        try await HostRig.with(named: "ei13-visible") { rig in
            // Arrange
            let keys = try await RigKeys.make(in: rig, role: .agent)
            let catchUp = keys.catchUp
            let secret = try await catchUp.bob.send(text: "secret-ei13", in: keys.room)
            try await catchUp.settlePresented()
            let posted = try #require(try rig.center.eventAdds(byText: ["secret-ei13"])["secret-ei13"]?.first)
            let device = try await RigOwnDevice.crossSigned(catchUp)
            try await device.requestVerification(transaction: "ei13")
            try await catchUp.settlePresented()
            let verificationAlerts = try rig.center.adds(of: .verificationAlert).identifiers.count
            try await catchUp.owner.respond(to: posted, action: "reply", text: "reply-ei13")
            try await catchUp.settlePresented()
            try await catchUp.bob.sync()
            let bobRead = await RigAlerts.bodies(from: catchUp.account.user.userId, in: keys.room, of: catchUp.bob)
            _ = try await catchUp.owner.quit()
            let mark = rig.server.exchanges.count

            // Act
            let app = try await rig.launch(.app, ["--runtime", "held"])
            try await rig.time.settle()
            let decrypted = try await app.eventStates([secret], account: catchUp.account.key)
            let timeline = try await app.timeline(of: keys.room, account: catchUp.account.key)
            let alerts = try catchUp.store.alerts()

            // Assert
            #expect(verificationAlerts == 1)
            #expect(bobRead.filter { $0 == "reply-ei13" }.count == 1)
            #expect(decrypted.first?.body == "secret-ei13")
            #expect(timeline.filter { $0.body == "reply-ei13" }.count == 1)
            #expect(alerts.contains { $0.kind == .verificationRequest })
            #expect(RigRequests.made(by: catchUp.account, in: Array(rig.server.exchanges.dropFirst(mark))).isEmpty)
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
    /// An in-room request whose `origin_server_ts` is ten minutes ahead of the homeserver clock.
    case inRoomFromTheFuture

    /// The name in test results.
    var testDescription: String {
        rawValue
    }

    /// How far ahead of the homeserver clock `inRoomFromTheFuture`'s request is stamped.
    static let futureShift = Duration.seconds(600)
    /// Eleven minutes, the `Date` shift of `expired`: past the 10-minute life of a verification request (EI 1.24).
    static let expiry = Duration.seconds(660)

    /// Whether Verify is pressed (and an activation expected).
    var expectsActivation: Bool {
        self == .cancelled
    }

    /// The distinct verification alerts the case shows.
    var expectedAlerts: Int {
        self == .inRoomFromTheFuture ? 0 : 1
    }

    /// Whether the case ends with its alert withdrawn.
    var expectsWithdrawal: Bool {
        self != .inRoomFromTheFuture
    }

    /// Runs the case on an agent that owns the account and its direct room with bob, settled.
    func run(_ catchUp: CatchUpRig, room: RoomId) async throws -> VerificationOutcome {
        let rig = catchUp.rig
        let agent = catchUp.owner
        switch self {
        case .cancelled, .expired:
            let device = try await RigOwnDevice.crossSigned(catchUp)
            try await device.requestVerification(transaction: "s49-\(rawValue)")
            try await catchUp.settlePresented()
            let alert = try #require(try rig.center.adds(of: .verificationAlert).first)
            var activated = false
            if case .cancelled = self {
                try await agent.respond(to: alert, action: "verify", text: "")
                try await catchUp.settlePresented()
                activated = !(agent.events(named: "launch") + agent.events(named: "activation")).isEmpty
                try await device.cancelVerification(transaction: "s49-\(rawValue)")
            } else {
                rig.server.shape(.sync, .shiftingDate(Self.expiry))
                try await catchUp.bob.send(text: "tick-s49", in: room)
            }
            try await catchUp.settlePresented()
            return try VerificationOutcome(alert: alert, in: rig, eventNotifications: 0, activated: activated)
        case .inRoom, .inRoomFromTheFuture:
            try await catchUp.bob.uploadKeys()
            try await catchUp.bob.publishCrossSigning()
            try await catchUp.settlePresented()
            if case .inRoomFromTheFuture = self {
                let stamp = rig.server.now.advanced(by: Self.futureShift).milliseconds
                rig.server.shape(
                    .sync, .setting(JSONPath(.key("rooms"), .key("join"), .key(room.rawValue), .key("timeline"), .key("events"), .each, .key("origin_server_ts")), .number(JSONNumber(stamp))))
            }
            let request = try await catchUp.bob.send(
                [
                    "msgtype": "m.key.verification.request", "body": "bob wants to verify", "to": .string(catchUp.account.user.userId.rawValue),
                    "from_device": .string(catchUp.bob.deviceId.rawValue), "methods": ["m.sas.v1"],
                ], type: "m.room.message", in: room)
            try await catchUp.settlePresented()
            let placed = try await agent.eventStates([request], account: catchUp.account.key)
            let shown = try rig.center.adds(of: .verificationAlert).first
            try await catchUp.bob.send(
                ["code": "m.user", "reason": "cancelled", "m.relates_to": ["rel_type": "m.reference", "event_id": .string(request.rawValue)]],
                type: "m.key.verification.cancel", in: room)
            try await catchUp.settlePresented()
            let eventAdds = try rig.center.adds(of: .event).filter { $0.text.contains("bob wants to verify") }
            guard placed.first?.placements == 1 else {
                throw RigAlertFailure.notPlaced(request)
            }
            guard let shown else {
                return VerificationOutcome(alerts: 0, withdrawn: false, eventNotifications: eventAdds.count, activated: false, presenters: [])
            }
            return try VerificationOutcome(alert: shown, in: rig, eventNotifications: eventAdds.count, activated: false)
        }
    }
}

/// What a PN-S49 case observed.
struct VerificationOutcome: Sendable {
    /// Distinct verification alerts.
    let alerts: Int
    /// The first alert is no longer delivered.
    let withdrawn: Bool
    /// Event notifications for the request.
    let eventNotifications: Int
    /// Verify asked for an activation.
    let activated: Bool
    /// The presenters that added a verification alert.
    let presenters: [String]

    /// An outcome from its parts.
    init(alerts: Int, withdrawn: Bool, eventNotifications: Int, activated: Bool, presenters: [String]) {
        self.alerts = alerts
        self.withdrawn = withdrawn
        self.eventNotifications = eventNotifications
        self.activated = activated
        self.presenters = presenters
    }

    /// The outcome of a case whose first alert was `alert`, read from `rig`'s center after a settle.
    init(alert: CenterAdd, in rig: HostRig, eventNotifications: Int, activated: Bool) throws {
        let adds = try rig.center.adds(of: .verificationAlert)
        self.init(
            alerts: adds.identifiers.count, withdrawn: try !rig.center.state().isDelivered(alert.request.identifier),
            eventNotifications: eventNotifications, activated: activated, presenters: adds.map(\.presenter))
    }
}

/// Why an alert scenario could not go on.
enum RigAlertFailure: Error, Equatable {
    /// The owner never placed the request event.
    case notPlaced(EventId)
    /// The owner's store does not hold the user's other device cross-signed after it published the identity.
    case notCrossSigned(DeviceId)
}

/// The account's other device as a cross-signed own device (EI 1.24): it uploads its keys, publishes the user's
/// cross-signing identity and signs itself with it; `crossSigned` returns once the owner's store holds it signed by
/// that self-signing key.
struct RigOwnDevice: Sendable {
    /// The account and its counterparts.
    let catchUp: CatchUpRig

    /// Makes the account's other device a cross-signed own device and settles; fails when the owner's store does not
    /// hold it so.
    static func crossSigned(_ catchUp: CatchUpRig) async throws -> RigOwnDevice {
        try await catchUp.otherDevice.uploadKeys()
        let selfSigning = try await catchUp.otherDevice.publishCrossSigning()
        try await catchUp.settlePresented()
        guard try catchUp.store.integer(storedCrossSigned(catchUp.otherAccount, selfSigning: selfSigning)) == 1 else {
            throw RigAlertFailure.notCrossSigned(catchUp.otherAccount.deviceId)
        }
        return RigOwnDevice(catchUp: catchUp)
    }

    /// Sends `m.key.verification.request` to the account's device, stamped with the homeserver clock.
    func requestVerification(transaction: String) async throws {
        let device = catchUp.otherAccount.deviceId
        try await catchUp.otherDevice.sendToDevice(
            type: "m.key.verification.request",
            content: [
                "from_device": .string(device.rawValue), "methods": ["m.sas.v1"], "timestamp": .number(JSONNumber(catchUp.rig.server.now.milliseconds)),
                "transaction_id": .string(transaction),
            ], to: catchUp.account.user.userId, device: catchUp.account.user.deviceId)
    }

    /// Sends `m.key.verification.cancel` for `transaction` to the account's device.
    func cancelVerification(transaction: String) async throws {
        try await catchUp.otherDevice.sendToDevice(
            type: "m.key.verification.cancel", content: ["code": "m.user", "reason": "cancelled by the test", "transaction_id": .string(transaction)],
            to: catchUp.account.user.userId, device: catchUp.account.user.deviceId)
    }

    /// The query counting `device` stored as a listed device of the user with a signature by the self-signing key
    /// `selfSigning`, and that key as the user's valid self-signing key.
    private static func storedCrossSigned(_ device: ModelAccount, selfSigning: String) -> String {
        """
        SELECT COUNT(*) FROM device AS d JOIN user_ref AS u ON u.user_nid = d.user_nid
        WHERE u.user_id = '\(device.userId.rawValue)' AND d.device_id = '\(device.deviceId.rawValue)' AND d.listing = 1
          AND instr(CAST(d.signed_json AS TEXT), 'ed25519:\(selfSigning)') > 0
          AND EXISTS (
            SELECT 1 FROM cross_signing_key AS k
            WHERE k.user_nid = d.user_nid AND k.usage = 2 AND k.validity = 1 AND instr(CAST(k.signed_json AS TEXT), '\(selfSigning)') > 0)
        """
    }
}

/// Readings of the alert scenarios.
enum RigAlerts {
    /// The bodies `peer` read in `room` from `sender`, decrypted or in the clear, in order.
    static func bodies(from sender: UserId, in room: RoomId, of peer: InProcessPeer) async -> [String] {
        var bodies: [String] = []
        for message in await peer.messages(in: room) where message.sender == sender.rawValue {
            if let body = message.body {
                bodies.append(body)
            }
        }
        return bodies
    }
}
