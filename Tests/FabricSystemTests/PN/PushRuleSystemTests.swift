import FabricCore
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Push rules and batches at the presenter boundary (PN 1.6, 1.7.4 steps 4 and 9; PN-S15, PN-S24 to PN-S27; C4):
/// Fabric's decision on each event against tuwunel's own evaluation (ruma's) of the same rules, and one sound per
/// batch.
@Suite(.serialized, .scratchDirectory)
struct PushRuleSystemTests {
    /// PN-S15: a batch holding three good messages and one malformed event (content that is not an object, as the
    /// hostile profile splices them) posts the three and writes an error-level record in the owner's log: the unit's
    /// one line counting the event kept inert (DC 6.4 "Item isolation").
    ///
    /// The proxy chooses a request's faults when the request arrives, so the splice is added before the gate holds
    /// the request whose response carries the good messages; the gate's marker is sent in another room, so a marker
    /// response that took the splice too has no timeline of `room` to append to, and the malformed event arrives only
    /// in the good messages' batch.
    @Test(
        .reservedServerSlots(1), .timeLimit(.minutes(5)),
        .disabled(
            if: HarnessEnvironment.current.profileSweep.runs(.hostile),
            "its oracle is the exact count of one batch's malformed items, and the hostile profile splices more into every timeline"))
    func malformedEventDoesNotDropOthersInItsBatch() async throws {
        try await SystemScenario.with(proxyClock: .virtual) { scenario in
            // Arrange
            let app = try await scenario.launch(.app)
            let account = try await scenario.signedIn("malformed", through: app)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let markerRoom = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let center = CenterRecords(file: scenario.center)
            let malformed: JSONValue = [
                "type": "m.room.message", "event_id": "$malformed-s15", "sender": .string(bob.account.userID.rawValue), "origin_server_ts": 1,
                "content": "not an object",
            ]
            let splice = try await scenario.proxy.addRule(
                SystemSync.continuation, .rewrite([.append(path: "rooms/join/\(room.rawValue)/timeline/events", values: [malformed])]))
            let gate = try await SyncGate.close(scenario, account: account, through: app) { try await bob.sendText("marker-s15", to: markerRoom) }
            let texts = ["good-1-s15", "good-2-s15", "good-3-s15"]
            for text in texts {
                try await bob.sendText(text, to: room)
            }

            // Act
            try await gate.open()
            let posted = try await center.waitForEvents(texts)
            try await scenario.proxy.removeRule(splice)
            let errors = try HostErrors.records(of: app.pid)

            // Assert
            #expect(posted.count == 3)
            #expect(posted.values.allSatisfy { $0.count == 1 })
            #expect(errors.contains { $0.contains("malformed timeline events: 1 kept inert, 0 dropped (typeMismatch=1)") })
        }
    }

    /// PN-S24: in a DM, where every message notifies with a sound (`.m.rule.room_one_to_one`), a mention and three plain
    /// messages arrive in one batch: only the mention's notification sounds, the three others are added silently, and
    /// none of the four is ever added again with a sound, also after an edit of one of them (a silent update) and a
    /// later message in its own batch (which sounds).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(5)))
    func oneSoundPerBatchAndQuietEventsNeverAlertAgain() async throws {
        try await SystemScenario.with(proxyClock: .virtual) { scenario in
            // Arrange
            let app = try await scenario.launch(.app)
            let account = try await scenario.signedIn("sound", through: app)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let center = CenterRecords(file: scenario.center)
            let gate = try await SyncGate.close(scenario, account: account, through: app) { try await bob.sendText("marker-s24", to: room) }
            try await bob.sendMention("mention-s24", of: account.user.userID, to: room)
            var plain: [EventId] = []
            for index in 1...3 {
                plain.append(try await bob.sendText("quiet-\(index)-s24", to: room))
            }

            // Act
            try await gate.open()
            let batch = try await center.waitForEvents(["mention-s24", "quiet-1-s24", "quiet-2-s24", "quiet-3-s24"])
            try await bob.sendEdit(of: plain[0], body: "quiet-1-s24 edited", to: room)
            try await center.waitForAdd("the edit's update") { $0.text.contains("quiet-1-s24 edited") }
            try await bob.sendText("later-s24", to: room)
            let later = try await center.waitForEvents(["later-s24"])
            let quietAdds = try ["quiet-1-s24", "quiet-2-s24", "quiet-3-s24"].flatMap { try center.eventAdds(containing: $0) }

            // Assert
            #expect(batch["mention-s24"]?.sounding.count == 1)
            #expect(batch.values.flatMap { $0 }.sounding.count == 1)
            #expect(quietAdds.sounding.isEmpty)
            #expect(quietAdds.count == 4)
            #expect(quietAdds.filter { $0.text.contains("edited") }.allSatisfy { $0.request.interruption == .passive })
            #expect(later["later-s24"]?.sounding.count == 1)
        }
    }

