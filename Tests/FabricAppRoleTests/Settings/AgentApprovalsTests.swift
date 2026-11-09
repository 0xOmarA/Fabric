import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricNotify
import FabricPlatform
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Testing

/// The approval sheet's side in the app (agent access 4.2, 4.3, 4.5): what the sheet says and what Allow writes come
/// from the catalog summary the running agent published in `access_catalog`, so a grant consents only to the classes
/// the user was shown ("No silent widening"), and with no summary nothing is offered or written. Each grant is read
/// back as the agent reads it: the registry's rows opened under the account's key and checked against the Keychain
/// anchor.
@Suite(.scratchDirectory)
struct AgentApprovalsTests {
    /// Ava's account.
    static let ava = try! AccountKey("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
    /// Bea's account.
    static let bea = try! AccountKey("bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
    /// The requesting client.
    static let claude = ClientIdentity(
        code: .signed(team: TeamIdentifier("Q6L2SF6YDW"), identifier: SigningIdentifier("com.anthropic.claude-code")), kind: .commandLineAgent,
        displayName: "Claude Code", iconPath: nil)
    /// The request's code.
    static let code = "K7Q-42F"

    /// Allow at Read and Send with Ava checked, Bea unchecked and encrypted conversations left out, over a catalog that
    /// offers reading, conversing and membership: Ava's grant consents to exactly those three classes (none of the
    /// profile, room settings, moderation, security or account classes the scope would also admit), its options exclude
    /// encrypted conversations and ask before messaging someone new, and Bea, on whom the request also verified, gets
    /// no grant.
    @Test func allowConsentsToWhatThePublishedCatalogOffersOnTheCheckedAccountsOnly() async throws {
        // Arrange
        let world = try await ApprovalWorld.make(publishing: [
            CatalogSummaryTool(name: "read_messages", title: "Read Messages", classes: [.read], files: .noFiles, kind: .query),
            CatalogSummaryTool(name: "send_message", title: "Send Message", classes: [.converse], files: .takesFiles, kind: .command),
            CatalogSummaryTool(name: "join_conversation", title: "Join Conversation", classes: [.membership], files: .noFiles, kind: .command),
        ])
        let choice = AgentApprovalChoice(
            readAndSend: true, accounts: [Self.ava.rawValue], includeEncrypted: false, askNewPeople: true, askJoining: false, understood: true)

        // Act
        let kept = await world.approvals.allow(Self.code, choice, accounts: [Self.ava, Self.bea])
        let grants = try await world.grants()

        // Assert
        #expect(kept)
        #expect(grants.map(\.account) == [Self.ava])
        let body = try #require(grants.first?.body)
        #expect(body.scope == .readAndSend)
        #expect(body.consentedClasses == [.read, .converse, .membership])
        #expect(body.options.encrypted == .excluded)
        #expect(body.options.newPeople == .ask)
        #expect(body.options.joining == .dontAsk)
    }

    /// The sheet's sentence for each scope is generated from the classes the published catalog offers there: over a
    /// catalog that offers only reading and sending, Read Only reads the reading clause and Read and Send adds only the
    /// sending clause, never the membership, profile or room settings clauses of a catalog it is not.
    @Test func theSheetSaysWhatThePublishedCatalogOffersAtEachScope() async throws {
        // Arrange
        let world = try await ApprovalWorld.make(publishing: [
            CatalogSummaryTool(name: "read_messages", title: "Read Messages", classes: [.read], files: .noFiles, kind: .query),
            CatalogSummaryTool(name: "send_message", title: "Send Message", classes: [.converse], files: .takesFiles, kind: .command),
        ])

        // Act
        let reading = await world.approvals.approval(of: Self.code, accounts: world.accounts)

        // Assert
        guard case .sheet(let sheet) = reading else {
            Issue.record("no sheet: \(reading)")
            return
        }
        #expect(sheet.readOnlySentence == "Can read your conversations and messages and wait for new ones.")
        #expect(
            sheet.readAndSendSentence
                == "Can read your conversations and messages and wait for new ones. Can also send messages and files and start conversations.")
        #expect(sheet.accounts.map(\.id) == [Self.ava.rawValue, Self.bea.rawValue])
    }

    /// With no catalog published (no agent of this build has started), Review… finds the request waiting but offers no
    /// sheet, and Allow writes no client and no grant.
    @Test func withNoPublishedCatalogNoApprovalIsOfferedOrWritten() async throws {
        // Arrange
        let world = try await ApprovalWorld.make(publishing: nil)
        let choice = AgentApprovalChoice(
            readAndSend: true, accounts: [Self.ava.rawValue, Self.bea.rawValue], includeEncrypted: true, askNewPeople: false, askJoining: false,
            understood: true)

        // Act
        let reading = await world.approvals.approval(of: Self.code, accounts: world.accounts)
        let kept = await world.approvals.allow(Self.code, choice, accounts: [Self.ava, Self.bea])
        let snapshot = try await AgentAccessRegistry.open(world.paths, profile: .app).snapshot()

        // Assert
        #expect(reading == .agentNotStarted)
        #expect(kept == false)
        #expect(snapshot.clients.isEmpty)
        #expect(snapshot.grants.isEmpty)
    }
}

/// One data root with `agent.sqlite` holding a request of Claude Code verified on Ava's and Bea's accounts, a Keychain
/// in memory for the anchor, fixed sealing keys and the app's approvals over them.
struct ApprovalWorld {
    /// The data root.
    let paths: FabricPaths
    /// The approvals under test.
    let approvals: AgentApprovals
    /// The anchor's reader over the same Keychain.
    let anchor: KeychainGrantAnchor
    /// The accounts' keys.
    let sealing: FixedAccountSealing
    /// Ava's and Bea's registrations, which name the sheet's checkboxes.
    let accounts: [RegisteredAccount]

