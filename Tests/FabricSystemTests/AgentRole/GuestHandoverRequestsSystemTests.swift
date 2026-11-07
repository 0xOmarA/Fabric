import FabricAPI
import FabricAccount
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricNotify
import FabricRuntime
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestServer
import Foundation
import Testing

/// A guest's requests across the app-to-agent handover and back (ES 1.4.7, 1.2.7; EI 1.36; PN 1.3.2, 1.8.7), on the
/// in-process `HostRig`: production app and agent hosts on one root against `MemoryHomeserver`, whose `ServerModel`
/// refuses every guest call outside the spec's own list (`GuestAccessOracle`, strict for v1.12) and counts it. The
/// guest signs in through the app's `guestSignIn` line (the production sign-in model), the agent takes it over when the
/// app quits, Pat (an `InProcessPeer`) mentions it in a shared room and invites it to a direct chat, the agent's
/// notifications are answered through its `respond` line (the production `NotificationResponseRouter`, as the platform
/// hands a response over), Pat writes in the direct chat, and a new app takes the guest back while that message is
/// still shown. Each host's coordinator counts the guest-token requests
/// it refuses before any exchange in its census (`net.guestRefusals`), recorded from the host's start (the last app is
/// launched held, so its tally starts before its runtime does). Every read follows the rig's settle.
@Suite(.scratchDirectory)
struct GuestHandoverRequestsSystemTests {
    /// Over the whole run (the app's sign-in, its quit, the agent's acquisition, the three responses and the handback)
    /// the server refused no guest request, no coordinator refused one, and the guest's token sent no
    /// `m.room_key_request`, `m.forwarded_room_key` or `m.room_key.withheld`. The agent posted exactly one notification
    /// for the mention, one for the invite and one for Pat's message in the direct chat, which the last app found shown
    /// and did not post again. Reply put the guest's reply into the room; Mark as Read held the guest's
    /// public read receipt at the mention on the Mac, as a guest's read positions stay until it is a member (DC 9.10),
    /// so the guest's token sent no receipt or read marker; Accept joined the guest to the direct chat; and the last app
    /// owns the guest.
    @Test func aGuestHandedToTheAgentAndBackSendsOnlyGuestListedRequestsAndItsResponsesReachTheServer() async throws {
        try await HostRig.with(named: "guest-handover") { rig in
            // Arrange
            let handover = try await GuestHandover.start(in: rig)

            // Act
            let round = try await handover.run()

            // Assert
            #expect(round.serverRefusals == 0)
            #expect(round.coordinatorRefusals == [:], "\(round.coordinatorRefusals)")
            #expect(round.keyTraffic == [])
            #expect(round.mentionAdds == 1)
            #expect(round.inviteAdds == 1)
            #expect(round.welcomeAdds == 1)
            #expect(round.outcomes == ["submitted(sync.sendRoomEvent)", "submitted(sync.markRead)", "submitted(sync.membership)"])
            #expect(round.replies == [GuestHandover.reply])
            #expect(round.heldReadPosition == [round.mention.rawValue])
            #expect(round.receiptRequests == [])
            #expect(round.directMembership == "join")
            #expect(round.ownedByTheLastApp)
            #expect(rig.time.violations == [])
        }
    }
}

/// The handover scenario's rig, its guest and Pat's shared room.
struct GuestHandover {
    /// The version the server's guest list is strict for, the newest it advertises.
    static let advertised = SpecVersion(major: 1, minor: 12)
    /// The guest's reply through the notification.
    static let reply = "on my way"
    /// The text of Pat's mention, after the guest's user ID.
    static let mentionText = "are you there?"
    /// Pat's message in the direct chat once the guest joined it, still shown when the guest goes back to the app.
    static let welcome = "welcome to the chat"
    /// The census tally the coordinator counts guest refusals in.
    static let refusals = CensusName("net.guestRefusals")