    /// PN-S25, with tuwunel's default rules and again with the spec's current defaults (the deprecated
    /// `.m.rule.contains_display_name`, `.m.rule.contains_user_name` and `.m.rule.roomnotif` disabled): in an encrypted
    /// group room set to mentions and keywords only (Element's room rule without actions), Fabric posts the
    /// intentional mention, the keyword and the moderator's `@room`, and nothing for the plain message or the
    /// member's `@room`; each of Fabric's decisions on the decrypted event equals tuwunel's on the same message sent in
    /// an unencrypted twin room with the same members, power levels and rules (`GET /notifications`).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(10)), arguments: [RuleDefaults.server, RuleDefaults.spec])
    func mentionsOnlyEncryptedRoomMatchesTuwunelOnThePlaintextTwin(defaults: RuleDefaults) async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let twin = try await MentionsTwin.prepare(scenario, defaults: defaults)

            // Act
            let outcome = try await twin.sendAll(scenario)

            // Assert
            #expect(outcome.fabric == outcome.tuwunel)
            #expect(outcome.fabric == [.mention, .keyword, .moderatorRoom])
        }
    }

    /// PN-S26: a keyword rule added by another client of the user and a message matching it arrive in one batch: the
    /// message is evaluated with the new rule (a highlight). Then a content rule without `pattern` is spliced into the
    /// account's `m.push_rules` (tuwunel refuses to store one): the other rules keep notifying, a plain message and a
    /// keyword message are both posted. tuwunel's default rules are compared with the spec's predefined rules and the
    /// difference is attached to the test's results.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(5)))
    func ruleChangeInTheSameBatchAppliesAndMalformedRuleIsSkipped() async throws {
        try await SystemScenario.with(proxyClock: .virtual) { scenario in
            // Arrange
            let app = try await scenario.launch(.app)
            let account = try await scenario.signedIn("rules", through: app)
            let bob = try await scenario.peer("bob")
            let carol = try await scenario.registerUser("carol")
            let room = try await scenario.groupRoom(named: "Rules", by: bob.account, members: [account.user, carol])
            try await bob.syncOnce()
            let center = CenterRecords(file: scenario.center)
            let diff = try await DefaultRuleDiff.of(account.user, in: scenario)
            Attachment.record(diff.description, named: "tuwunel-default-rule-diff.txt")
            let gate = try await SyncGate.close(scenario, account: account, through: app) { try await bob.sendText("marker-s26", to: room) }
            try await PushRules.keyword("zucchini", for: account.user, in: scenario)
            try await bob.sendText("batch-s26 zucchini", to: room)

            // Act
            try await gate.open()
            let sameBatch = try await center.waitForEvents(["batch-s26"])
            let broken: JSONValue = ["rule_id": "broken-no-pattern", "default": false, "enabled": true, "actions": ["notify"]]
            try await scenario.proxy.addRule(
                SystemSync.continuation, .rewrite([.append(path: "account_data/events/*/content/global/content", values: [broken])]))
            try await PushRules.keyword("rutabaga", for: account.user, in: scenario)
            try await bob.sendText("after-s26 plain", to: room)
            try await bob.sendText("after-s26 rutabaga", to: room)
            let afterBroken = try await center.waitForEvents(["after-s26 plain", "after-s26 rutabaga"])

            // Assert
            #expect(sameBatch["batch-s26"]?.first?.request.relevance == .highlight)
            #expect(afterBroken["after-s26 plain"]?.count == 1)
            #expect(afterBroken["after-s26 rutabaga"]?.first?.request.relevance == .highlight)
            #expect(!diff.serverRules.isEmpty)
        }
    }

    /// PN-S27: with the master rule enabled by nio's user's other client, nothing is posted for new messages (a
    /// message sent afterwards is placed, so its decision is committed, and has no notification); switching
    /// "Notifications on this Mac" off and on again writes no push rule (no `PUT` under `/pushrules` in the proxy log).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(5)))
    func masterRuleAndDeviceSwitchShowOffWithoutWritingRules() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let app = try await scenario.launch(.app)
            let user = try await scenario.registerUser("master")
            try await PushRules.master(enabled: true, for: user, in: scenario)
            let account = try await scenario.provision(user, through: app)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let center = CenterRecords(file: scenario.center)
            let mark = try await scenario.logMark()

            // Act
            let silenced = try await bob.sendText("silenced-s27", to: room)
            try await scenario.waitForPlaced([silenced], account: account, through: app)
            let silencedAdds = try center.eventAdds(containing: "silenced-s27")
            try await app.command("notificationSettings", ["account": .string(account.key.rawValue), "deviceDelivery": "off"])
            try await app.command("notificationSettings", ["account": .string(account.key.rawValue), "deviceDelivery": "on"])
            let ruleWrites = try await scenario.proxy.log(since: mark).filter { $0.path.contains("/pushrules") && $0.method != "GET" }

            // Assert
            #expect(silencedAdds.isEmpty)
            #expect(ruleWrites.isEmpty)
        }
    }
}

