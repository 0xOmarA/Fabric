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
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(6)))
    func keywordDotNetAndSlashAreAcceptedAndNotify() async throws {
        try await LedgerEngine.with(suite: "w72-keywords") { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            let owner = try await LedgerEngine.acquire(fixture)
            try await owner.publishDeviceKeys()
            let room = try await bob.createRoom(name: "dev", encryption: .plain, invite: [fixture.alice])
            try await fixture.join(room)
            try await bob.syncOnce()
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.ownMembership(of: room, snapshot) == 1 }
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
            try await owner.syncOnce { snapshot throws(StoreFailure) in
                Set(try NotificationRulesReading.summary(of: alice, in: snapshot).keywords) == Set(keywords)
            }
            let listed = try await owner.read { snapshot throws(StoreFailure) in try NotificationRulesReading.summary(of: alice, in: snapshot).keywords }
            let server = try await LedgerEngine.rules(fixture).content.map(\.ruleId.rawValue).filter { !$0.hasPrefix(".") }
            let plain = try await bob.sendEvent("m.room.message", ["msgtype": "m.text", "body": "nothing to see"], to: room)
            let message = try await bob.sendEvent("m.room.message", ["msgtype": "m.text", "body": "we use .net and c/c++"], to: room)
            try await owner.syncOnce(timeout: .seconds(120)) { snapshot throws(StoreFailure) in
                guard try EngineProbes.placed(message, in: room, snapshot) else {
                    return false
                }
                return try LedgerEngine.candidate(message, in: room, snapshot) != nil
            }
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
