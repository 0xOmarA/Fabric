import FabricAccount
import FabricAppRole
import FabricCore
import FabricPlatform
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestStore
import FabricWork
import Testing

/// The app's launch finishes an approval a kill interrupted after its rows and before its anchor's promotion (agent
/// access 4.3; C-18): Claude Code is approved by a writer whose promotion never happens, so the Keychain anchor's entry
/// has only `next`; after the app starts, `next` is `current`, so a later write may stage over it.
@MainActor
@Suite(.scratchDirectory)
struct InterruptedApprovalLaunchTests {
    /// After launch the account's anchor entry holds the approval's MAC as `current`, with no `next` left.
    @Test func launchFinishesAnApprovalWhosePromotionWasInterrupted() async throws {
        // Arrange
        var staged: GrantAnchorEntry?
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            staged = try await Self.approveWithoutPromotion(scene, account: account.key)
        }
        let account = open.account.key

        // Act
        await open.scene.settle(untilAsync: { ((try? Self.entry(open.scene, account: account)) ?? nil)?.current != nil })
        let after = try Self.entry(open.scene, account: account)
        await open.close()

        // Assert
        #expect(staged?.current == nil)
        #expect(staged?.next != nil)
        #expect(after == GrantAnchorEntry(current: staged?.next, next: nil))
    }

    /// Approves Claude Code for `account` through the app's grant writer over an anchor whose promotion fails, as a kill
    /// after the rows leaves it; answers the anchor's entry then.
    static func approveWithoutPromotion(_ scene: AppScene, account: AccountKey) async throws -> GrantAnchorEntry? {
        let registry = try await AgentAccessRegistry.open(scene.paths, profile: .app)
        let sealing = CustodianAccessSealing(custodian: scene.custodian)
        let anchor = KeychainGrantAnchorWriter(backend: scene.keychain, item: scene.namespace.grantAnchorItem)
        let writer = AccessGrantWriter(registry: registry, anchor: UnpromotedAnchor(inner: anchor), sealing: sealing, signals: LocalOnlySignals())
        let keys = [AccessKeyring(account: account, source: sealing)]
        let fields = AccessRequestFields(
            identity: AgentRequestFixture.identity, teamName: "Anthropic PBC", declaredName: nil, code: try #require(RequestCode(AgentRequestFixture.code)),
            activationHash: Array(repeating: 7, count: 32))
        guard case .verified(let request) = AccessRequestReader.listing(of: [StoredAccessRequest(fields: fields, macs: fields.macs(under: keys))], accounts: keys).first
        else {
            throw OldApprovalError.requestDidNotVerify
        }
        let body = GrantBody(scope: .readAndSend, options: .defaults, consentedClasses: [.read, .converse], grantedAt: ServerInstant(milliseconds: 1_000))
        _ = try? await writer.approve(request, grants: [account: body])
        return try entry(scene, account: account)
    }

    /// The account's entry in the Keychain anchor.
    static func entry(_ scene: AppScene, account: AccountKey) throws -> GrantAnchorEntry? {
        guard case .present(let entries) = try KeychainGrantAnchor(backend: scene.keychain, item: scene.namespace.grantAnchorItem).contents() else {
            return nil
        }
        return entries[account]
    }
}

/// An anchor whose promotion never happens, as a kill between the rows and the promotion leaves it.
private struct UnpromotedAnchor: GrantAnchorWriting {
    /// The anchor written through.
    let inner: KeychainGrantAnchorWriter

    /// The contents.
    func contents() async throws(GrantAnchorFailure) -> GrantAnchorContents {
        try await inner.contents()
    }

    /// Stages through.
    func stage(_ next: AccessMAC, for account: AccountKey) async throws(GrantAnchorFailure) {
        try await inner.stage(next, for: account)
    }

    /// The process died first.
    func promote(_ account: AccountKey) async throws(GrantAnchorFailure) {
        throw .unavailable
    }

    /// Removes through.
    func remove(_ account: AccountKey) async throws(GrantAnchorFailure) {
        try await inner.remove(account)
    }

    /// Deletes through.
    func deleteAll() async throws(GrantAnchorFailure) {
        try await inner.deleteAll()
    }
}