/// Which default push rules a run of PN-S25 evaluates with.
enum RuleDefaults: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// tuwunel's server-default rules as they are.
    case server
    /// The spec's current defaults: the rules the spec deprecated in v1.7 disabled.
    case spec

    /// The name in test results.
    var testDescription: String {
        rawValue
    }
}

/// The predefined rule IDs of the spec checkout's `push.md` compared with the rule IDs tuwunel serves a fresh user.
struct DefaultRuleDiff: Sendable, CustomStringConvertible {
    /// The spec's predefined rule IDs.
    let specRules: Set<String>
    /// tuwunel's server-default rule IDs.
    let serverRules: Set<String>

    /// The diff for `user`.
    static func of(_ user: TestAccount, in scenario: SystemScenario) async throws -> DefaultRuleDiff {
        let push = HarnessEnvironment.current.specDirectory.deletingLastPathComponent().appending(
            path: "content/client-server-api/modules/push.md", directoryHint: .notDirectory)
        let text = try String(contentsOf: push, encoding: .utf8)
        let pattern = try Regex(#"\.m\.rule\.[a-z_]+"#)
        let specRules = Set(text.matches(of: pattern).map { String(text[$0.range]) })
        let document = try await PushRules.ruleset(of: user, in: scenario)
        var serverRules: Set<String> = []
        for kind in ["override", "content", "room", "sender", "underride"] {
            for rule in (try? document.root.member("global").member(JSONKey(kind)).elements()) ?? [] {
                if let id = try? rule.decode(String.self, at: "rule_id"), id.hasPrefix(".m.rule.") {
                    serverRules.insert(id)
                }
            }
        }
        return DefaultRuleDiff(specRules: specRules, serverRules: serverRules)
    }

    /// The rules on one side only.
    var description: String {
        "only in the spec: \(specRules.subtracting(serverRules).sorted())\nonly in tuwunel: \(serverRules.subtracting(specRules).sorted())"
    }
}
