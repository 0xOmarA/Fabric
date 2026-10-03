import FabricCore
import FabricJSON
import FabricProtocol
import FabricPush
import Foundation

/// Values and builders shared by the FabricPush tests.
enum PushFixtures {
    /// The account whose rules are evaluated.
    static let ownUser = "@alice:example.org"
    /// Another member who sends events.
    static let otherUser = "@bob:example.org"
    /// The room events belong to.
    static let roomId = "!room:example.org"

    /// A parsed JSON value.
    static func view(_ json: String) throws -> JSONView {
        try JSONDocument.parse(Array(json.utf8)).root
    }

    /// The ruleset of a `global` object for `ownUser`.
    static func ruleset(_ global: String) throws -> PushRuleset {
        PushRuleset(try view(global).decode(PushRulesetDefinition.self), ownUserId: try UserId(ownUser))
    }

    /// A clear event in `roomId`.
    static func event(_ json: String) throws -> PushableEvent {
        try PushableEvent(clear: try view(json), room: try RoomId(roomId))
    }

    /// A message from `otherUser` with the given content.
    static func message(_ content: String, type: String = "m.room.message") throws -> PushableEvent {
        try event(#"{"type": "\#(type)", "sender": "\#(otherUser)", "event_id": "$e", "content": \#(content)}"#)
    }

    /// A context with every fact known: a group room of 5, the sender at power 0 under default levels, and
    /// the display name "Alice".
    static func context(
        displayName: Knowledge<UserText> = .known(UserText("Alice")), members: Knowledge<Int> = .known(5),
        senderPower: Knowledge<EffectivePower> = .known(.level(0)),
        notificationPowers: Knowledge<NotificationPowers> = .known(NotificationPowers(levels: [:]))
    ) throws -> PushEvaluationContext {
        PushEvaluationContext(
            ownUserId: try UserId(ownUser), ownDisplayName: displayName, joinedMemberCount: members, senderPower: senderPower,
            notificationPowers: notificationPowers)
    }

    /// The decision for `event` under `rules` and `context`.
    static func decide(_ event: PushableEvent, _ rules: PushRuleset, _ context: PushEvaluationContext) -> PushDecision {
        PushEvaluator().evaluate(event, rules: rules, context: context)
    }

    /// The rule that decided, or `nil` when no rule matched or the decision is undetermined.
    static func decidingRule(_ decision: PushDecision) -> String? {
        switch decision {
        case .notify(let presentation): presentation.rule.rawValue
        case .silent(.rule(let rule)): rule.rawValue
        case .silent(.noRuleMatched), .silent(.ownEvent), .silent(.ignoredSender), .undetermined: nil
        }
    }

    /// The Matrix specification checkout (`FABRIC_SPEC_DIR`, else `.tools/matrix-spec` of this checkout or
    /// of the main checkout when the tests run in a git worktree).
    static func specDirectory() throws -> URL {
        if let path = ProcessInfo.processInfo.environment["FABRIC_SPEC_DIR"] {
            return URL(filePath: path, directoryHint: .isDirectory)
        }
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let candidates = [root, root.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()].map {
            $0.appending(path: ".tools/matrix-spec", directoryHint: .isDirectory)
        }
        guard let found = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }) else {
            throw FixtureError.specMissing
        }
        return found
    }
}

/// Failures of the fixtures.
enum FixtureError: Error {
    /// The specification checkout is missing.
    case specMissing
    /// A spec section the test reads was not found.
    case specSectionMissing(String)
}
