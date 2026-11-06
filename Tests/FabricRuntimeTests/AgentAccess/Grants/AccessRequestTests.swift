import FabricAccount
import FabricCore
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Testing

/// Request rows (agent access 4.3, 4.4, AA-T29): the agent MACs every measured field per registered account; the app
/// lists a row whose MAC does not verify as damaged and never approves it; adding an account signs only rows the agent
/// measured or that already verify; the rows are capped at 64, least recently seen first.
@Suite(.scratchDirectory)
struct AccessRequestTests {
    /// The genuine fields.
    private static let fields = AccessRequestFields(
        identity: GrantWorld.claude, teamName: "Anthropic PBC", declaredName: "claude-code", code: RequestCode("K7Q-42F")!,
        activationHash: Array(repeating: 9, count: 32))

    /// Keys of alice and bob.
    private static func keys(_ sealing: TestSealing, _ accounts: [AccountKey] = [GrantWorld.alice, GrantWorld.bob]) -> [AccessKeyring] {
        accounts.map { AccessKeyring(account: $0, source: sealing) }
    }

    /// The fields with one measured value edited.
    private static func edited(_ edit: RequestEdit) -> AccessRequestFields {
        let identity = fields.identity
        switch edit {
        case .displayName:
            return AccessRequestFields(
                identity: ClientIdentity(code: identity.code, kind: identity.kind, displayName: "Claude Code ", iconPath: identity.iconPath),
                teamName: fields.teamName, declaredName: fields.declaredName, code: fields.code, activationHash: fields.activationHash)
        case .declaredName:
            return AccessRequestFields(
                identity: identity, teamName: fields.teamName, declaredName: "my-agent", code: fields.code, activationHash: fields.activationHash)
        case .iconPath:
            return AccessRequestFields(
                identity: ClientIdentity(code: identity.code, kind: identity.kind, displayName: identity.displayName, iconPath: "/Users/me/Pictures/icon.icns"),
                teamName: fields.teamName, declaredName: fields.declaredName, code: fields.code, activationHash: fields.activationHash)
        case .requestCode:
            return AccessRequestFields(
                identity: identity, teamName: fields.teamName, declaredName: fields.declaredName, code: RequestCode("ABC-DEF")!,
                activationHash: fields.activationHash)
        case .clientCode:
            return AccessRequestFields(
                identity: ClientIdentity(
                    code: .signed(team: TeamIdentifier("EVILTEAM00"), identifier: SigningIdentifier("com.anthropic.claude-code")), kind: identity.kind,
                    displayName: identity.displayName, iconPath: identity.iconPath),
                teamName: fields.teamName, declaredName: fields.declaredName, code: fields.code, activationHash: fields.activationHash)
        case .teamName:
            return AccessRequestFields(
                identity: identity, teamName: "Someone Else", declaredName: fields.declaredName, code: fields.code, activationHash: fields.activationHash)
        case .activation:
            return AccessRequestFields(
                identity: identity, teamName: fields.teamName, declaredName: fields.declaredName, code: fields.code,
                activationHash: Array(repeating: 1, count: 32))
        case .hostKind:
            return AccessRequestFields(
                identity: ClientIdentity(code: identity.code, kind: .application, displayName: identity.displayName, iconPath: identity.iconPath),
                teamName: fields.teamName, declaredName: fields.declaredName, code: fields.code, activationHash: fields.activationHash)
        }
    }