    /// A world whose agent published a catalog of `tools`, or none when `tools` is `nil`.
    static func make(publishing tools: [CatalogSummaryTool]?) async throws -> ApprovalWorld {
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "agent-approvals"))
        let store = try await AgentStatusStore.open(paths, profile: .host)
        let sealing = FixedAccountSealing()
        let keys = [AgentApprovalsTests.ava, AgentApprovalsTests.bea].map { AccessKeyring(account: $0, source: sealing) }
        let fields = AccessRequestFields(
            identity: AgentApprovalsTests.claude, teamName: "Anthropic PBC", declaredName: nil, code: try #require(RequestCode(AgentApprovalsTests.code)),
            activationHash: Array(repeating: 7, count: 32))
        try await store.recordAccessRequest(fields, macs: fields.macs(under: keys))
        if let tools {
            let digest = try #require(CatalogDigest(bytes: Array(repeating: 3, count: 32)))
            try await store.publishCatalogSummary(CatalogSummary(digest: digest, build: BuildStamp(bytes: [1]), tools: tools))
        }
        let registry = try await AccountRegistry.open(paths, writer: .app, profile: .host, signals: LocalOnlySignals())
        var accounts: [RegisteredAccount] = []
        for (index, key) in [AgentApprovalsTests.ava, AgentApprovalsTests.bea].enumerated() {
            accounts.append(
                try await registry.create(
                    NewRegistration(
                        key: key, userId: try UserId("@user\(index):fabric.test"), deviceId: try DeviceId("DEVICE\(index)"),
                        homeserver: try HomeserverURL(validating: "https://fabric.test"))))
        }
        let keychain = MemoryKeychain()
        let item = KeychainNamespace.testRun("agent-approvals").grantAnchorItem
        let approvals = AgentApprovals(
            agentStore: store, paths: paths, anchor: KeychainGrantAnchorWriter(backend: keychain, item: item), sealing: sealing,
            signals: RecordedSignals(), clocks: HomeserverClockBook())
        return ApprovalWorld(
            paths: paths, approvals: approvals, anchor: KeychainGrantAnchor(backend: keychain, item: item), sealing: sealing, accounts: accounts)
    }

    /// Claude Code's grants as the agent reads them: the registry's rows opened under each account's key and checked
    /// against the anchor, by account.
    func grants() async throws -> [VerifiedGrant] {
        let snapshot = try await AgentAccessRegistry.open(paths, profile: .app).snapshot()
        let contents = try anchor.contents()
        guard case .verified(let set) = GrantVerifier.verify(snapshot, anchor: .success(contents), sealing: sealing) else {
            throw ApprovalWorldFailure.unverified
        }
        return set.grants[AgentApprovalsTests.claude.key] ?? []
    }
}

/// Why a world's grants could not be read.
enum ApprovalWorldFailure: Error {
    /// The grants did not verify against the anchor.
    case unverified
}

/// A fixed sealing key per account, derived from the account's key.
struct FixedAccountSealing: AccountSealingSource {
    /// The key of `account`.
    func sealing(for account: AccountKey) -> any SealingKeyProvider {
        let bytes = Array(account.rawValue.utf8.prefix(32))
        return FixedSealingKey(key: try! SealingKey(SecretBytes(bytes + Array(repeating: 0, count: 32 - bytes.count))))
    }
}

/// A provider answering one key.
struct FixedSealingKey: SealingKeyProvider {
    /// The key.
    let key: SealingKey

    /// The key, available.
    func currentSealingKey() -> SealingKeyRead {
        .available(key)
    }
}
