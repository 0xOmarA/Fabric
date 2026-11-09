import FabricAPI
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestServer
import Foundation
import Testing

/// Push rules and batches at the presenter boundary (PN 1.6, 1.7.4 steps 4 and 9; PN-S15, PN-S24 to PN-S27; C4) on
/// the in-process `HostRig`: the account's rules are the `m.push_rules` account data the account's other device writes
/// (`RigPushRules`), "one batch" is what the server gives the owner in one `/sync` after holding its `/sync`s
/// (`ServerModel.holdSyncs(of:)`), and every read of the shared center, the store or the server's request log follows
/// a settle, so it sees the owner's final word with no wall-clock wait. The rig's server evaluates no push rule: the
/// expected decisions are the spec's (`push.md`). Fabric's decisions are compared with tuwunel's own evaluation
/// elsewhere: `MentionsOnlyIntegrationTests` (PN-S25's encrypted room against its plaintext twin, under tuwunel's
/// served defaults, which it holds equal to the spec's current defaults) and `PushEvaluatorGoldenTests` (tuwunel's
/// recorded decisions on its served rules and custom ones).
@Suite(.scratchDirectory)
struct PushRuleSystemTests {
    // PN-S15 reads `LogTap`, which exists in debug builds only (backbone 7.6); the release build of the report suites
    // compiles this file without it.
    #if DEBUG
    /// PN-S15: one batch holds three good messages and, between the first and the second, an event whose content is a
    /// string (as a hostile server serves one): the three are posted once each, and the owner logs exactly one
    /// error-level record of the batch, counting the event kept inert (DC 6.4 "Item isolation").
    @Test func malformedEventInABatchLeavesItsThreeMessagesPostedOnceAndLogsOneInertItem() async throws {
        try await LogTap.listen { tap in
            try await HostRig.with(named: "s15-malformed") { rig in
                // Arrange
                let catchUp = try await CatchUpRig.make(in: rig, role: .app)
                let room = try await catchUp.pairRooms(1)[0]
                let texts = ["good-1-s15", "good-2-s15", "good-3-s15"]
                rig.model.holdSyncs(of: catchUp.account.user)
                try await catchUp.bob.send(text: texts[0], in: room)
                _ = try #require(rig.model.appendEvent(type: "m.room.message", content: "not an object", from: catchUp.bob.userId, in: room))
                try await catchUp.bob.send(text: texts[1], in: room)
                try await catchUp.bob.send(text: texts[2], in: room)

                // Act
                rig.model.releaseSyncs(of: catchUp.account.user)
                try await catchUp.settlePresented()
                let posted = try rig.center.eventAdds(byText: texts)
                let records = RigLog.errors(in: tap.records, of: rig, containing: "malformed timeline events")

                // Assert
                #expect(posted.count == 3)
                #expect(posted.allAdds.count == 3)
                #expect(posted.allAdds.identifiers.count == 3)
                #expect(records.count == 1)
                #expect(records.first?.contains("malformed timeline events: 1 kept inert, 0 dropped (typeMismatch=1)") == true)
            }
        }
    }
    #endif

    /// PN-S24: in a DM, where every message notifies with a sound (`.m.rule.room_one_to_one`), a mention and three plain
    /// messages arrive in one batch: only the mention's notification sounds, the three others are added silently, and
    /// none of the four is ever added again with a sound, also after an edit of one of them (a silent, passive update)
    /// and a later message in its own batch (which sounds).
    @Test func oneSoundPerBatchAndQuietEventsNeverAlertAgain() async throws {
        try await HostRig.with(named: "s24-sound") { rig in
            // Arrange
            let catchUp = try await CatchUpRig.make(in: rig, role: .app)
            let room = try await catchUp.pairRooms(1)[0]
            let hushed = ["hushed-1-s24", "hushed-2-s24", "hushed-3-s24"]
            rig.model.holdSyncs(of: catchUp.account.user)
            try await catchUp.bob.send(mention: "mention-s24", of: catchUp.account.user.userId, in: room)
            var plain: [EventId] = []
            for text in hushed {
                plain.append(try await catchUp.bob.send(text: text, in: room))
            }

            // Act
            rig.model.releaseSyncs(of: catchUp.account.user)
            try await catchUp.settlePresented()
            let batch = try rig.center.eventAdds(byText: ["mention-s24"] + hushed)
            try await catchUp.bob.send(editOf: plain[0], body: "hushed-1-s24 edited", in: room)
            try await catchUp.settlePresented()
            try await catchUp.bob.send(text: "later-s24", in: room)
            try await catchUp.settlePresented()
            let later = try rig.center.eventAdds(byText: ["later-s24"])
            let hushedAdds = try rig.center.eventAdds(byText: hushed).allAdds
            let editAdds = hushedAdds.containing("edited")

            // Assert
            #expect(batch.count == 4)
            #expect(batch["mention-s24"]?.sounding.count == 1)
            #expect(batch.allAdds.sounding.count == 1)
            #expect(hushedAdds.sounding.isEmpty)
            #expect(hushedAdds.count == 4)
            #expect(editAdds.interruptions == [.passive])
            #expect(later["later-s24"]?.sounding.count == 1)
        }
    }