    /// AA-T29 `requestRowsAuthenticateWhatTheSheetShows`: a genuine row verifies for both accounts; a row with any
    /// measured field edited after its MACs were written, or with no MAC, is damaged and cannot be approved.
    @Test(arguments: RequestEdit.allCases)
    func requestRowsAuthenticateWhatTheSheetShows(edit: RequestEdit) async throws {
        // Arrange
        let sealing = TestSealing(accounts: [GrantWorld.alice, GrantWorld.bob])
        let keys = Self.keys(sealing)
        let macs = Self.fields.macs(under: keys)
        let rows = [
            StoredAccessRequest(fields: Self.fields, macs: macs), StoredAccessRequest(fields: Self.edited(edit), macs: macs),
            StoredAccessRequest(fields: Self.fields, macs: [:]),
        ]

        // Act
        let listing = AccessRequestReader.listing(of: rows, accounts: keys)

        // Assert
        guard case .verified(let genuine) = listing[0] else {
            Issue.record("the genuine row did not verify")
            return
        }
        #expect(genuine.verifiedAccounts == [GrantWorld.alice, GrantWorld.bob])
        #expect(genuine.identity.key == GrantWorld.claude.key)
        #expect(listing[1] == .damaged(Self.edited(edit).identity.key))
        #expect(listing[2] == .damaged(GrantWorld.claude.key))
    }

    /// The app's activation check (4.4 step 4): only a URL carrying the token whose SHA-256 is the verified row's opens
    /// the approval sheet; another token, no token, an unknown code and a damaged row only select the request.
    @Test func requestURLOpensTheSheetOnlyWithItsCurrentToken() throws {
        // Arrange
        let sealing = TestSealing(accounts: [GrantWorld.alice])
        let keys = Self.keys(sealing, [GrantWorld.alice])
        let token = try ActivationToken(bytes: Array(repeating: 5, count: 16))
        let other = try ActivationToken(bytes: Array(repeating: 6, count: 16))
        let fields = AccessRequestFields(
            identity: GrantWorld.claude, teamName: nil, declaredName: nil, code: Self.fields.code, activationHash: token.hash)
        let damaged = AccessRequestFields(
            identity: GrantWorld.script, teamName: nil, declaredName: nil, code: RequestCode("ZZZ-222")!, activationHash: token.hash)
        let listing = AccessRequestReader.listing(
            of: [StoredAccessRequest(fields: fields, macs: fields.macs(under: keys)), StoredAccessRequest(fields: damaged, macs: [:])], accounts: keys)

        // Act
        let current = AccessRequestReader.activation(of: fields.code, token: token, in: listing)
        let wrong = AccessRequestReader.activation(of: fields.code, token: other, in: listing)
        let none = AccessRequestReader.activation(of: fields.code, token: nil, in: listing)
        let unknown = AccessRequestReader.activation(of: RequestCode("MMM-333")!, token: token, in: listing)
        let ofDamaged = AccessRequestReader.activation(of: damaged.code, token: token, in: listing)

        // Assert
        guard case .verified(let request) = listing[0] else {
            Issue.record("the genuine row did not verify")
            return
        }
        #expect(current == .approvalSheet(request))
        #expect(wrong == .selectRequest(fields.code))
        #expect(none == .selectRequest(fields.code))
        #expect(unknown == .selectRequest(RequestCode("MMM-333")!))
        #expect(ofDamaged == .selectRequest(damaged.code))
    }

