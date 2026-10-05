import FabricAPI
import FabricCore
import FabricJSON
import FabricProtocol
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// Shared-document edits whose documents tuwunel writes through per-entry endpoints (DC 13.3): push rules
/// through `/pushrules/global/{kind}/{ruleId}` with `before` and `after`, room tags through
/// `/user/{u}/rooms/{r}/tags/{tag}`; the read-back reads the whole ruleset or tag set.
@Suite(.scratchDirectory)
struct PerEntryEndpointEditTests {
    /// A content rule added, a second one placed before it, the first disabled and the second deleted each
    /// land as tuwunel's ruleset shows them, and enabling a rule that does not exist fails with the typed
    /// precondition failure without any write.
    @Test func pushRuleEditsLandThroughPerRuleEndpoints() async throws {
        try await DocumentFixture.with(suite: "documents-pushrules") { fixture in
            // Arrange
            let word = PushRuleTarget(kind: .content, rule: SharedDocumentKey.RuleID("fabric.word"))
            let second = PushRuleTarget(kind: .content, rule: SharedDocumentKey.RuleID("fabric.second"))
            let missing = PushRuleTarget(kind: .override, rule: SharedDocumentKey.RuleID("fabric.missing"))
            let notify = PushRuleBody(actions: ["notify"], conditions: nil, pattern: "fabric")

            // Act
            let added = try await fixture.run(try await fixture.submit(.pushRule(word, .add(notify, .unspecified))))
            let placed = try await fixture.run(
                try await fixture.submit(.pushRule(second, .add(PushRuleBody(actions: [], conditions: nil, pattern: "second"), .before(word.rule)))))
            let orderAfterPlacing = try await fixture.userContentRules()
            let disabled = try await fixture.run(try await fixture.submit(.pushRule(word, .setEnabled(.disabled))))
            let deleted = try await fixture.run(try await fixture.submit(.pushRule(second, .delete)))
            let refused = try await fixture.run(try await fixture.submit(.pushRule(missing, .setEnabled(.enabled))))
            let rules = try await fixture.userContentRules()

            // Assert
            #expect([added, placed, disabled, deleted] == [.succeeded, .succeeded, .succeeded, .succeeded])
            #expect(orderAfterPlacing.map(\.id) == ["fabric.second", "fabric.word"])
            #expect(rules.map(\.id) == ["fabric.word"])
            #expect(rules.first?.enabled == false)
            #expect(rules.first?.pattern == "fabric")
            #expect(refused == .failed(.preconditionFailed))
            #expect(try await fixture.fabricRequests("PUT", to: "/_matrix/client/v3/pushrules/global/override/fabric.missing/enabled") == 0)
        }
    }

    /// A tag added with an order and then removed goes through the per-tag `PUT` and `DELETE`, and tuwunel's
    /// tag set shows the order and then no tag.
    @Test func roomTagEditsLandThroughPerTagEndpoints() async throws {
        try await DocumentFixture.with(suite: "documents-tags") { fixture in
            // Arrange
            let room = try await fixture.createRoom("tags")
            let tags = GetRoomTags(userId: fixture.alice, roomId: room).target

            // Act
            let added = try await fixture.run(try await fixture.submit(.roomTags(room, .add(.favourite, try TagOrder(try JSONNumber("0.25"))))))
            let afterAdd = try await fixture.serverDocument(tags)
            let removed = try await fixture.run(try await fixture.submit(.roomTags(room, .remove(.favourite))))
            let afterRemove = try await fixture.serverDocument(tags)

            // Assert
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
    /// The user-defined content rules of Alice's ruleset in priority order, read straight from tuwunel.
    fileprivate func userContentRules() async throws -> [ListedRule] {
        let ruleset = try await serverDocument(GetPushRulesGlobal().target)
        guard case .some(.array(let rules)) = ruleset["content"] else {
            return []
        }
        return rules.compactMap { value -> ListedRule? in
            guard case .object(let rule) = value, case .some(.string(let id)) = rule["rule_id"], case .some(.bool(false)) = rule["default"],
                case .some(.bool(let enabled)) = rule["enabled"]
            else {
                return nil
            }
            let pattern: String? =
                switch rule["pattern"] {
                case .some(.string(let text)): text
                default: nil
                }
            return ListedRule(id: id, enabled: enabled, pattern: pattern)
        }
    }
}