    /// PN-S25, with the rules the spec deprecated in v1.7 served enabled (as a server that predates their removal
    /// serves them) and served disabled: in an encrypted group room set to mentions and keywords only (Element's room
    /// rule without actions), Fabric decides every decrypted message and posts the intentional mention, the keyword and
    /// the `@room` of bob (the creator, who may notify the room), and nothing for the plain message or the `@room` of
    /// carol (power level 0). tuwunel serves none of the three rules; its decisions on the same messages, under its
    /// served defaults (the spec's current ones), are `MentionsOnlyIntegrationTests`' comparison.
    @Test(arguments: [RuleDefaults.legacy, RuleDefaults.spec])
    func mentionsOnlyEncryptedRoomPostsTheMentionTheKeywordAndTheCreatorsRoomMention(defaults: RuleDefaults) async throws {
        try await HostRig.with(named: "s25-\(defaults.rawValue)") { rig in
            // Arrange
            let twin = try await RigMentionsRoom.make(in: rig, defaults: defaults)

            // Act
            let events = try await twin.sendAll()
            let outcome = try await twin.outcome(of: events)

            // Assert
            #expect(outcome.decrypted == MentionKind.allCases.count)
            #expect(outcome.undecided == 0)
            #expect(outcome.posted == [.mention, .keyword, .moderatorRoom])
        }
    }

    /// PN-S26: a keyword rule added by another client of the user and a message matching it arrive in one batch: the
    /// message is evaluated with the new rule (a highlight). Then a content rule without `pattern` is spliced into the
    /// account's `m.push_rules` next to a new keyword rule: the malformed rule is skipped and the others keep
    /// notifying, so a plain message (through the spec's `.m.rule.message`, which the written set lacks and Fabric
    /// fills) and the new keyword's message are both posted, the keyword's as a highlight.
    @Test func ruleChangeInTheSameBatchAppliesAndMalformedRuleIsSkipped() async throws {
        try await HostRig.with(named: "s26-rules") { rig in
            // Arrange
            let catchUp = try await CatchUpRig.make(in: rig, role: .app)
            let room = try await catchUp.groupRooms(1)[0]
            var rules = RigPushRules()
            rig.model.holdSyncs(of: catchUp.account.user)
            rules.keyword("zucchini")
            try await rules.write(for: catchUp.otherAccount, on: rig.server)
            try await catchUp.bob.send(text: "batch-s26 zucchini", in: room)

            // Act
            rig.model.releaseSyncs(of: catchUp.account.user)
            try await catchUp.settlePresented()
            let sameBatch = try rig.center.eventAdds(byText: ["batch-s26"])
            rules.content(raw: ["rule_id": "broken-no-pattern", "default": false, "enabled": true, "actions": ["notify"]])
            rules.keyword("rutabaga")
            try await rules.write(for: catchUp.otherAccount, on: rig.server)
            try await catchUp.settlePresented()
            try await catchUp.bob.send(text: "after-s26 plain", in: room)
            try await catchUp.bob.send(text: "after-s26 rutabaga", in: room)
            try await catchUp.settlePresented()
            let afterBroken = try rig.center.eventAdds(byText: ["after-s26 plain", "after-s26 rutabaga"])

            // Assert
            #expect(sameBatch["batch-s26"]?.count == 1)
            #expect(sameBatch["batch-s26"]?.first?.request.relevance == .highlight)
            #expect(afterBroken["after-s26 plain"]?.count == 1)
            #expect(afterBroken["after-s26 plain"]?.first?.request.relevance != .highlight)
            #expect(afterBroken["after-s26 rutabaga"]?.first?.request.relevance == .highlight)
        }
    }