    /// The rig.
    let rig: HostRig
    /// The app the guest signed in through.
    let app: RigHost
    /// The guest's account.
    let guest: AccountKey
    /// The guest's user.
    let guestUser: UserId
    /// The guest's token, as the server issued it.
    let guestToken: AccessToken
    /// Pat.
    let pat: InProcessPeer
    /// Pat's account.
    let patAccount: ModelAccount
    /// The room Pat and the guest share.
    let room: RoomId

    /// Answers what the model does not serve, makes the guest list strict, launches the app, signs a guest in through
    /// its `guestSignIn` line, and joins it to Pat's room; returns once the rig settled with the app owning the guest.
    static func start(in rig: HostRig) async throws -> GuestHandover {
        IdleServer.answer(rig.server)
        rig.server.answerAlways(
            RequestPattern(.get, "/.well-known/matrix/client"), with: .response(.matrixError(status: 404, errcode: "M_NOT_FOUND", message: "none")))
        rig.server.answerAlways(RequestPattern(.get, "/_matrix/client/v3/login"), with: .response(.ok(["flows": [["type": "m.login.password"]]])))
        rig.server.answerAlways(
            RequestPattern(.post, "/_matrix/client/v3/account/password"),
            with: .response(.matrixError(status: 503, errcode: "M_UNKNOWN", message: "Temporarily unavailable")))
        let oracle = try GuestAccessOracle(specRoot: HarnessEnvironment.current.specDirectory.deletingLastPathComponent())
        rig.model.setGuestGate(.strict(oracle, advertising: advertised))
        let app = try await rig.launch(.app)
        app.member.environment.runtime.resources.tally(refusals).start()
        let signedIn = try await app.command("guestSignIn", ["homeserver": .string(HostRig.homeserver), "name": ""])
        let guest = try signedIn.decode(AccountKey.self, at: "account")
        _ = try await app.waitForOwning(guest)
        try await rig.time.settle()
        let issued = try await issuedGuest(guest, through: app, on: rig.server)
        let patAccount = try rig.model.registerUser("pat")
        let pat = try InProcessPeer(connection: rig.server, account: patAccount)
        let room = try await pat.createRoom(inviting: [issued.user], encrypted: false)
        try await rig.time.settle()
        try await app.command("submit", ["account": .string(guest.rawValue), "membership": ["room": .string(room.rawValue), "action": "join"]])
        try await rig.time.settle()
        return GuestHandover(
            rig: rig, app: app, guest: guest, guestUser: issued.user, guestToken: issued.token, pat: pat, patAccount: patAccount, room: room)
    }

