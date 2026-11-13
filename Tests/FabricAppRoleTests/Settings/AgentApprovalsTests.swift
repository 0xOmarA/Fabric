import FabricAPI
import FabricAccount
@testable import FabricAppRole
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
        #expect(kept == .kept)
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
        #expect(kept == .failed)
        #expect(snapshot.clients.isEmpty)
        #expect(snapshot.grants.isEmpty)
    }
}

/// The answers to an approval sheet as `AgentApprovals` writes them whoever calls it (agent access 4.4 step 5, 4.5):
/// Allow only with what the sheet requires, one answer per request, and the sheet's icon, file question and review of
/// new abilities from what was measured and what the running agent's catalog offers.
@Suite(.scratchDirectory)
struct AgentAnswerRulesTests {
    /// A reading and sending catalog whose send takes files.
    static let sending = [
        CatalogSummaryTool(name: "read_messages", title: "Read Messages", classes: [.read], files: .noFiles, kind: .query),
        CatalogSummaryTool(name: "send_message", title: "Send Message", classes: [.converse], files: .takesFiles, kind: .command),
    ]

    /// Allow on a command-line agent's request without "I understand", or with no account checked, writes nothing,
    /// though the sheet's button is the only caller that disables it; with both it is kept.
    @Test func allowWithoutTheAcknowledgementOrAnAccountWritesNothing() async throws {
        // Arrange
        let world = try await ApprovalWorld.make(publishing: Self.sending)
        let unacknowledged = AgentApprovalChoice(
            readAndSend: true, accounts: [AgentApprovalsTests.ava.rawValue], includeEncrypted: true, askNewPeople: false, askJoining: false, understood: false)
        var noAccount = unacknowledged
        noAccount.accounts = []
        noAccount.understood = true
        var allowed = unacknowledged
        allowed.understood = true
        let keys = [AgentApprovalsTests.ava, AgentApprovalsTests.bea]

        // Act
        let withoutUnderstanding = await world.approvals.allow(AgentApprovalsTests.code, unacknowledged, accounts: keys)
        let withoutAccount = await world.approvals.allow(AgentApprovalsTests.code, noAccount, accounts: keys)
        let before = try await AgentAccessRegistry.open(world.paths, profile: .app).snapshot()
        let kept = await world.approvals.allow(AgentApprovalsTests.code, allowed, accounts: keys)

        // Assert
        #expect(withoutUnderstanding == .failed)
        #expect(withoutAccount == .failed)
        #expect(before.clients.isEmpty)
        #expect(before.grants.isEmpty)
        #expect(kept == .kept)
        #expect(try await world.grants().map(\.account) == [AgentApprovalsTests.ava])
    }

    /// An application started by macOS needs no "I understand": Allow without it is kept.
    @Test func anApplicationIsAllowedWithoutTheAcknowledgement() async throws {
        // Arrange
        let desktop = ClientIdentity(
            code: .signed(team: TeamIdentifier("Q6L2SF6YDW"), identifier: SigningIdentifier("com.anthropic.claudefordesktop")), kind: .application,
            displayName: "Claude", iconPath: "/Applications/Claude.app")
        let world = try await ApprovalWorld.make(publishing: Self.sending, identity: desktop)
        let choice = AgentApprovalChoice(
            readAndSend: false, accounts: [AgentApprovalsTests.ava.rawValue], includeEncrypted: true, askNewPeople: false, askJoining: false, understood: false)

        // Act
        let kept = await world.approvals.allow(AgentApprovalsTests.code, choice, accounts: [AgentApprovalsTests.ava])

        // Assert
        #expect(kept == .kept)
    }

    /// Escape after Allow: once Allow is written, Don't Allow on the same request finds it answered and writes nothing,
    /// so the client stays approved with its grant; Allow again is refused the same way.
    @Test func aSecondAnswerNeverOverwritesTheFirst() async throws {
        // Arrange
        let world = try await ApprovalWorld.make(publishing: Self.sending)
        let choice = AgentApprovalChoice(
            readAndSend: false, accounts: [AgentApprovalsTests.ava.rawValue], includeEncrypted: true, askNewPeople: false, askJoining: false, understood: true)
        let keys = [AgentApprovalsTests.ava, AgentApprovalsTests.bea]
        let allowed = await world.approvals.allow(AgentApprovalsTests.code, choice, accounts: keys)

        // Act
        let denied = await world.approvals.deny(AgentApprovalsTests.code, accounts: keys)
        let again = await world.approvals.allow(AgentApprovalsTests.code, choice, accounts: keys)
        let snapshot = try await AgentAccessRegistry.open(world.paths, profile: .app).snapshot()

        // Assert
        #expect(allowed == .kept)
        #expect(denied == .alreadyAnswered)
        #expect(again == .alreadyAnswered)
        #expect(snapshot.clients.map(\.decision) == [.approved])
        #expect(try await world.grants().map(\.body.scope) == [.read])
    }

