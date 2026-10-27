import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// What a guest's owner sends in both roles (EI 1.36, PN 1.3.7, DC 9.10; PLAN W12.4): the production compositions of
/// the app and the agent behind the proxy's `guest_strict` rule, whose own oracle of `guest_access.md` refuses and counts
/// any request a guest token may not send. A nio peer is the other person. Each case runs plain and under the
/// `spec-minimum` and `hostile` proxy profiles.
@Suite(.serialized, .scratchDirectory)
struct GuestOwnerSystemTests {
    /// Launch and first sync; nio's plain and encrypted messages, a mention, an undecryptable event and a key request
    /// nio addresses to the guest's device (closed without an answer); the guest marks a room unread, opens it and sends
    /// a message with an emoji from the production composer; nio removes the guest from one room unseen and the proxy then answers three `/sync`
    /// continuations with `M_UNKNOWN_POS`, so the continuity-loss skeleton leaves that room out; a boot-session change;
    /// an app-to-agent handover, the agent's Reply, Mark as Read and Accept of nio's direct invite, and back to the app.
    /// `guest_strict` refused nothing (every request of the guest token was a listed operation), no host logged a local
    /// guest refusal, the guest's token sent no key request, forwarded key or withheld notice and no `/joined_rooms` or
    /// `/keys/changes`, the removed room is left in the store, and the mention and the invite notified once each.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(20)), arguments: SalvageProfile.allCases)
    func guestOwnerSendsOnlyListedRequestsAtLaunchInTheBackgroundAndInTheAgent(_ profile: SalvageProfile) async throws {
        try await GuestSystem.with(profile) { guests in
            // Arrange
            let scenario = guests.scenario
            let nio = try await scenario.peer("nioguestpeer")
            let center = CenterRecords(file: scenario.center)
            let app = try await scenario.launch(.app)
            let guest = try await guests.signInGuest(through: app)
            let account = SystemAccount(user: guest.user, key: guest.key)
            let plain = try await guests.guestRoom(by: nio.account)
            let encrypted = try await guests.guestRoom(by: nio.account, encrypted: true)
            let removed = try await guests.guestRoom(by: nio.account)
            try await guests.join(guest, to: [plain, encrypted, removed], through: app, seenBy: nio.account)
            try await scenario.waitForDeviceKeys(of: account)
            try await nio.syncOnce()
            let mark = try await scenario.proxy.logMark()

            // Act
            _ = try await nio.sendText("plain-g1", to: plain)
            let secret = try await nio.sendText("secret-g1", to: encrypted)
            let mention = try await nio.sendMention("mention-g1", of: guest.user.userID, to: plain)
            try await eventually("the guest decrypts nio's message", timeout: .seconds(90), interval: .milliseconds(200)) {
                try await app.eventStates([secret], account: guest.key).first?.body == "secret-g1"
            }
            try await GuestOwnerSteps.undecryptableEventAndKeyRequest(to: guest, in: encrypted, from: nio)
            try await GuestOwnerSteps.markUnreadOpenAndSend(plain, upTo: mention, guest: guest, through: app, nio: nio, guests: guests)
            try await GuestOwnerSteps.removeUnseenThenLoseContinuity(guest, from: removed, waking: plain, through: app, nio: nio, guests: guests)
            try await app.quit()
            let rebooted = try await scenario.launch(.app, arguments: ["--boot-session", "0123456789abcdef0123456789abcdef"])
            try await rebooted.waitForOwning(guest.key, timeout: .seconds(90))
            try await eventually("the guest syncs after the boot-session change", timeout: .seconds(90), interval: .milliseconds(200)) {
                try await rebooted.syncToken(of: guest.key) != nil
            }
            try await rebooted.quit()
            let agent = try await scenario.launch(.agent)
            try await agent.waitForOwning(guest.key, timeout: .seconds(90))
            let direct = try await GuestOwnerSteps.agentRepliesMarksReadAndAccepts(guest, through: agent, in: plain, nio: nio, center: center, guests: guests)
            let back = try await scenario.launch(.app)
            try await back.waitForOwning(guest.key, timeout: .seconds(90))
            try await eventually("the app syncs the guest again", timeout: .seconds(90), interval: .milliseconds(200)) {
                try await back.syncToken(of: guest.key) != nil
            }
            let removedOwn = try await back.probe("room", account: guest.key, room: removed).decode(Int64.self, at: "own")
            let state = try await scenario.proxy.guestState()
            let refusedByProxy = try await guests.strictRefusals()
            let log = try await scenario.proxy.log(since: mark).filter { $0.accessToken == guest.user.accessToken }
            let refusals = try [app, rebooted, agent, back].flatMap { host in
                try HostLog.messages(of: host.pid, containing: "is not on guest_access.md's list")
            }
            let mentionAdds = try center.eventAdds(containing: "mention-g1")
            let inviteAdds = try center.adds(of: .invite)
            let directMembership = try await guests.membership(of: guest.user.userID, in: direct, as: nio.account)

            // Assert
            #expect(state.forbidden == 0, "\(refusedByProxy)")
            #expect(refusals.isEmpty, "\(refusals)")
            #expect(!log.isEmpty)
            #expect(log.filter { $0.path.contains("/sendToDevice/m.room_key_request/") || $0.path.contains("/sendToDevice/m.forwarded_room_key/") || $0.path.contains("/sendToDevice/m.room_key.withheld/") }.isEmpty)
            #expect(log.filter { $0.path.hasSuffix("/joined_rooms") || $0.path.hasSuffix("/keys/changes") }.isEmpty)
            #expect(removedOwn == GuestOwnerSteps.leftCode)
            #expect(mentionAdds.count == 1)
            #expect(inviteAdds.count == 1)
            #expect(directMembership == "join")
        }
    }
}

