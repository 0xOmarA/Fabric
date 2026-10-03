import FabricAPI
import FabricAccount
import FabricCore
import FabricStore
import Foundation
import Synchronization
import Testing

/// `CredentialStore` as the transport's `CredentialSource` (EI 1.10, backbone 5.1): tokens by generation from
/// the sealed `credentials` row, refreshes only by the owner, and the generation stream.
@Suite(.serialized)
struct CredentialStoreTests {
    /// A 401 for a generation that was already replaced is answered with the newer generation and no refresh;
    /// a 401 for the current generation goes to the owner's refresher in an owning process, and in a
    /// non-owning process asks the owner and waits; the generation stream announces the replacement.
    @Test func rejectedTokenIsRetriedRefreshedOrHandedToTheOwnerByGeneration() async throws {
        // Arrange
        let fixture = try await CustodyFixture.make()
        _ = await fixture.custody.check(fixture.account, deadline: .launch)
        let writer = try await fixture.writer()
        try await CustodyFixture.storeCredentials(writer, token: "syt_first", generation: 1)
        let registry = try await fixture.activeRegistry(as: .agent)
        let refresher = CountingRefresher()
        let requests = CountingRequests()
        let owner = CredentialStore(registry: registry)
        let reader = CredentialStore(registry: registry)
        await owner.attach(fixture.account, readers: try fixture.readers(), route: .owner(refresher))
        await reader.attach(fixture.account, readers: try fixture.readers(), route: .nonOwner(requests))
        var generations = reader.generationChanges(fixture.account).makeAsyncIterator()
        let first = await generations.next()

        // Act
        let ownerRecovery = await owner.tokenRejected(
            TokenRejection(account: fixture.account, generation: try CredentialGeneration(1), softLogout: .hard))
        let readerRecovery = await reader.tokenRejected(
            TokenRejection(account: fixture.account, generation: try CredentialGeneration(1), softLogout: .hard))
        try await CustodyFixture.storeCredentials(writer, token: "syt_second", generation: 2)
        await reader.credentialsMayHaveChanged(fixture.account)
        let second = await generations.next()
        let staleRecovery = await reader.tokenRejected(
            TokenRejection(account: fixture.account, generation: try CredentialGeneration(1), softLogout: .hard))
        let current = await reader.current(for: fixture.account)
        await writer.release()

        // Assert
        try #expect(first == CredentialGeneration(1))
        #expect(ownerRecovery == .retry(with: try CredentialGeneration(7)))
        #expect(refresher.calls == 1)
        #expect(readerRecovery == .waitForOwner)
        #expect(requests.calls == 1)
        try #expect(second == CredentialGeneration(2))
        #expect(staleRecovery == .retry(with: try CredentialGeneration(2)))
        #expect(refresher.calls == 1)
        #expect(requests.calls == 1)
        guard case .token(let token, let generation) = current else {
            Issue.record("expected the second token, got \(current)")
            return
        }
        #expect(token.revealForAuthorizationHeader() == "syt_second")
        try #expect(generation == CredentialGeneration(2))
    }

    /// The registry stage decides whether a token may be attached at all: soft logged out, retired and
    /// logging-out accounts read as `notSignedIn` with their reason, and a rejection maps to the matching
    /// recovery (`softLoggedOut`, `deviceRevoked`) without any refresh.
    @Test func signedOutStagesNeverAttachATokenOrRefresh() async throws {
        // Arrange
        let fixture = try await CustodyFixture.make()
        _ = await fixture.custody.check(fixture.account, deadline: .launch)
        let writer = try await fixture.writer()
        try await CustodyFixture.storeCredentials(writer, token: "syt_kept", generation: 4)
        await writer.release()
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
