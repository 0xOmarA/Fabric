import FabricCore
import FabricJSON
import FabricNotify
import FabricProtocol
import FabricPush
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// Keyword rules against tuwunel (PN 1.12; `pushrules.yaml` setPushRule `ruleId`, `push.md` content rules): keywords
/// the spec forbids as rule IDs are written under a valid ID with the keyword as the pattern, so the server accepts
/// them, the settings read lists them, and a message containing them highlights in Fabric's ledger and counts as it
/// does on the server.
@Suite(.serialized, .scratchDirectory)
struct KeywordRulesIntegrationTests {
    /// Alice adds the keywords ".net" and "c/c++" the way the notification pane's backend does: the edits
    /// `NotificationRulesReading` computes from the rules sync stored, each merged onto the server's latest ruleset and
    /// sent by the shared-document editor as its one `PUT`. Tuwunel accepts both, the synced rules list both as
    /// keywords, and Bob's "we use .net and c/c++" is notified by tuwunel and highlights in Fabric's counts and ledger,
    /// while his plain message does not highlight. Under the old rule IDs (the keyword itself) both `PUT`s are refused.
    /// Every wait for Fabric's store wakes on the owner's commits (`syncUntilCommitted`), never on a clock, and waits
    /// for what sync delivers (the membership, the server's rules, Bob's message), not for the reads under test.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(1)))
    func keywordDotNetAndSlashAreAcceptedAndNotify() async throws {
        try await LedgerEngine.with(suite: "w72-keywords") { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            let owner = try await LedgerEngine.acquire(fixture)
            let room = try await bob.createRoom(name: "dev", encryption: .plain, invite: [fixture.alice])
            try await fixture.join(room)
            try await bob.syncOnce()
            try await owner.syncUntilCommitted { snapshot throws(StoreFailure) in try EngineProbes.ownMembership(of: room, snapshot) == 1 }
            let alice = fixture.alice
            let editor = SharedDocumentEditor(account: alice, accountKey: fixture.net.account, sender: fixture.net.coordinator)
            let keywords = [".net", "c/c++"]

            // Act
            for keyword in keywords {
                let edits = try await owner.read { snapshot throws(StoreFailure) in
                    try NotificationRulesReading.edits(for: .addKeyword(keyword), of: alice, in: snapshot)
                }
                for edit in edits {
                    try await Self.write(edit, with: editor)
                }
            }
            let server = try await LedgerEngine.rules(fixture).content.map(\.ruleId.rawValue).filter { !$0.hasPrefix(".") }
            try await owner.syncUntilCommitted { snapshot throws(StoreFailure) in
                try Self.storedContentRuleIds(of: alice, snapshot).isSuperset(of: server)
            }
            let listed = try await owner.read { snapshot throws(StoreFailure) in try NotificationRulesReading.summary(of: alice, in: snapshot).keywords }
            let plain = try await bob.sendEvent("m.room.message", ["msgtype": "m.text", "body": "nothing to see"], to: room)
            let message = try await bob.sendEvent("m.room.message", ["msgtype": "m.text", "body": "we use .net and c/c++"], to: room)
            try await owner.syncUntilCommitted { snapshot throws(StoreFailure) in try EngineProbes.placed(message, in: room, snapshot) }
            let state = try await owner.read { snapshot throws(StoreFailure) in try LedgerEngine.candidate(message, in: room, snapshot) }
            let highlights = try await owner.read { snapshot throws(StoreFailure) -> Int? in
                guard case .counted(let counts) = try UnreadRead.counts(of: room, account: alice, in: snapshot) else {
                    return nil
                }
                return counts.total.highlight.value
            }
            let notified = try await LedgerEngine.notified(fixture)
            await bob.stop()

            // Assert
            #expect(Set(listed) == Set(keywords))
            #expect(server.count == 2)
            #expect(server.allSatisfy { SharedDocumentKey.RuleID.isUserDefinable($0) }, "\(server)")
            #expect(state?.isVisible == true, "\(String(describing: state))")
            #expect(highlights == 1)
            #expect(notified.contains(message.rawValue))
            #expect(notified.contains(plain.rawValue))
            await owner.release()
        }
    }

    /// The IDs of the content rules in the `m.push_rules` document the store holds from sync, none before it arrives: the
    /// wait for the server's rules to reach Fabric, so a wrong keyword list is a failed expectation rather than a wait
    /// that never ends.
    static func storedContentRuleIds(of account: UserId, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Set<String> {
        guard let bytes = try snapshot.query(GlobalDocumentProbe.ofType, "m.push_rules").first,
            let root = try? RawJSON(bytes: bytes).document().root, let content = try? EventContentView(root),
            let global = try? PushRulesetDefinition.global(of: content)
        else {
            return []
        }
        return Set(PushRuleset(global, ownUserId: account).content.map(\.ruleId.rawValue))
    }

    /// Sends one keyword edit as `sync.editSharedDocument` does after its merge: read the latest ruleset, merge, send the
    /// frozen request once (a refusal throws).
    static func write(_ edit: SharedDocumentEdit, with editor: SharedDocumentEditor) async throws {
        let keyed = try KeyedDocumentEdit(edit)
        let latest = try await editor.fetchLatest(keyed.key, trace: .random())
        guard case .write(let write) = SharedDocumentMerge.merge(keyed, onto: latest, policy: .waitForUser) else {
            throw HarnessFailure.malformed(what: "keyword edit", reason: "no write after the merge")
        }
        try await editor.put(write, to: keyed.key, trace: .random())
    }
}