    /// PN-S27: with the master rule enabled by another client of the user before the sign-in, nothing is posted for a
    /// new message (it is placed once, so its decision is committed, and has no notification); switching
    /// "Notifications on this Mac" off and on again writes no push rule (no request under `/pushrules` other than a
    /// `GET` reaches the server).
    @Test func masterRuleAndDeviceSwitchShowOffWithoutWritingRules() async throws {
        try await HostRig.with(named: "s27-master") { rig in
            // Arrange
            IdleServer.answer(rig.server)
            let app = try await rig.launch(.app)
            let user = try rig.model.registerUser("alice")
            var rules = RigPushRules()
            rules.master(enabled: true)
            try await rules.write(for: user, on: rig.server)
            let catchUp = try await CatchUpRig.make(in: rig, signingIn: user, through: app)
            let room = try await catchUp.pairRooms(1)[0]
            let requestsBefore = rig.server.exchanges.count

            // Act
            let silenced = try await catchUp.bob.send(text: "silenced-s27", in: room)
            try await catchUp.settlePresented()
            let silencedAdds = try rig.center.eventAdds(containing: "silenced-s27")
            let placed = try await app.eventStates([silenced], account: catchUp.account.key)
            try await app.command("notificationSettings", ["account": .string(catchUp.account.key.rawValue), "deviceDelivery": "off"])
            try await app.command("notificationSettings", ["account": .string(catchUp.account.key.rawValue), "deviceDelivery": "on"])
            try await catchUp.settlePresented()
            let ruleWrites = RigRequests.ruleWrites(in: Array(rig.server.exchanges.dropFirst(requestsBefore)))

            // Assert
            #expect(placed.first?.placements == 1)
            #expect(silencedAdds.isEmpty)
            #expect(ruleWrites.isEmpty)
        }
    }
}