    /// Adding an account (4.3): a row planted while no account existed and a row whose only MAC is broken are deleted,
    /// a row measured in this process is rewritten from memory and signed for every account, and a row that verified
    /// under an earlier account is signed for the new one too.
    @Test func addingAnAccountSignsOnlyMeasuredOrVerifiedRows() async throws {
        // Arrange
        let sealing = TestSealing(accounts: [GrantWorld.alice, GrantWorld.bob])
        let previous = Self.keys(sealing, [GrantWorld.alice])
        let all = Self.keys(sealing)
        let planted = AccessRequestFields(
            identity: GrantWorld.script, teamName: nil, declaredName: "x", code: RequestCode("ZZZ-222")!, activationHash: Array(repeating: 2, count: 32))
        let broken = AccessRequestFields(
            identity: ClientIdentity(code: .platform(identifier: SigningIdentifier("com.apple.python3")), kind: .interpreter, displayName: "python3", iconPath: nil),
            teamName: nil, declaredName: nil, code: RequestCode("PYT-333")!, activationHash: Array(repeating: 3, count: 32))
        let measuredOnDisk = Self.edited(.displayName)
        let verified = AccessRequestFields(
            identity: ClientIdentity(code: .platform(identifier: SigningIdentifier("com.apple.osascript")), kind: .interpreter, displayName: "osascript", iconPath: nil),
            teamName: nil, declaredName: nil, code: RequestCode("QSA-444")!, activationHash: Array(repeating: 4, count: 32))
        let rows = [
            StoredAccessRequest(fields: planted, macs: [:]),
            StoredAccessRequest(fields: broken, macs: [GrantWorld.alice: try AccessMAC(bytes: Array(repeating: 0, count: 32))]),
            StoredAccessRequest(fields: measuredOnDisk, macs: [:]),
            StoredAccessRequest(fields: verified, macs: verified.macs(under: previous)),
        ]

        // Act
        let kept = AccessRequestReader.resigned(rows, measured: [Self.fields.identity.key: Self.fields], previous: previous, accounts: all)
        let listing = AccessRequestReader.listing(of: kept, accounts: all)

        // Assert
        #expect(kept.map(\.fields) == [Self.fields, verified])
        #expect(listing.allSatisfy { entry in
            if case .verified(let request) = entry { return request.verifiedAccounts == [GrantWorld.alice, GrantWorld.bob] }
            return false
        })
    }

    /// The rows are kept with their MACs across a reopen, refreshed rows move to the front, and past 64 the least
    /// recently seen row is evicted first (AA-T12's request bound).
    @Test func requestRowsAreCappedLeastRecentlySeenFirst() async throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "requests"))
        let store = try await AgentStatusStore.open(paths, profile: .host)
        let sealing = TestSealing(accounts: [GrantWorld.alice])
        let keys = Self.keys(sealing, [GrantWorld.alice])
        let rows = (0..<AgentStatusStore.maximumAccessRequests).map { number in
            AccessRequestFields(
                identity: ClientIdentity(
                    code: .unstable(cdhash: CodeDirectoryHash(bytes: [UInt8(number)] + Array(repeating: 0, count: 19)), path: ExecutablePath("/bin/t\(number)")),
                    kind: .program, displayName: "t\(number)", iconPath: nil),
                teamName: nil, declaredName: nil, code: RequestCode.random(), activationHash: Array(repeating: 1, count: 32))
        }
        for row in rows {
            try await store.recordAccessRequest(row, macs: row.macs(under: keys))
        }

        // Act
        let touched = try await store.touchAccessRequest(rows[0].identity.key)
        try await store.recordAccessRequest(Self.fields, macs: Self.fields.macs(under: keys))
        let stored = try await AgentStatusStore.open(paths, profile: .host).accessRequests()

        // Assert
        #expect(touched)
        #expect(stored.count == AgentStatusStore.maximumAccessRequests)
        #expect(stored.first?.fields == Self.fields)
        #expect(stored.contains { $0.fields == rows[0] })
        #expect(!stored.contains { $0.fields == rows[1] })
        #expect(AccessRequestReader.listing(of: stored, accounts: keys).allSatisfy { if case .verified = $0 { true } else { false } })
    }

    /// A request code is three alphabet characters, a hyphen and three more; anything else is refused.
    @Test func requestCodesHaveTheirFormOnly() {
        // Arrange
        let texts = ["K7Q-42F", "K7Q42F", "K7QA42F", "K7Q-42O", "k7q-42f", "K7Q-42FF"]

        // Act
        let codes = texts.map(RequestCode.init)
        let random = (0..<50).map { _ in RequestCode.random() }

        // Assert
        #expect(codes.map { $0 != nil } == [true, false, false, false, false, false])
        #expect(random.allSatisfy { RequestCode($0.text) != nil })
    }
}

/// One measured field an adversary edits.
enum RequestEdit: CaseIterable, Sendable {
    /// The display name.
    case displayName
    /// The declared name.
    case declaredName
    /// The icon path.
    case iconPath
    /// The request code.
    case requestCode
    /// The client code.
    case clientCode
    /// The signer's team name.
    case teamName
    /// The activation token's hash.
    case activation
    /// The host kind the sheet's title draws on.
    case hostKind
}