    /// The handover to the agent, Pat's mention and invite, the three responses, the handback, and what they left.
    func run() async throws -> HandoverRound {
        let agent = try await rig.launch(.agent)
        agent.member.environment.runtime.resources.tally(Self.refusals).start()
        try await agent.command("setAuthorization", ["value": "authorized"])
        _ = try await app.quit()
        _ = try await agent.waitForOwning(guest)
        try await rig.time.settle()
        let mention = try await pat.send(
            ["msgtype": "m.text", "body": .string("\(guestUser.rawValue) \(Self.mentionText)"), "m.mentions": ["user_ids": [.string(guestUser.rawValue)]]],
            type: "m.room.message", in: room)
        let direct = try await directChat()
        try await rig.time.settle()
        try await rig.time.advance(by: PresentationReconciler.coalescing)
        let adds = try agent.member.environment.center.state().adds
        let mentionAdds = adds.filter { $0.kind == .event && $0.text.contains(Self.mentionText) }
        let inviteAdds = adds.filter { $0.kind == .invite }
        var outcomes: [String] = []
        if let add = mentionAdds.first {
            outcomes.append(try await respond(to: add, action: "reply", text: Self.reply, through: agent))
            outcomes.append(try await respond(to: add, action: "markRead", text: nil, through: agent))
        }
        if let add = inviteAdds.first {
            outcomes.append(try await respond(to: add, action: "accept", text: nil, through: agent))
        }
        _ = try await pat.sync()
        try await pat.send(text: Self.welcome, in: direct)
        try await rig.time.settle()
        try await rig.time.advance(by: PresentationReconciler.coalescing)
        let back = try await rig.launch(.app, ["--runtime", "held"])
        back.member.environment.runtime.resources.tally(Self.refusals).start()
        try await back.command("start", [:])
        _ = try await back.waitForOwning(guest)
        try await rig.time.settle()
        let finalAdds = try back.member.environment.center.state().adds
        var refused: [String: Int64] = [:]
        for host in [app, agent, back] {
            let tally = host.member.environment.runtime.resources.tally(Self.refusals).reading
            for (operation, count) in tally {
                refused[operation, default: 0] += count.runs
            }
        }
        let ownedByTheLastApp = back.ownership(of: guest).last?.state == "owning"
        return HandoverRound(
            serverRefusals: rig.model.guestRequestsRefused, coordinatorRefusals: refused, keyTraffic: keyTraffic(),
            mentionAdds: finalAdds.filter { $0.kind == .event && $0.text.contains(Self.mentionText) }.count,
            inviteAdds: finalAdds.filter { $0.kind == .invite }.count, welcomeAdds: finalAdds.filter { $0.kind == .event && $0.text.contains(Self.welcome) }.count,
            outcomes: outcomes,
            replies: replies(), mention: mention, heldReadPosition: try heldReadPosition(), receiptRequests: receiptRequests(),
            directMembership: rig.model.membership(of: guestUser, in: direct),
            ownedByTheLastApp: ownedByTheLastApp)
    }

    /// Pat's direct chat with the guest, created at the server in his name with the guest invited (`is_direct`).
    private func directChat() async throws -> RoomId {
        let body: JSONValue = ["preset": "trusted_private_chat", "is_direct": true, "invite": [.string(guestUser.rawValue)]]
        let reply = await rig.server.exchange(
            ServerRequest(.post, "/_matrix/client/v3/createRoom", body: .bytes(body.encoded()), caller: .bearer(patAccount.accessToken)))
        guard case .answered(let answer) = reply, let document = try? JSONDocument.parse(answer.body), let id = try? document.root.decode(String.self, at: "room_id")
        else {
            throw GuestHandoverFailure.unexpected("Pat's direct chat was not created: \(reply)")
        }
        return try RoomId(id)
    }

    /// Delivers the response `action` (with `text` for a reply) to the notification of `add` as the platform hands it to
    /// `host`'s delegate, then settles; the router's outcome.
    private func respond(to add: CenterAdd, action: String, text: String?, through host: RigHost) async throws -> String {
        var arguments: [JSONObject.Member] = [
            JSONObject.Member(key: "identifier", value: .string(add.request.identifier.rawValue)),
            JSONObject.Member(key: "category", value: .string(add.request.category.rawValue)), JSONObject.Member(key: "action", value: .string(action)),
            JSONObject.Member(key: "activation", value: .string(add.request.activation.text)),
        ]
        if let text {
            arguments.append(JSONObject.Member(key: "text", value: .string(text)))
        }
        let outcome = try await host.command("respond", .object(JSONObject(members: arguments))).decode(String.self, at: "outcome")
        try await rig.time.settle()
        return outcome
    }

    /// The to-device sends of the guest's token of a type a guest never sends: key requests, forwarded keys and
    /// withheld notices, as `PUT path`.
    private func keyTraffic() -> [String] {
        let forbidden = ["m.room_key_request", "m.forwarded_room_key", "m.room_key.withheld"]
        return rig.server.exchanges.map(\.request).filter { request in
            request.caller == .bearer(guestToken) && request.method == .put
                && forbidden.contains { request.path.hasPrefix("/_matrix/client/v3/sendToDevice/\($0)/") }
        }.map { "PUT \($0.path)" }
    }