/// Which deprecated default rules a run of PN-S25 serves.
enum RuleDefaults: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// `.m.rule.contains_display_name`, `.m.rule.roomnotif` and `.m.rule.contains_user_name` served enabled, as a
    /// server that predates their removal from the spec serves them (tuwunel serves none of them).
    case legacy
    /// The spec's current defaults: those three served disabled.
    case spec

    /// The name in test results.
    var testDescription: String {
        rawValue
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

/// PN-S25's room (PN 4.1 "Encrypted-room evaluation"): an encrypted group room of bob (its creator), carol (power level
/// 0) and the user, set to mentions and keywords only, with a keyword content rule, on a rig whose app owns the
/// account. Fabric decides on the decrypted events.
struct RigMentionsRoom: Sendable {
    /// The account and its counterparts.
    let catchUp: CatchUpRig
    /// The encrypted room.
    let room: RoomId
    /// The keyword rule's pattern.
    static let keyword = "persimmon"

    /// Writes the rules (`defaults` deciding the deprecated rules), signs the user in through a fresh app, builds the
    /// room and sets it to mentions and keywords only; returns once the rig settled.
    static func make(in rig: HostRig, defaults: RuleDefaults) async throws -> RigMentionsRoom {
        IdleServer.answer(rig.server)
        let app = try await rig.launch(.app)
        let user = try rig.model.registerUser("alice")
        var rules = RigPushRules()
        rules.keyword(keyword)
        rules.deprecatedDefaults(enabled: defaults == .legacy, localpart: "alice")
        try await rules.write(for: user, on: rig.server)
        let catchUp = try await CatchUpRig.make(in: rig, signingIn: user, through: app)
        try await catchUp.bob.uploadKeys()
        try await catchUp.carol.uploadKeys()
        let room = try await catchUp.bob.createRoom(inviting: [catchUp.account.user.userId, catchUp.carol.userId], encrypted: true)
        try await catchUp.otherDevice.join(room)
        try await catchUp.carol.sync()
        try await catchUp.carol.join(room)
        rules.mentionsAndKeywordsOnly(room)
        try await rules.write(for: catchUp.otherAccount, on: rig.server)
        try await catchUp.bob.sync()
        try await catchUp.carol.sync()
        try await catchUp.settlePresented()
        return RigMentionsRoom(catchUp: catchUp, room: room)
    }

    /// Sends one message of every kind, bob's and carol's, and settles; returns each kind's event.
    func sendAll() async throws -> [MentionKind: EventId] {
        var events: [MentionKind: EventId] = [:]
        for kind in MentionKind.allCases {
            events[kind] = try await send(kind)
        }
        try await catchUp.settlePresented()
        return events
    }

    /// What Fabric made of `events`: how many it decrypted, how many candidates it left undecided, and the kinds it
    /// posted anything for.
    func outcome(of events: [MentionKind: EventId]) async throws -> MentionsOutcome {
        let undecidedCodes: Set<Int64> = [CandidateCode.awaitingDecryption, CandidateCode.awaitingContext, CandidateCode.pendingCatchUp]
        var undecided = 0
        var posted: Set<MentionKind> = []
        for (kind, event) in events {
            for state in try catchUp.store.candidateStates(of: event) where undecidedCodes.contains(state) {
                undecided += 1
            }
            if !(try catchUp.rig.center.eventAdds(containing: "\(kind.rawValue)-e")).isEmpty {
                posted.insert(kind)
            }
        }
        return MentionsOutcome(decrypted: try await decrypted(Array(events.values)), undecided: undecided, posted: posted)
    }

    /// How many of `events` the owner holds decrypted (with a body).
    private func decrypted(_ events: [EventId]) async throws -> Int {
        var count = 0
        for state in try await catchUp.owner.eventStates(events, account: catchUp.account.key) where state.body != nil {
            count += 1
        }
        return count
    }

    /// Sends one message of `kind`, its text `<kind>-e`.
    private func send(_ kind: MentionKind) async throws -> EventId {
        let text = "\(kind.rawValue)-e"
        let user = catchUp.account.user.userId
        switch kind {
        case .plain: return try await catchUp.bob.send(text: text, in: room)
        case .mention: return try await catchUp.bob.send(mention: text, of: user, in: room)
        case .keyword: return try await catchUp.bob.send(text: "\(text) \(Self.keyword)", in: room)
        case .moderatorRoom: return try await catchUp.bob.send(roomMention: text, in: room)
        case .memberRoom: return try await catchUp.carol.send(roomMention: text, in: room)
        }
    }
}

/// What PN-S25 observed of Fabric.
struct MentionsOutcome: Sendable, Equatable {
    /// The messages the owner holds decrypted.
    let decrypted: Int
    /// The candidates still waiting (for a key, a context fetch or a catch-up).
    let undecided: Int
    /// The kinds Fabric posted anything for.
    let posted: Set<MentionKind>
}

extension InProcessPeer {
    /// Sends `@room <body>` with `m.mentions.room`, which `.m.rule.is_room_mention` highlights when the sender may
    /// notify the room.
    @discardableResult
    func send(roomMention body: String, in room: RoomId) async throws -> EventId {
        try await send(["msgtype": "m.text", "body": .string("@room \(body)"), "m.mentions": ["room": true]], type: "m.room.message", in: room)
    }
}

extension RigRequests {
    /// The requests of `exchanges` that write a push rule: any method but `GET` under `/pushrules`.
    static func ruleWrites(in exchanges: [ServerExchange]) -> [String] {
        var found: [String] = []
        for exchange in exchanges where exchange.request.path.contains("/pushrules") && exchange.request.method != .get {
            found.append(exchange.request.path)
        }
        return found
    }
}

#if DEBUG
/// Readings of what the rig's members logged.
enum RigLog {
    /// The texts of the error-level records of `records` that `rig`'s members emitted (their tasks run in the rig
    /// root's crash world) and that contain `text`, in order.
    static func errors(in records: [LogRecord], of rig: HostRig, containing text: String) -> [String] {
        var found: [String] = []
        for record in records where record.level == .error && record.origin == .crashWorld(rig.root) && record.text.contains(text) {
            found.append(record.text)
        }
        return found
    }
}
#endif