    /// The sheet draws the measured bundle's icon for signed code, and the generic executable icon for code with no
    /// bundle and for unsigned code, whatever bundle it names.
    @Test func theSheetDrawsTheMeasuredIconAndTheGenericOneForUnsignedCode() async throws {
        // Arrange
        let signed = ClientIdentity(
            code: .signed(team: TeamIdentifier("Q6L2SF6YDW"), identifier: SigningIdentifier("com.anthropic.claudefordesktop")), kind: .application,
            displayName: "Claude", iconPath: "/Applications/Claude.app")
        let bare = ClientIdentity(code: signed.code, kind: .commandLineAgent, displayName: "claude", iconPath: nil)
        let unsigned = ClientIdentity(
            code: .unstable(cdhash: CodeDirectoryHash(bytes: Array(repeating: 9, count: 20)), path: ExecutablePath("/Users/me/bin/Claude.app/Contents/MacOS/Claude")),
            kind: .application, displayName: "Claude", iconPath: "/Users/me/bin/Claude.app")

        var worlds: [ApprovalWorld] = []
        for identity in [signed, bare, unsigned] {
            worlds.append(try await ApprovalWorld.make(publishing: Self.sending, identity: identity))
        }

        // Act
        var icons: [AgentAppIcon?] = []
        for world in worlds {
            let reading = await world.approvals.approval(of: AgentApprovalsTests.code, accounts: world.accounts)
            guard case .sheet(let sheet) = reading else {
                icons.append(nil)
                continue
            }
            icons.append(sheet.icon)
        }

        // Assert
        #expect(icons == [.bundle("/Applications/Claude.app"), .genericExecutable, .genericExecutable])
    }

    /// "Ask before sending files from this Mac" is offered at a scope only while the catalog offers a tool that takes
    /// files there: at Read and Send over a catalog whose send takes files, where turning it off writes `dontAsk`; never
    /// at Read Only, and never over a catalog with no such tool, where the grant keeps asking.
    @Test func theFileQuestionFollowsTheCatalog() async throws {
        // Arrange
        let withFiles = try await ApprovalWorld.make(publishing: Self.sending)
        let withoutFiles = try await ApprovalWorld.make(publishing: [
            CatalogSummaryTool(name: "read_messages", title: "Read Messages", classes: [.read], files: .noFiles, kind: .query),
            CatalogSummaryTool(name: "send_message", title: "Send Message", classes: [.converse], files: .noFiles, kind: .command),
        ])
        let choice = AgentApprovalChoice(
            readAndSend: true, accounts: [AgentApprovalsTests.ava.rawValue], includeEncrypted: true, askNewPeople: false, askJoining: false, understood: true,
            askFiles: false)

        // Act
        let offered = await withFiles.approvals.approval(of: AgentApprovalsTests.code, accounts: withFiles.accounts)
        let notOffered = await withoutFiles.approvals.approval(of: AgentApprovalsTests.code, accounts: withoutFiles.accounts)
        _ = await withFiles.approvals.allow(AgentApprovalsTests.code, choice, accounts: [AgentApprovalsTests.ava])
        _ = await withoutFiles.approvals.allow(AgentApprovalsTests.code, choice, accounts: [AgentApprovalsTests.ava])
        let asked = try await withFiles.grants().map(\.body.options.files)
        let keptAsking = try await withoutFiles.grants().map(\.body.options.files)

        // Assert
        guard case .sheet(let sheet) = offered, case .sheet(let plain) = notOffered else {
            Issue.record("no sheet: \(offered) \(notOffered)")
            return
        }
        var readOnly = choice
        readOnly.readAndSend = false
        #expect(sheet.offersFileQuestion(for: choice))
        #expect(!sheet.offersFileQuestion(for: readOnly))
        #expect(sheet.initialChoice.askFiles)
        #expect(!plain.offersFileQuestion(for: choice))
        #expect(asked == [.dontAsk])
        #expect(keptAsking == [.ask])
    }