    /// The bodies of the guest's messages in the shared room at the server, in order.
    private func replies() -> [String] {
        rig.model.timeline(of: room).filter { $0.sender == guestUser.rawValue && $0.type == "m.room.message" }.compactMap { event in
            event.content.field("body")?.textValue
        }
    }

    /// The guest token's read-receipt and read-marker requests, as `METHOD path`.
    private func receiptRequests() -> [String] {
        rig.server.exchanges.map(\.request).filter { request in
            request.caller == .bearer(guestToken) && (request.path.contains("/receipt/") || request.path.hasSuffix("/read_markers"))
        }.map { "\($0.method.rawValue) \($0.path)" }
    }

    /// The event of the guest store's held public read receipt (`receipt_outbox` kind 1) in the shared room, read by the
    /// system's `sqlite3` (`StoreRows`).
    private func heldReadPosition() throws -> [String] {
        let store = StoreRows(file: rig.root.appending(path: "accounts/\(guest.rawValue)/store.sqlite", directoryHint: .notDirectory))
        return try store.values(
            """
            SELECT e.event_id FROM receipt_outbox AS o JOIN event_ref AS e ON e.event_nid = o.event_nid JOIN room_ref AS r ON r.room_nid = o.room_nid
            WHERE o.kind = 1 AND r.room_id = '\(room.rawValue)'
            """)
    }

    /// The guest `account` the server registered: its user as the registry of `host` holds it, and the token its first
    /// request after its `POST /register?kind=guest` carried (no other account is signed in on the rig yet).
    private static func issuedGuest(_ account: AccountKey, through host: RigHost, on server: MemoryHomeserver) async throws -> IssuedGuest {
        guard case .found(let row) = try await host.member.environment.runtime.registry.account(account) else {
            throw GuestHandoverFailure.unexpected("the registry holds no row of the guest")
        }
        let exchanges = server.exchanges
        guard let registration = exchanges.firstIndex(where: { $0.request.path == "/_matrix/client/v3/register" && $0.request.query.contains(QueryItem(name: "kind", value: "guest")) }),
            let token = exchanges[registration...].lazy.compactMap({ exchange -> AccessToken? in
                if case .bearer(let token) = exchange.request.caller { token } else { nil }
            }).first
        else {
            throw GuestHandoverFailure.unexpected("no request carried the guest's token after its registration")
        }
        return IssuedGuest(user: row.userId, token: token)
    }
}

/// The guest the server registered.
struct IssuedGuest: Sendable {
    /// Its user.
    let user: UserId
    /// Its token.
    let token: AccessToken
}

/// What the handover left.
struct HandoverRound: Sendable {
    /// The guest requests the server's strict gate refused.
    let serverRefusals: Int
    /// The guest-token requests the hosts' coordinators refused before any exchange, by operation.
    let coordinatorRefusals: [String: Int64]
    /// The guest token's key requests, forwarded keys and withheld notices.
    let keyTraffic: [String]
    /// The adds of the mention's notification.
    let mentionAdds: Int
    /// The adds of the invite's notification.
    let inviteAdds: Int
    /// The adds of Pat's message in the direct chat, which is still shown at the handback.
    let welcomeAdds: Int
    /// The router's outcome of each response: Reply, Mark as Read, Accept.
    let outcomes: [String]
    /// The guest's messages in the shared room.
    let replies: [String]
    /// Pat's mention.
    let mention: EventId
    /// The event of the guest's held public read receipt in the shared room, which a guest keeps on the Mac until it is
    /// a member (DC 9.10, EI 1.36).
    let heldReadPosition: [String]
    /// The guest token's read-receipt and read-marker requests, as `METHOD path`.
    let receiptRequests: [String]
    /// The guest's membership of the direct chat at the server.
    let directMembership: String?
    /// Whether the last app owns the guest.
    let ownedByTheLastApp: Bool
}

/// Why the handover could not go on.
enum GuestHandoverFailure: Error {
    /// A step's outcome was not the one the scenario needs.
    case unexpected(String)
}
