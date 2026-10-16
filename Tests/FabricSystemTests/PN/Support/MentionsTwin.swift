import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// PN-S25's pair of rooms (PN 4.1 "Encrypted-room evaluation"): an encrypted group room and its unencrypted twin with
/// the same members (bob as creator with power level 100, carol at 0, the user), the same power levels and the same
/// rules: both rooms set to mentions and keywords only (a room rule without actions, as Element writes it) and a
/// keyword content rule. Fabric decides on the decrypted events of the encrypted room; tuwunel (ruma's evaluator)
/// decides on the twin's identical plaintext events, read back from `GET /notifications`.
struct MentionsTwin: Sendable {
    /// The account, owned by an app host.
    let account: SystemAccount
    /// The owner.
    let app: SystemHost
    /// The room creator (power level 100).
    let bob: NioPeer
    /// A member at power level 0.
    let carol: NioPeer
    /// The encrypted room.
    let encrypted: RoomId
    /// The unencrypted twin.
    let twin: RoomId
    /// The keyword rule's pattern.
    static let keyword = "persimmon"

    /// Registers the users, writes the rules (with `defaults`), signs the user in and builds both rooms.
    static func prepare(_ scenario: SystemScenario, defaults: RuleDefaults) async throws -> MentionsTwin {
        let app = try await scenario.launch(.app)
        let user = try await scenario.registerUser("twin")
        try await PushRules.keyword(keyword, for: user, in: scenario)
        if case .spec = defaults {
            for (rule, kind) in [(".m.rule.contains_display_name", "override"), (".m.rule.roomnotif", "override"), (".m.rule.contains_user_name", "content")] {
                try? await PushRules.setEnabled(rule, kind: kind, enabled: false, for: user, in: scenario)
            }
        }
        let account = try await scenario.provision(user, through: app)
        let bob = try await scenario.peer("bob")
        let carol = try await scenario.peer("carol")
        try await scenario.waitForDeviceKeys(of: account)
        let encrypted = try await bob.createRoom(name: "Encrypted", encryption: .encrypted, invite: [account.user.userID, carol.account.userID])
        let twin = try await bob.createRoom(name: "Twin", encryption: .plain, invite: [account.user.userID, carol.account.userID])
        for room in [encrypted, twin] {
            try await scenario.join(room, as: account)
            try await carol.join(room)
            try await PushRules.put("room", room.rawValue, ["actions": []], for: user, in: scenario)
        }
        try await bob.syncOnce()
        try await carol.syncOnce()
        return MentionsTwin(account: account, app: app, bob: bob, carol: carol, encrypted: encrypted, twin: twin)
    }

    /// Sends every kind of message into both rooms and waits until Fabric placed the encrypted room's, decided each (an
    /// evaluation left undetermined, such as one that needs the user's display name a lazy server has not sent, waits
    /// for its context fetch) and posted the ones it shows; returns which kinds Fabric posted and which tuwunel notified
    /// on the twin.
    func sendAll(_ scenario: SystemScenario) async throws -> TwinOutcome {
        var encryptedEvents: [MentionKind: EventId] = [:]
        var twinEvents: [EventId: MentionKind] = [:]
        for kind in MentionKind.allCases {
            encryptedEvents[kind] = try await send(kind, to: encrypted, suffix: "e")
            twinEvents[try await send(kind, to: twin, suffix: "t")] = kind
        }
        try await scenario.waitForPlaced(Array(encryptedEvents.values), account: account, through: app)
        try await scenario.waitForDecrypted(Array(encryptedEvents.values), account: account, through: app)
        let center = CenterRecords(file: scenario.center)
        try await center.waitForEvents(["mention-e"])
        let store = StoreRows(account, in: scenario)
        let undecided: Set<Int64> = [CandidateCode.awaitingDecryption, CandidateCode.awaitingContext, CandidateCode.pendingCatchUp]
        try await eventually("Fabric decides every message", timeout: .seconds(90), interval: .milliseconds(200)) {
            try encryptedEvents.values.allSatisfy { event in try store.candidateStates(of: event).allSatisfy { !undecided.contains($0) } }
        }
        let shown = try encryptedEvents.filter { try store.candidateStates(of: $0.value).contains(CandidateCode.shown) }.keys.map { "\($0.rawValue)-e" }
        try await center.waitForEvents(shown)
        var fabric: Set<MentionKind> = []
        for kind in MentionKind.allCases where !(try center.eventAdds(containing: "\(kind.rawValue)-e").isEmpty) {
            fabric.insert(kind)
        }
        let notified = try await TuwunelNotifications.events(of: account.user, in: scenario)
        let tuwunel = Set(notified.compactMap { twinEvents[$0] })
        return TwinOutcome(fabric: fabric, tuwunel: tuwunel)
    }

    /// Sends one message of `kind` into `room`, its text ending in `-<suffix>`.
    private func send(_ kind: MentionKind, to room: RoomId, suffix: String) async throws -> EventId {
        let text = "\(kind.rawValue)-\(suffix)"
        switch kind {
        case .plain: return try await bob.sendText(text, to: room)
        case .mention: return try await bob.sendMention(text, of: account.user.userID, to: room)
        case .keyword: return try await bob.sendText("\(text) \(Self.keyword)", to: room)
        case .moderatorRoom: return try await bob.sendRoomMention(text, to: room)
        case .memberRoom: return try await carol.sendRoomMention(text, to: room)
        }
    }
}

/// The kinds of message PN-S25 sends.
enum MentionKind: String, Sendable, CaseIterable, Hashable {
    /// A plain message.
    case plain
    /// An intentional mention of the user.
    case mention
    /// A message containing the keyword.
    case keyword
    /// An `@room` from the creator, who may notify the room.
    case moderatorRoom
    /// An `@room` from a member at power level 0, who may not.
    case memberRoom
}

/// Which kinds notified on each side.
struct TwinOutcome: Sendable, Equatable {
    /// Posted by Fabric for the encrypted room.
    let fabric: Set<MentionKind>
    /// Notified by tuwunel for the twin.
    let tuwunel: Set<MentionKind>
}

/// tuwunel's own push decisions, as `GET /notifications` lists them.
enum TuwunelNotifications {
    /// The event IDs tuwunel notified `user` about, newest first.
    static func events(of user: TestAccount, in scenario: SystemScenario) async throws -> [EventId] {
        let response = try await scenario.instance.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/notifications", query: ["limit": "100"]), as: user
        ).requiring(status: 200..<300, path: "notifications")
        return try response.document().root.member("notifications").elements().map { try $0.member("event").decode(EventId.self, at: "event_id") }
    }
}

extension SystemScenario {
    /// Waits until every one of `events` is decrypted in `account`'s store, read through `host`.
    func waitForDecrypted(_ events: [EventId], account: SystemAccount, through host: SystemHost, timeout: Duration = .seconds(90)) async throws {
        try await eventually("\(events.count) events are decrypted", timeout: timeout, interval: .milliseconds(100)) {
            let states = (try? await host.eventStates(events, account: account.key)) ?? []
            return states.count == events.count && states.allSatisfy { $0.body != nil }
        }
    }
}
