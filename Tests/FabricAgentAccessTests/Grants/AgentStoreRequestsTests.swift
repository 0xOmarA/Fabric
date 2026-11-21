import FabricAccount
import FabricAgentAccess
import FabricCore
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Synchronization
import Testing

/// The production request sink over `agent.sqlite` (agent access 4.3, 4.4 step 2): a request row is MAC'd under every
/// account registered now; the fields this process measured are kept for at most 64 clients, least recently recorded or
/// refreshed dropped first, as the store drops rows; and when an account is added, a row is signed anew for every account only when this process measured
/// it (rewritten from memory, never from the file) or it verifies under the earlier accounts, and every other row is
/// deleted.
@Suite(.scratchDirectory)
struct AgentStoreRequestsTests {
    /// Alice's first account.
    private static let alice = AccessWorld.aliceKey
    /// Alice's work account, added later.
    private static let work = AccessWorld.aliceWorkKey

    /// A request of the signed client `name` with `code`, shown as `displayName`.
    private static func fields(_ name: String, code: String = "K7Q-42F", displayName: String? = nil) -> AccessRequestFields {
        AccessRequestFields(
            identity: ClientIdentity(
                code: .signed(team: TeamIdentifier("TESTTEAM01"), identifier: SigningIdentifier("app.fabric.test.\(name)")), kind: .commandLineAgent,
                displayName: displayName ?? name, iconPath: nil),
            teamName: nil, declaredName: nil, code: RequestCode(code)!, activationHash: Array(repeating: 9, count: 32))
    }

    /// The keyrings of `accounts`, each with its own key.
    private static func keys(_ accounts: [AccountKey]) -> [AccessKeyring] {
        accounts.map { AccessKeyring(account: $0, source: AccountBoundSealing()) }
    }

    /// A fresh `agent.sqlite` and a sink over it whose registered accounts are `accounts` until the test changes them.
    private static func world(_ name: String, accounts: [AccountKey]) async throws -> RequestsWorld {
        let store = try await AgentStatusStore.open(FabricPaths(root: try TestScratch.newFolder(named: name)), profile: .host)
        let registered = RegisteredAccounts(accounts)
        let sink = AgentStoreRequests(store: store, accounts: { Self.keys(registered.accounts) })
        return RequestsWorld(store: store, sink: sink, registered: registered)
    }

    /// A recorded row carries one MAC per registered account, and each verifies under its own account only.
    @Test func requestRowsAreSignedUnderEveryRegisteredAccount() async throws {
        // Arrange
        let world = try await Self.world("signed", accounts: [Self.alice, Self.work])
        let fields = Self.fields("claude")

        // Act
        await world.sink.record(fields)
        let rows = try await world.store.accessRequests()

        // Assert
        #expect(rows.map(\.fields) == [fields])
        #expect(rows.first.map { Set($0.macs.keys) } == [Self.alice, Self.work])
        #expect(rows.first?.verifiedAccounts(among: Self.keys([Self.alice, Self.work])) == [Self.alice, Self.work])
        #expect(rows.first?.verifiedAccounts(among: Self.keys([AccessWorld.bobKey])) == [])
    }

    /// The measured fields are capped at 64 clients: after 65 distinct requests 64 are kept and, an account added with
    /// no earlier account, only those 64 clients' rows survive, the first recorded one deleted with the store's own
    /// oldest row.
    @Test func measuredFieldsAreCappedAtTheRequestBound() async throws {
        // Arrange
        let world = try await Self.world("capped", accounts: [])
        for index in 0...AccessLimits.accessRequests {
            await world.sink.record(Self.fields("client\(index)"))
        }
        world.registered.set([Self.alice])

        // Act
        let measuredCount = await world.sink.measuredCount
        try await world.sink.accountsChanged(previous: [])
        let rows = try await world.store.accessRequests()

        // Assert
        #expect(measuredCount == AccessLimits.accessRequests)
        #expect(rows.count == AccessLimits.accessRequests)
        #expect(!rows.contains { $0.fields.identity.displayName == "client0" })
        #expect(rows.allSatisfy { $0.verifiedAccounts(among: Self.keys([Self.alice])) == [Self.alice] })
    }

    /// A refresh moves a client's measured fields to the end as it moves the store's row: with 64 clients recorded and
    /// the first refreshed, a 65th drops the second from memory as the store drops its row, so an account added with no
    /// earlier account signs all 64 rows, the refreshed client's among them.
    @Test func refreshedRequestKeepsItsMeasuredFieldsPastTheBound() async throws {
        // Arrange
        let world = try await Self.world("refreshed", accounts: [])
        for index in 0..<AccessLimits.accessRequests {
            await world.sink.record(Self.fields("client\(index)"))
        }
        await world.sink.touch(Self.fields("client0").identity.key)
        await world.sink.record(Self.fields("client\(AccessLimits.accessRequests)"))
        world.registered.set([Self.alice])

        // Act
        let measuredCount = await world.sink.measuredCount
        try await world.sink.accountsChanged(previous: [])
        let rows = try await world.store.accessRequests()

        // Assert
        let names = Set(rows.map(\.fields.identity.displayName))
        #expect(measuredCount == AccessLimits.accessRequests)
        #expect(names.contains("client0"))
        #expect(names.contains("client\(AccessLimits.accessRequests)"))
        #expect(!names.contains("client1"))
        #expect(rows.count == AccessLimits.accessRequests)
        #expect(rows.allSatisfy { $0.verifiedAccounts(among: Self.keys([Self.alice])) == [Self.alice] })
    }

