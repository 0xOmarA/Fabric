import FabricAPI
import FabricAccount
import FabricCore
import FabricStore
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// `CredentialStore` as the transport's `CredentialSource` (EI 1.10, backbone 5.1): tokens by generation from
/// the sealed `credentials` row, refreshes only by the owner, and the generation stream.
@Suite(.serialized, .scratchDirectory)
struct CredentialStoreTests {
    /// A 401 for a generation that was already replaced is answered with the newer generation and no refresh; a 401
    /// for the current generation goes to the owner's refresher in an owning process, and in a non-owning process asks
    /// the owner and waits; the generation stream replays nothing and stays quiet on a re-read of the unchanged
    /// generation, so its first element is the replacement. The custody check runs on the fixture's Keychain clock,
    /// which never moves, so it always publishes the key before the readers open.
    @Test func aRejectionIsRetriedWithTheNewerGenerationRefreshedByTheOwnerOrHandedToTheOwnerElsewhere() async throws {
        // Arrange
        let open = try await CustodyFixture.writing(credentials: StoredToken(token: "syt_first", generation: 1))
        let fixture = open.fixture
        let writer = open.writer
        guard case .usable = await fixture.custody.check(fixture.account, deadline: .launch) else {
            Issue.record("the fixture store is not usable")
            return
        }
        let registry = try await fixture.activeRegistry(as: .agent)
        let refresher = CountingRefresher()
        let requests = CountingRequests()
        let owner = CredentialStore(registry: registry)
        let reader = CredentialStore(registry: registry)
        await owner.attach(fixture.account, readers: try fixture.readers(), route: .owner(refresher))
        await reader.attach(fixture.account, readers: try fixture.readers(), route: .nonOwner(requests))
        var generations = reader.generationChanges(fixture.account).makeAsyncIterator()

        // Act
        let ownerRecovery = await owner.tokenRejected(
            TokenRejection(account: fixture.account, generation: try CredentialGeneration(1), softLogout: .hard))
        let readerRecovery = await reader.tokenRejected(
            TokenRejection(account: fixture.account, generation: try CredentialGeneration(1), softLogout: .hard))
        let callsAfterTheCurrentRejections = [refresher.calls, requests.calls]
        await reader.credentialsMayHaveChanged(fixture.account)
        try await CustodyFixture.storeCredentials(writer, token: "syt_second", generation: 2)
        await reader.credentialsMayHaveChanged(fixture.account)
        let first = await generations.next()
        let staleRecovery = await reader.tokenRejected(
            TokenRejection(account: fixture.account, generation: try CredentialGeneration(1), softLogout: .hard))
        let current = await reader.current(for: fixture.account)
        await writer.release()

        // Assert
        try #expect(first == CredentialGeneration(2))
        #expect(ownerRecovery == .retry(with: try CredentialGeneration(7)))
        #expect(readerRecovery == .waitForOwner)
        #expect(callsAfterTheCurrentRejections == [1, 1])
        #expect(staleRecovery == .retry(with: try CredentialGeneration(2)))
        #expect(refresher.calls == 1)
        #expect(requests.calls == 1)
        guard case .token(let token, let generation, _) = current else {
            Issue.record("expected the second token, got \(current)")
            return
        }
        #expect(token.revealForAuthorizationHeader() == "syt_second")
        try #expect(generation == CredentialGeneration(2))
    }

    /// A process that attached nothing reads `unavailable` until `attachForReads` attaches the store for reads, and
    /// then reads the token; over an owner's attachment, `attachForReads` keeps the owner's route, so the owner's
    /// refresher still answers a rejection of the current generation.
    @Test func attachingForReadsReadsTheTokenAndKeepsAnOwnersRoute() async throws {
        // Arrange
        let open = try await CustodyFixture.writing(credentials: StoredToken(token: "syt_first", generation: 1))
        let fixture = open.fixture
        let writer = open.writer
        guard case .usable = await fixture.custody.check(fixture.account, deadline: .launch) else {
            Issue.record("the fixture store is not usable")
            return
        }
        let registry = try await fixture.activeRegistry(as: .agent)
        let refresher = CountingRefresher()
        let requests = CountingRequests()
        let reader = CredentialStore(registry: registry)
        let owner = CredentialStore(registry: registry)
        await owner.attach(fixture.account, readers: try fixture.readers(), route: .owner(refresher))

        // Act
        let before = await reader.current(for: fixture.account)
        await reader.attachForReads(fixture.account, readers: try fixture.readers(), route: .nonOwner(requests))
        let after = await reader.current(for: fixture.account)
        await owner.attachForReads(fixture.account, readers: try fixture.readers(), route: .nonOwner(requests))
        let ownerRecovery = await owner.tokenRejected(
            TokenRejection(account: fixture.account, generation: try CredentialGeneration(1), softLogout: .hard))
        await writer.release()

        // Assert
        guard case .unavailable = before else {
            Issue.record("expected no credentials before the attachment, got \(before)")
            return
        }
        guard case .token(let token, _, _) = after else {
            Issue.record("expected the token after the attachment, got \(after)")
            return
        }
        #expect(token.revealForAuthorizationHeader() == "syt_first")
        #expect(ownerRecovery == .retry(with: try CredentialGeneration(7)))
        #expect(refresher.calls == 1)
        #expect(requests.calls == 0)
    }