/// The steps of the guest owner's scenario.
enum GuestOwnerSteps {
    /// `room_meta.own_membership` of a left room.
    static let leftCode: Int64 = 4

    /// nio sends an encrypted event no session of the guest's store can open, and a room-key request addressed to the
    /// guest's device.
    static func undecryptableEventAndKeyRequest(to guest: SystemGuest, in room: RoomId, from nio: NioPeer) async throws {
        let room = GuestSystem.encoded(room.rawValue)
        try await nio.raw(
            "PUT", "/_matrix/client/v3/rooms/\(room)/send/m.room.encrypted/undecryptable-g1",
            body: [
                "algorithm": "m.megolm.v1.aes-sha2", "ciphertext": "AwgAEhAgnotarealsession", "sender_key": "c2VuZGVya2V5c2VuZGVya2V5c2VuZGVya2V5c2Vu",
                "session_id": "bm90YXNlc3Npb25ub3Rhc2Vzc2lvbm5vdGFzZXNz", "device_id": .string(nio.account.deviceID.rawValue),
            ])
        try await nio.raw(
            "PUT", "/_matrix/client/v3/sendToDevice/m.room_key_request/keyrequest-g1",
            body: [
                "messages": [
                    JSONKey(guest.user.userID.rawValue): [
                        JSONKey(guest.user.deviceID.rawValue): [
                            "action": "request", "request_id": "keyrequest-g1", "requesting_device_id": .string(nio.account.deviceID.rawValue),
                            "body": [
                                "algorithm": "m.megolm.v1.aes-sha2", "room_id": .string(room.removingPercentEncoding ?? room),
                                "sender_key": "c2VuZGVya2V5c2VuZGVya2V5c2VuZGVya2V5c2Vu", "session_id": "bm90YXNlc3Npb25ub3Rhc2Vzc2lvbm5vdGFzZXNz",
                            ],
                        ]
                    ]
                ]
            ])
    }

    /// The guest marks `room` unread, opens it with `event` visible (the flag's reset and the read position stay local),
    /// and sends a message with an emoji, which nio's room receives.
    static func markUnreadOpenAndSend(
        _ room: RoomId, upTo event: EventId, guest: SystemGuest, through app: SystemHost, nio: NioPeer, guests: GuestSystem
    ) async throws {
        try await app.command(
            "submit",
            [
                "account": .string(guest.key.rawValue),
                "raw": ["kind": "sync.setMarkedUnread", "payloadVersion": 1, "room": .string(room.rawValue), "payload": ["room": .string(room.rawValue), "unread": true]],
            ])
        try await app.read(event, in: room, guest: guest)
        let outcome = try await app.compose("hello 👋 g1", in: room, account: guest.key)
        guard outcome == "sent" else {
            throw HarnessFailure.malformed(what: "the composer's send", reason: outcome)
        }
        try await eventually("nio's room receives the guest's message", timeout: .seconds(90), interval: .milliseconds(300)) {
            try await guests.scenario.serverMessages(in: room, as: nio.account).contains { message in
                (try? message.member("content").decode(String.self, at: "body")) == "hello 👋 g1"
            }
        }
    }