    /// A first request recorded while an account change loads signing keys remains available for approval.
    @Test func requestRecordedWhileSigningKeysLoadRemainsVerifiable() async throws {
        // Arrange
        let store = try await AgentStatusStore.open(FabricPaths(root: try TestScratch.newFolder(named: "resign-race")), profile: .host)
        let current = Self.keys([Self.alice])
        let loading = TrackedStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let released = TrackedStream<Void>.makeStream()
        let holdFirstLookup = Mutex(true)
        let sink = AgentStoreRequests(store: store) {
            let shouldHold = holdFirstLookup.withLock { hold in
                defer { hold = false }
                return hold
            }
            if shouldHold {
                loading.continuation.yield(())
                var release = released.stream.makeAsyncIterator()
                _ = await release.next()
            }
            return current
        }
        let fields = Self.fields("pending-request")

        // Act
        async let changed: Void = sink.accountsChanged(previous: [])
        var lookup = loading.stream.makeAsyncIterator()
        _ = await lookup.next()
        let recorded = await sink.record(fields)
        released.continuation.finish()
        try await changed
        let rows = try await store.accessRequests()

        // Assert
        #expect(recorded)
        #expect(rows.map(\.fields) == [fields])
        #expect(rows.first?.verifiedAccounts(among: current) == [Self.alice])
    }

    /// Adding an account (4.3): a row measured here is rewritten from memory although the file was edited, a row an
    /// earlier process wrote that verifies under the earlier account is kept, and each is signed for both accounts; a
    /// row from a time with no account (no MAC) and a row whose MAC does not verify are deleted.
    @Test func addingAnAccountSignsOnlyMeasuredOrVerifiedRows() async throws {
        // Arrange
        let world = try await Self.world("added", accounts: [Self.alice])
        let measured = Self.fields("claude")
        let edited = Self.fields("claude", displayName: "Claude Code (edited)")
        let earlier = Self.fields("earlier", code: "QSA-444")
        let planted = Self.fields("planted", code: "ZZZ-222")
        let broken = Self.fields("broken", code: "PYT-333")
        await world.sink.record(measured)
        try await world.store.recordAccessRequest(edited, macs: [:])
        try await world.store.recordAccessRequest(earlier, macs: earlier.macs(under: Self.keys([Self.alice])))
        try await world.store.recordAccessRequest(planted, macs: [:])
        try await world.store.recordAccessRequest(broken, macs: planted.macs(under: Self.keys([Self.alice])))
        world.registered.set([Self.alice, Self.work])

        // Act
        try await world.sink.accountsChanged(previous: Self.keys([Self.alice]))
        let rows = try await world.store.accessRequests()

        // Assert
        #expect(Set(rows.map(\.fields)) == [measured, earlier])
        #expect(rows.allSatisfy { $0.verifiedAccounts(among: Self.keys([Self.alice, Self.work])) == [Self.alice, Self.work] })
    }
}

/// A sealing source with a key of each account's own: a MAC under one account never verifies under another.
private struct AccountBoundSealing: AccountSealingSource {
    /// The key of `account`.
    func sealing(for account: AccountKey) -> any SealingKeyProvider {
        AccountBoundKey(account: account)
    }
}

/// The key of one account, from its key's bytes.
private struct AccountBoundKey: SealingKeyProvider {
    /// The account.
    let account: AccountKey

    /// The account's key.
    func currentSealingKey() -> SealingKeyRead {
        .available(try! SealingKey(SecretBytes(Array(account.rawValue.utf8.prefix(32)))))
    }
}

/// A store, the sink over it and the accounts it treats as registered.
private struct RequestsWorld {
    /// `agent.sqlite`.
    let store: AgentStatusStore
    /// The sink.
    let sink: AgentStoreRequests
    /// The registered accounts.
    let registered: RegisteredAccounts
}

/// The accounts the sink treats as registered, which a test changes to add one.
private final class RegisteredAccounts: Sendable {
    /// The accounts.
    private let current: Mutex<[AccountKey]>

    /// `accounts` registered.
    init(_ accounts: [AccountKey]) {
        current = Mutex(accounts)
    }

    /// The accounts now.
    var accounts: [AccountKey] {
        current.withLock { $0 }
    }

    /// Registers exactly `accounts`.
    func set(_ accounts: [AccountKey]) {
        current.withLock { $0 = accounts }
    }
}