    /// A non-owner's rejected token waits for the owner's refresh (agent access 6.2), which a directory read whose
    /// deadline passes reads to answer `waiting_for_owner`: nothing waits before a rejection, nor after one the owner's
    /// own refresher answered; after the non-owner's rejection of its current generation it waits, and a re-read that
    /// finds the same generation keeps it waiting, until the owner stores a newer generation.
    @Test func aNonOwnersRejectionAwaitsTheOwnersRefreshUntilANewerGenerationIsStored() async throws {
        // Arrange
        let open = try await CustodyFixture.writing(credentials: StoredToken(token: "syt_first", generation: 1))
        let fixture = open.fixture
        let writer = open.writer
        guard case .usable = await fixture.custody.check(fixture.account, deadline: .launch) else {
            Issue.record("the fixture store is not usable")
            return
        }
        let registry = try await fixture.activeRegistry(as: .agent)
        let owner = CredentialStore(registry: registry)
        let reader = CredentialStore(registry: registry)
        await owner.attach(fixture.account, readers: try fixture.readers(), route: .owner(CountingRefresher()))
        await reader.attachForReads(fixture.account, readers: try fixture.readers(), route: .nonOwner(CountingRequests()))
        let first = TokenRejection(account: fixture.account, generation: try CredentialGeneration(1), softLogout: .hard)

        // Act
        let beforeTheRejection = await reader.awaitsOwnerRefresh(of: fixture.account)
        _ = await owner.tokenRejected(first)
        let afterTheOwnersRefresh = await owner.awaitsOwnerRefresh(of: fixture.account)
        let recovery = await reader.tokenRejected(first)
        let afterTheRejection = await reader.awaitsOwnerRefresh(of: fixture.account)
        let afterAReread = await reader.awaitsOwnerRefresh(of: fixture.account)
        try await CustodyFixture.storeCredentials(writer, token: "syt_second", generation: 2)
        let afterTheNewerGeneration = await reader.awaitsOwnerRefresh(of: fixture.account)
        await writer.release()

        // Assert
        #expect(!beforeTheRejection)
        #expect(!afterTheOwnersRefresh)
        #expect(recovery == .waitForOwner)
        #expect(afterTheRejection)
        #expect(afterAReread)
        #expect(!afterTheNewerGeneration)
    }

    /// A locked keychain makes the token unreadable without changing its generation: re-reads while locked
    /// announce nothing, and when the custody check publishes the key again the unchanged generation is
    /// announced exactly once (the next element is the following commit's generation), so a request waiting
    /// through `unavailable` resumes on unlock and never spins while the keychain stays locked.
    @Test func unlockAnnouncesTheUnchangedGenerationOnceAndLockedRereadsStayQuiet() async throws {
        // Arrange
        let open = try await CustodyFixture.writing(credentials: StoredToken(token: "syt_locked", generation: 3))
        let fixture = open.fixture
        let writer = open.writer
        _ = await fixture.custody.check(fixture.account, deadline: .launch)
        let registry = try await fixture.activeRegistry(as: .agent)
        let credentials = CredentialStore(registry: registry)
        await credentials.attach(fixture.account, readers: try fixture.readers(), route: .owner(CountingRefresher()))
        let sealingKey = fixture.custodian.sealingKey(for: fixture.account)
        var generations = credentials.generationChanges(fixture.account).makeAsyncIterator()
        let unlockSignal = credentials.generationChanges(fixture.account)

        // Act
        fixture.keychain.failEveryCall(with: .interactionNotAllowed)
        _ = await fixture.custody.check(fixture.account, deadline: .launch)
        let lockedRead = await credentials.current(for: fixture.account)
        await credentials.credentialsMayHaveChanged(fixture.account)
        let signalled = try await whileFollowing(credentials, account: fixture.account, sealingKey: sealingKey) {
            fixture.keychain.answerNormally()
            _ = await fixture.custody.check(fixture.account, deadline: .launch)
            var unlock = unlockSignal.makeAsyncIterator()
            return await unlock.next()
        }
        await credentials.credentialsMayHaveChanged(fixture.account)
        try await CustodyFixture.storeCredentials(writer, token: "syt_after", generation: 4)
        await credentials.credentialsMayHaveChanged(fixture.account)
        let announced = await generations.next()
        let next = await generations.next()
        let unlockedRead = await credentials.current(for: fixture.account)
        await writer.release()

        // Assert
        guard case .unavailable(.interactionRequired) = lockedRead else {
            Issue.record("expected the locked read to be unavailable, got \(lockedRead)")
            return
        }
        try #expect(signalled == CredentialGeneration(3))
        try #expect(announced == CredentialGeneration(3))
        try #expect(next == CredentialGeneration(4))
        guard case .token(let token, let generation, _) = unlockedRead else {
            Issue.record("expected the token after the unlock, got \(unlockedRead)")
            return
        }
        #expect(token.revealForAuthorizationHeader() == "syt_after")
        try #expect(generation == CredentialGeneration(4))
    }