    /// nio removes the guest from `room` while every `/sync` answer the guest gets hides the room (the poll in flight when
    /// the rules arrive is first ended by a message in `awake`, a room the guest stays in, so no answer taken before the
    /// rules tells the guest), then the proxy answers three continuations with `M_UNKNOWN_POS`; waits until the store holds
    /// the room as left, which only the continuity loss's settling of absent rooms can do now.
    static func removeUnseenThenLoseContinuity(
        _ guest: SystemGuest, from room: RoomId, waking awake: RoomId, through app: SystemHost, nio: NioPeer, guests: GuestSystem
    ) async throws {
        let proxy = guests.scenario.proxy
        let sync = "^/_matrix/client/v3/sync$"
        let sections = ["join", "invite", "leave", "knock"].map { JSONRewrite.delete(path: "rooms/\($0)/\(room.rawValue)") }
        let skeleton = try await proxy.addRule(ProxyMatch(path: sync, since: .absent, token: guest.user.accessToken), .rewrite(sections))
        let continuation = try await proxy.addRule(ProxyMatch(path: sync, since: .present, token: guest.user.accessToken), .rewrite(sections))
        let before = try await guests.send("before-removal-g1", to: awake, as: nio.account)
        try await eventually("the guest places the message that ends its poll", timeout: .seconds(60), interval: .milliseconds(200)) {
            try await app.eventStates([before], account: guest.key).first?.placements ?? 0 > 0
        }
        _ = try await guests.scenario.instance.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/rooms/\(GuestSystem.encoded(room.rawValue))/kick", body: ["user_id": .string(guest.user.userID.rawValue)]),
            as: nio.account
        ).requiring(status: 200..<300, path: "kick")
        let quiet = try await guests.send("after-removal-g1", to: awake, as: nio.account)
        try await eventually("the guest syncs past the hidden removal", timeout: .seconds(60), interval: .milliseconds(200)) {
            try await app.eventStates([quiet], account: guest.key).first?.placements ?? 0 > 0
        }
        let stillJoined = try await app.probe("room", account: guest.key, room: room).decode(Int64.self, at: "own")
        guard stillJoined != leftCode else {
            throw HarnessFailure.malformed(what: "the hidden removal", reason: "the guest learned of it before the continuity loss")
        }
        try await proxy.addRule(
            ProxyMatch(path: sync, since: .present, token: guest.user.accessToken),
            .replace(ReplacementResponse(status: 400, body: .json(["errcode": "M_UNKNOWN_POS", "error": "Unknown position"])), forward: .never), times: 3)
        _ = try await guests.send("wake-g1", to: awake, as: nio.account)
        try await eventually("the removed room is settled as left", timeout: .seconds(150), interval: .milliseconds(300)) {
            (try? await app.probe("room", account: guest.key, room: room).decode(Int64.self, at: "own")) == leftCode
        }
        try await proxy.removeRule(skeleton)
        try await proxy.removeRule(continuation)
    }

    /// With the agent owning the guest: nio's message is answered with the notification's Reply, another is marked read
    /// from its notification, and nio's direct invite is accepted from its notification; returns the direct chat.
    static func agentRepliesMarksReadAndAccepts(
        _ guest: SystemGuest, through agent: SystemHost, in room: RoomId, nio: NioPeer, center: CenterRecords, guests: GuestSystem
    ) async throws -> RoomId {
        _ = try await nio.sendMention("reply-me-g1", of: guest.user.userID, to: room)
        let toReply = try await center.waitForAdd("the reply-me notification") { $0.text.contains("reply-me-g1") }
        try await agent.respond(to: toReply, action: "reply", text: "agent reply g1")
        try await eventually("nio's room receives the agent's reply", timeout: .seconds(90), interval: .milliseconds(300)) {
            try await guests.scenario.serverMessages(in: room, as: nio.account).contains { message in
                ((try? message.member("content").decode(String.self, at: "body")) ?? "").contains("agent reply g1")
            }
        }
        _ = try await nio.sendMention("read-me-g1", of: guest.user.userID, to: room)
        let toRead = try await center.waitForAdd("the read-me notification") { $0.text.contains("read-me-g1") }
        try await agent.respond(to: toRead, action: "markRead")
        try await center.waitUntilGone(containing: "read-me-g1")
        let direct = try await guests.guestRoom(by: nio.account, invite: [guest.user.userID], direct: true)
        let invite = try await center.waitForAdd("the invite notification") { $0.kind == .invite }
        try await agent.respond(to: invite, action: "accept")
        try await eventually("the guest accepts nio's direct invite", timeout: .seconds(90), interval: .milliseconds(300)) {
            try await guests.membership(of: guest.user.userID, in: direct, as: nio.account) == "join"
        }
        return direct
    }
}
