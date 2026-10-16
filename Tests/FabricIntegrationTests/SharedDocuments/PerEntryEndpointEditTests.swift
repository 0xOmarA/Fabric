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
/// verifies keeps retrying, so the time limit turns that regression into a failure instead of a hang.
@Suite(.scratchDirectory, .reservedServerSlots(1), .timeLimit(.minutes(3)))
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

    /// Actions set through the editor land through `PUT .../actions` and show in tuwunel's ruleset; Fabric's
    /// single-rule reads (`GET` of the rule, of `/enabled` and of `/actions`) answer what was written; setting
    /// the actions of a rule that does not exist fails with the typed precondition failure without any write;
    /// and each single-rule read of a missing rule is the typed `M_NOT_FOUND`.
    @Test func pushRuleActionsAndSingleRuleReadsMatchTuwunel() async throws {
        try await DocumentFixture.with(suite: "documents-pushrule-actions") { fixture in
            // Arrange
            let word = PushRuleTarget(kind: .content, rule: SharedDocumentKey.RuleID("fabric.word"))
            let missing = PushRuleTarget(kind: .content, rule: SharedDocumentKey.RuleID("fabric.missing"))
            let written: [JSONValue] = ["notify", ["set_tweak": "sound", "value": "default"], ["set_tweak": "highlight"]]
            let expected: [PushAction] = [.notify, .setTweak(.sound("default")), .setTweak(.highlight(.omitted))]
            let added = try await fixture.run(
                try await fixture.submit(.pushRule(word, .add(PushRuleBody(actions: ["notify"], conditions: nil, pattern: "fabric"), .unspecified))))

            // Act
            let setActions = try await fixture.run(try await fixture.submit(.pushRule(word, .setActions(written))))
            let disabled = try await fixture.run(try await fixture.submit(.pushRule(word, .setEnabled(.disabled))))
            let refused = try await fixture.run(try await fixture.submit(.pushRule(missing, .setActions(written))))
            let listed = try await fixture.serverContentRule("fabric.word")
            let rule = try await fixture.read(GetPushRule(kind: .content, ruleId: "fabric.word"))
            let enabled = try await fixture.read(IsPushRuleEnabled(kind: .content, ruleId: "fabric.word"))
            let actions = try await fixture.read(GetPushRuleActions(kind: .content, ruleId: "fabric.word"))
            let missingRule = await fixture.readFailure(GetPushRule(kind: .content, ruleId: "fabric.missing"))
            let missingEnabled = await fixture.readFailure(IsPushRuleEnabled(kind: .content, ruleId: "fabric.missing"))
            let missingActions = await fixture.readFailure(GetPushRuleActions(kind: .content, ruleId: "fabric.missing"))

            // Assert
            #expect([added, setActions, disabled] == [.succeeded, .succeeded, .succeeded])
            #expect(try await fixture.fabricRequests("PUT", to: "/_matrix/client/v3/pushrules/global/content/fabric.word/actions") == 1)
            #expect(listed?.actions == expected)
            #expect(listed?.enabled == false)
            #expect(rule.ruleId == "fabric.word")
            #expect(rule.actions == expected)
            #expect(rule.enabled == false)
            #expect(rule.default == false)
            #expect(rule.pattern == "fabric")
            #expect(enabled.enabled == false)
            #expect(actions.actions == expected)
            #expect(refused == .failed(.preconditionFailed))
            #expect(try await fixture.fabricRequests("PUT", to: "/_matrix/client/v3/pushrules/global/content/fabric.missing/actions") == 0)
            #expect(missingRule == .rejected(.notFound, status: 404))
            #expect(missingEnabled == .rejected(.notFound, status: 404))
            #expect(missingActions == .rejected(.notFound, status: 404))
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

extension DocumentFixture {
    /// The user-defined content rule `id` of Alice's ruleset as tuwunel lists it, read straight from the server
    /// and decoded with the typed ruleset model so actions compare as actions, not as key-ordered JSON.
    fileprivate func serverContentRule(_ id: String) async throws -> PushRuleEntry? {
        let path = GetPushRulesGlobal().target
        let response = try await net.instance.request(RawAdminRequest(method: .get, path: path), as: net.alice).requiring(status: 200..<300, path: path)
        let ruleset = try PushRulesetEntry(json: try response.document().root)
        return ruleset.content?.first { $0.ruleId == id && !$0.default }
    }

    /// The decoded answer of `endpoint` sent through Fabric's own coordinator and proxy, as the client reads.
    fileprivate func read<E: Endpoint>(_ endpoint: E) async throws -> E.Response {
        try await net.coordinator.send(endpoint, scope: net.scope, options: net.options()).value
    }

    /// The typed failure of `endpoint` sent through Fabric's coordinator; `nil` when the server answered.
    fileprivate func readFailure<E: Endpoint>(_ endpoint: E) async -> NetworkFailure? {
        do throws(NetworkFailure) {
            _ = try await net.coordinator.send(endpoint, scope: net.scope, options: net.options())
            return nil
        } catch {
            return error
        }
    }
}
