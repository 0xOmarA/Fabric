import FabricAPI
import FabricCore
import FabricJSON
import FabricNet
import FabricProtocol
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// Shared-document edits whose documents tuwunel writes through per-entry endpoints (DC 13.3): push rules
/// through `/pushrules/global/{kind}/{ruleId}` with `before` and `after`, room tags through
/// `/user/{u}/rooms/{r}/tags/{tag}`; the read-back reads the whole ruleset or tag set. An edit whose write never
/// verifies keeps retrying on the fixture's manual clock, which nothing advances, so that regression parks its run;
/// the runner's no-progress watchdog names it (docs/TESTING.md 2, "Waiting").
@Suite(.scratchDirectory)
struct PerEntryEndpointEditTests {
    /// A content rule added, a second one placed before it, the first disabled and the second deleted each
    /// land as tuwunel's ruleset shows them, and enabling a rule that does not exist fails with the typed
    /// precondition failure without any write.
    @Test func pushRuleEditsLandThroughPerRuleEndpoints() async throws {
        try await DocumentFixture.with { fixture in
            let word = PushRuleTarget(kind: .content, rule: SharedDocumentKey.RuleID("fabric.word"))
            let second = PushRuleTarget(kind: .content, rule: SharedDocumentKey.RuleID("fabric.second"))
            let missing = PushRuleTarget(kind: .override, rule: SharedDocumentKey.RuleID("fabric.missing"))
            let notify = PushRuleBody(actions: ["notify"], conditions: nil, pattern: "fabric")

            let added = try await fixture.run(try await fixture.submit(.pushRule(word, .add(notify, .unspecified))))
            let placed = try await fixture.run(
                try await fixture.submit(.pushRule(second, .add(PushRuleBody(actions: [], conditions: nil, pattern: "second"), .before(word.rule)))))
            let orderAfterPlacing = try await fixture.userContentRules()
            let disabled = try await fixture.run(try await fixture.submit(.pushRule(word, .setEnabled(.disabled))))
            let deleted = try await fixture.run(try await fixture.submit(.pushRule(second, .delete)))
            let refused = try await fixture.run(try await fixture.submit(.pushRule(missing, .setEnabled(.enabled))))
            let rules = try await fixture.userContentRules()

            #expect([added, placed, disabled, deleted] == [.succeeded, .succeeded, .succeeded, .succeeded])
            #expect(orderAfterPlacing.map(\.id) == ["fabric.second", "fabric.word"])
            #expect(rules.map(\.id) == ["fabric.word"])
            #expect(rules.first?.enabled == false)
            #expect(rules.first?.pattern == "fabric")
            #expect(refused == .failed(.preconditionFailed))
            #expect(try await fixture.fabricRequests("PUT", to: "/_matrix/client/v3/pushrules/global/override/fabric.missing/enabled") == 0)
        }
    }

    /// Check the server's ruleset after a successful edit and ensure a missing rule is rejected before any write.
    @Test func pushRuleActionsMatchTuwunel() async throws {
        try await DocumentFixture.with { fixture in
            let word = PushRuleTarget(kind: .content, rule: SharedDocumentKey.RuleID("fabric.word"))
            let missing = PushRuleTarget(kind: .content, rule: SharedDocumentKey.RuleID("fabric.missing"))
            let written: [JSONValue] = ["notify", ["set_tweak": "sound", "value": "default"], ["set_tweak": "highlight"]]
            let expected: [PushAction] = [.notify, .setTweak(.sound("default")), .setTweak(.highlight(.omitted))]
            let added = try await fixture.run(
                try await fixture.submit(.pushRule(word, .add(PushRuleBody(actions: ["notify"], conditions: nil, pattern: "fabric"), .unspecified))))

            let setActions = try await fixture.run(try await fixture.submit(.pushRule(word, .setActions(written))))
            let disabled = try await fixture.run(try await fixture.submit(.pushRule(word, .setEnabled(.disabled))))
            let refused = try await fixture.run(try await fixture.submit(.pushRule(missing, .setActions(written))))
            let listed = try await fixture.serverRules().first { $0.ruleId == "fabric.word" }

            #expect([added, setActions, disabled] == [.succeeded, .succeeded, .succeeded])
            #expect(try await fixture.fabricRequests("PUT", to: "/_matrix/client/v3/pushrules/global/content/fabric.word/actions") == 1)
            #expect(listed?.actions == expected)
            #expect(listed?.enabled == false)
            #expect(listed?.pattern == "fabric")
            #expect(refused == .failed(.preconditionFailed))
            #expect(try await fixture.fabricRequests("PUT", to: "/_matrix/client/v3/pushrules/global/content/fabric.missing/actions") == 0)
        }
    }

    /// A tag added with an order and then removed goes through the per-tag `PUT` and `DELETE`, and tuwunel's
    /// tag set shows the order and then no tag.
    @Test func roomTagEditsLandThroughPerTagEndpoints() async throws {
        try await DocumentFixture.with { fixture in
            let room = try await fixture.createRoom("tags")
            let tags = GetRoomTags(userId: fixture.alice, roomId: room).target

            let added = try await fixture.run(try await fixture.submit(.roomTags(room, .add(.favourite, try TagOrder(try JSONNumber("0.25"))))))
            let afterAdd = try await fixture.serverDocument(tags)
            let removed = try await fixture.run(try await fixture.submit(.roomTags(room, .remove(.favourite))))
            let afterRemove = try await fixture.serverDocument(tags)

            #expect(added == .succeeded)
            #expect(afterAdd["tags"] == ["m.favourite": ["order": .number(try JSONNumber("0.25"))]])
            #expect(removed == .succeeded)
            #expect(afterRemove["tags"] == [:])
        }
    }
}

/// One user-defined content rule as tuwunel's ruleset lists it.
private struct ListedRule: Equatable {
    /// `rule_id`.
    let id: String
    /// `enabled`.
    let enabled: Bool
    /// `pattern`.
    let pattern: String?
}

extension DocumentFixture {
    fileprivate func userContentRules() async throws -> [ListedRule] {
        try await serverRules().map { ListedRule(id: $0.ruleId, enabled: $0.enabled, pattern: $0.pattern) }
    }

    /// Read the ruleset directly from the server, independently of the client's local state.
    fileprivate func serverRules() async throws -> [PushRuleEntry] {
        let path = GetPushRulesGlobal().target
        let response = try await net.server.request(RawAdminRequest(method: .get, path: path), as: net.alice).requiring(status: 200..<300, path: path)
        let ruleset = try PushRulesetEntry(json: try response.document().root)
        return ruleset.content?.filter { !$0.default } ?? []
    }
}
