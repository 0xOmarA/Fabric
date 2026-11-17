import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPlatform
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Testing

/// The app's launch rewrites a program's approval stored before the six asks (owner's rule: a program asks before it
/// does what other people see; agent access 4.2): Claude Code approved at Read and Send with its grant in the options'
/// first form, neither ask on, as builds before the asks wrote it; after the app starts, the grant is sealed in the second
/// form with every ask on, still verifies against the Keychain anchor, and keeps its other options.
@MainActor
@Suite(.scratchDirectory)
struct OldApprovalLaunchTests {
    /// The first form as such a build sealed it.
    static let firstForm = #"{"encrypted":"excluded","new_people":"dontAsk","joining":"dontAsk","files":"dontAsk","sends":"silent","pushes":"off"}"#

    /// After launch the grant holds `asks`, every ask on, under a body that still verifies.
    @Test func launchRewritesAnApprovalOfTheFirstForm() async throws {
        // Arrange
        var stored: [UInt8] = []
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            stored = try await Self.approveInFirstForm(scene, account: account.key)
        }
        let sealing = CustodianAccessSealing(custodian: open.scene.custodian)

        // Act
        await open.scene.settle(untilAsync: { (try? await Self.options(open.scene, account: open.account.key, sealing: sealing)).map(\.hasAsks) == true })
        let after = try await Self.options(open.scene, account: open.account.key, sealing: sealing)
        let verified = try await Self.verifiedOptions(open.scene, sealing: sealing)
        await open.close()

        // Assert
        #expect(!stored.isEmpty)
        #expect(after.hasAsks)
        #expect(!after.hasNewPeople)
        #expect(verified == [try GrantOptions(json: try JSONDocument.parse(Array(Self.firstForm.utf8)).root)])
        #expect(verified.first?.asks == .everything)
    }

    /// Approves Claude Code for `account` through the app's grant writer, then seals its body again in the first form,
    /// as an older build left it; answers the stored body.
    static func approveInFirstForm(_ scene: AppScene, account: AccountKey) async throws -> [UInt8] {
        let registry = try await AgentAccessRegistry.open(scene.paths, profile: .app)
        let sealing = CustodianAccessSealing(custodian: scene.custodian)
        let writer = AccessGrantWriter(
            registry: registry, anchor: KeychainGrantAnchorWriter(backend: scene.keychain, item: scene.namespace.grantAnchorItem), sealing: sealing,
            signals: LocalOnlySignals())
        let keys = [AccessKeyring(account: account, source: sealing)]
        let fields = AccessRequestFields(
            identity: AgentRequestFixture.identity, teamName: "Anthropic PBC", declaredName: nil, code: try #require(RequestCode(AgentRequestFixture.code)),
            activationHash: Array(repeating: 7, count: 32))
        guard case .verified(let request) = AccessRequestReader.listing(of: [StoredAccessRequest(fields: fields, macs: fields.macs(under: keys))], accounts: keys).first
        else {
            throw OldApprovalError.requestDidNotVerify
        }
        let body = GrantBody(scope: .readAndSend, options: .defaults, consentedClasses: [.read, .converse], grantedAt: ServerInstant(milliseconds: 1_000))
        try await writer.approve(request, grants: [account: body])
        let row = try #require(try await registry.snapshot().grants.first)
        let first = #"{"scope":"readAndSend","options":\#(firstForm),"consented_classes":["converse","read"],"granted_at":1000}"#
        let sealed = try keys[0].seal(Array(first.utf8), column: .grantBody, rowKey: row.bodyRowKey)
        let raw = try await SharedDatabase.open(scene.paths.registry, kind: .registry, modules: try SchemaModuleSet.registryWithAgentAccess, profile: .host).database
        try await raw.write { txn throws(StoreFailure) in
            try txn.execute(FirstFormBody.set, FirstFormBodyBindings(body: sealed.bytes, client: row.client.bytes, account: Array(account.rawValue.utf8)))
        }
        return sealed.bytes
    }

    /// The options of the account's grant as sealed now.
    static func options(_ scene: AppScene, account: AccountKey, sealing: CustodianAccessSealing) async throws -> SealedOptions {
        let row = try #require(try await AgentAccessRegistry.open(scene.paths, profile: .app).snapshot().grants.first)
        let plaintext = try AccessKeyring(account: account, source: sealing).unseal(SealedBlob(bytes: row.body), column: .grantBody, rowKey: row.bodyRowKey)
        let options = try JSONDocument.parse(plaintext).root.member("options")
        return SealedOptions(hasAsks: (try? options.member("asks")) != nil, hasNewPeople: (try? options.member("new_people")) != nil)
    }

    /// The options of every grant as the agent verifies them against the Keychain anchor.
    static func verifiedOptions(_ scene: AppScene, sealing: CustodianAccessSealing) async throws -> [GrantOptions] {
        let snapshot = try await AgentAccessRegistry.open(scene.paths, profile: .app).snapshot()
        let contents = try KeychainGrantAnchor(backend: scene.keychain, item: scene.namespace.grantAnchorItem).contents()
        guard case .verified(let set) = GrantVerifier.verify(snapshot, anchor: .success(contents), sealing: sealing) else {
            throw OldApprovalError.grantsDidNotVerify
        }
        return set.grants.values.flatMap { grants in grants.map { $0.body.options } }
    }
}

/// What a grant's sealed options hold.
struct SealedOptions: Sendable {
    /// The second form's `asks`.
    let hasAsks: Bool
    /// The first form's `new_people`.
    let hasNewPeople: Bool
}

/// Why a step of the test could not go on.
enum OldApprovalError: Error {
    /// The built request did not verify.
    case requestDidNotVerify
    /// The grants did not verify against the anchor.
    case grantsDidNotVerify
}

/// Sets one grant row's sealed body.
private enum FirstFormBody: StoreStatement {
    /// The statement.
    case set

    /// Body, client, account.
    typealias Bindings = FirstFormBodyBindings

    /// The SQL.
    var sql: StaticString { "UPDATE access_grant SET body = ? WHERE client_key = ? AND account_key = ?" }
    /// `agent_access`.
    var module: SchemaModuleID { .agentAccess }
}

/// The parameters of `FirstFormBody`.
private struct FirstFormBodyBindings: SQLBindable {
    /// The sealed body.
    let body: [UInt8]
    /// The client's key.
    let client: [UInt8]
    /// The account's key text.
    let account: [UInt8]

    /// Binds in order.
    func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        try Parameters(body, client, account).bind(to: &cursor)
    }
}