    /// The registry stage decides whether a token may be attached at all: soft logged out, retired and
    /// logging-out accounts read as `notSignedIn` with their reason, and a rejection maps to the matching
    /// recovery (`softLoggedOut`, `deviceRevoked`) without any refresh.
    @Test func signedOutStagesNeverAttachATokenOrRefresh() async throws {
        // Arrange
        let fixture = try await CustodyFixture.make(credentials: StoredToken(token: "syt_kept", generation: 4))
        _ = await fixture.custody.check(fixture.account, deadline: .launch)
        let registry = try await fixture.activeRegistry(as: .app)
        let refresher = CountingRefresher()
        let credentials = CredentialStore(registry: registry)
        await credentials.attach(fixture.account, readers: try fixture.readers(), route: .owner(refresher))
        let rejection = TokenRejection(account: fixture.account, generation: try CredentialGeneration(4), softLogout: .soft)

        // Act
        let active = try await fixture.registryRow(registry)
        _ = try await registry.transition(fixture.account, from: active.sequence, to: .softLoggedOut(.serverRequested))
        let softRead = await credentials.current(for: fixture.account)
        let softRecovery = await credentials.tokenRejected(rejection)
        let soft = try await fixture.registryRow(registry)
        _ = try await registry.transition(fixture.account, from: soft.sequence, to: .retired(.deviceRevoked(.hardLogout)))
        let retiredRead = await credentials.current(for: fixture.account)
        let retiredRecovery = await credentials.tokenRejected(rejection)

        // Assert
        guard case .notSignedIn(.softLoggedOut) = softRead, case .notSignedIn(.retired) = retiredRead else {
            Issue.record("expected notSignedIn, got \(softRead) and \(retiredRead)")
            return
        }
        #expect(softRecovery == .softLoggedOut)
        #expect(retiredRecovery == .deviceRevoked)
        #expect(refresher.calls == 0)
    }

    /// A credentials row the store cannot decode reads as the store's own unavailability with its backbone
    /// 5.2 class (`localFault` for an unreadable row), never as a keychain status with a made-up OS code and
    /// never as signed out.
    @Test func undecodableCredentialsRowReadsAsStoreFailureNotAsOSStatus() async throws {
        // Arrange
        let fixture = try await CustodyFixture.make(credentials: StoredToken(token: "syt_damaged", generation: -1))
        _ = await fixture.custody.check(fixture.account, deadline: .launch)
        let registry = try await fixture.activeRegistry(as: .agent)
        let credentials = CredentialStore(registry: registry)
        await credentials.attach(fixture.account, readers: try fixture.readers(), route: .owner(CountingRefresher()))

        // Act
        let damagedRead = await credentials.current(for: fixture.account)

        // Assert
        guard case .unavailable(let reason) = damagedRead else {
            Issue.record("expected the damaged row to read unavailable, got \(damagedRead)")
            return
        }
        #expect(reason == .storeFailed(.localFault))
    }
}

/// Runs `body` while `credentials` follows the account's sealing key, then ends the follower.
func whileFollowing<Result: Sendable>(
    _ credentials: CredentialStore, account: AccountKey, sealingKey: AccountSealingKey, body: () async throws -> Result
) async throws -> Result {
    try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask { await credentials.follow(account, sealingKey: sealingKey) }
        defer { group.cancelAll() }
        return try await body()
    }
}

/// An owner refresher that counts its calls and reports a refresh to generation 7.
final class CountingRefresher: CredentialRefreshing {
    /// The calls.
    private let count = Mutex(0)

    /// No calls yet.
    init() {}

    /// The calls so far.
    var calls: Int { count.withLock { $0 } }

    /// Counts and reports generation 7.
    func refresh(after rejection: TokenRejection) async -> CredentialRecovery {
        count.withLock { $0 += 1 }
        guard let refreshed = try? CredentialGeneration(7) else {
            return .waitForOwner
        }
        return .retry(with: refreshed)
    }
}

/// A non-owner's refresh requester that counts its requests.
final class CountingRequests: RefreshRequesting {
    /// The requests.
    private let count = Mutex(0)

    /// No requests yet.
    init() {}

    /// The requests so far.
    var calls: Int { count.withLock { $0 } }

    /// Counts the request.
    func requestRefresh(for account: AccountKey) async {
        count.withLock { $0 += 1 }
    }
}