    /// An app approved at Read and Send over a catalog of reading and sending lists as able to read and send; once the
    /// running agent's catalog also offers joining, it lists as "New abilities to review" and its review sheet starts
    /// from its grant (Read and Send, its account); Allow there consents to joining and the app lists as able to read
    /// and send again, while Don't Allow on the review writes nothing.
    @Test func newAbilitiesAreReviewedAndExtendTheConsent() async throws {
        // Arrange
        let world = try await ApprovalWorld.make(publishing: Self.sending)
        let choice = AgentApprovalChoice(
            readAndSend: true, accounts: [AgentApprovalsTests.ava.rawValue], includeEncrypted: true, askNewPeople: false, askJoining: false, understood: true)
        _ = await world.approvals.allow(AgentApprovalsTests.code, choice, accounts: [AgentApprovalsTests.ava])
        let reader = AgentAppsReader(agentStore: world.store, paths: world.paths, anchor: world.anchor, sealing: world.sealing)
        let approved = await reader.apps(for: [AgentApprovalsTests.ava])
        try await world.publish(Self.sending + [
            CatalogSummaryTool(name: "join_conversation", title: "Join Conversation", classes: [.membership], files: .noFiles, kind: .command)
        ])
        let client = AgentAppsReader.hex(AgentApprovalsTests.claude.key)

        // Act
        let widened = await reader.apps(for: [AgentApprovalsTests.ava])
        let reading = await world.approvals.abilities(of: client, accounts: world.accounts)
        let denied = await world.approvals.deny(client, accounts: [AgentApprovalsTests.ava])
        guard case .sheet(let sheet) = reading else {
            Issue.record("no review: \(reading)")
            return
        }
        var reviewed = sheet.initialChoice
        reviewed.understood = true
        let kept = await world.approvals.allow(client, reviewed, accounts: [AgentApprovalsTests.ava])
        let after = await reader.apps(for: [AgentApprovalsTests.ava])
        let consented = try await world.grants().map(\.body.consentedClasses)

        // Assert
        #expect(approved.withoutDetails == .listed([AgentAppRow(id: client, name: "Claude Code", status: AgentsCopy.canReadAndSend)]))
        #expect(widened.withoutDetails == .listed([AgentAppRow(id: client, name: "Claude Code", status: AgentsCopy.newAbilities, newAbilities: true)]))
        #expect(sheet.subject == .newAbilities)
        #expect(sheet.code == client)
        #expect(sheet.initialChoice.readAndSend)
        #expect(sheet.initialChoice.accounts == [AgentApprovalsTests.ava.rawValue])
        #expect(denied == .failed)
        #expect(kept == .kept)
        #expect(consented == [[.read, .converse, .membership]])
        #expect(after.withoutDetails == .listed([AgentAppRow(id: client, name: "Claude Code", status: AgentsCopy.canReadAndSend)]))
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
    /// `agent.sqlite`.
    let store: AgentStatusStore

    /// A world whose agent published a catalog of `tools`, or none when `tools` is `nil`, with a request of `identity`.
    static func make(publishing tools: [CatalogSummaryTool]?, identity: ClientIdentity = AgentApprovalsTests.claude) async throws -> ApprovalWorld {
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "agent-approvals"))
        let store = try await AgentStatusStore.open(paths, profile: .host)
        let sealing = FixedAccountSealing()
        let keys = [AgentApprovalsTests.ava, AgentApprovalsTests.bea].map { AccessKeyring(account: $0, source: sealing) }
        let fields = AccessRequestFields(
            identity: identity, teamName: "Anthropic PBC", declaredName: nil, code: try #require(RequestCode(AgentApprovalsTests.code)),
            activationHash: Array(repeating: 7, count: 32))
        try await store.recordAccessRequest(fields, macs: fields.macs(under: keys))
        if let tools, let summary = Self.summary(of: tools) {
            try await store.publishCatalogSummary(summary)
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
            paths: paths, approvals: approvals, anchor: KeychainGrantAnchor(backend: keychain, item: item), sealing: sealing, accounts: accounts,
            store: store)
    }

    /// A summary of `tools`, as a running agent publishes it.
    static func summary(of tools: [CatalogSummaryTool]) -> CatalogSummary? {
        CatalogDigest(bytes: Array(repeating: 3, count: 32)).map { CatalogSummary(digest: $0, build: BuildStamp(bytes: [1]), tools: tools) }
    }

    /// The agent publishes a catalog of `tools` at a later start.
    func publish(_ tools: [CatalogSummaryTool]) async throws {
        let summary = try #require(Self.summary(of: tools))
        try await store.publishCatalogSummary(summary)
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

extension AgentAppsState {
    /// The rows without what a decided app's section shows (signer, scope, accounts, times), for checks of the card's
    /// rows alone.
    var withoutDetails: AgentAppsState {
        guard case .listed(let rows) = self else {
            return self
        }
        return .listed(rows.map { AgentAppRow(id: $0.id, name: $0.name, status: $0.status, request: $0.request, newAbilities: $0.newAbilities) })
    }
}
