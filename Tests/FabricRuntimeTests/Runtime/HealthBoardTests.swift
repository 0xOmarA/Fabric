import FabricCore
import FabricNotify
import FabricRuntime
import Testing

/// The health board's publication (PN 1.10, 1.8.1): every account's health reaches the subscribers (the host's events,
/// the app's banner, `agent.sqlite`) once a source reports on it, whatever the shared permission was read as before.
struct HealthBoardTests {
    /// A process that reads the permission as denied before it owns any account (an app started while the permission
    /// is denied, then acquiring) publishes `notificationsNotAuthorized` for the account at its first report: before,
    /// the account's computed health was already degraded by the permission, so the first report changed nothing and
    /// the problem was never published (PN-S13).
    @Test(.timeLimit(.minutes(1)))
    func permissionReadBeforeTheFirstReportIsPublishedForTheAccount() async throws {
        // Arrange
        let board = HealthBoard()
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let marker = try AccountKey("fedcba9876543210fedcba9876543210")
        let changes = board.changes()
        await board.authorizationChanged(.denied)

        // Act
        await board.report(.clear, from: .sync, account: account)
        await board.forget(marker)
        let first = await changes.first { _ in true }

        // Assert
        #expect(first?.account == account)
        #expect(first?.health == .degraded(.notificationsNotAuthorized(.denied)))
    }

    /// An account whose first report leaves it healthy publishes nothing: subscribers already take an account nothing was
    /// published for as healthy.
    @Test(.timeLimit(.minutes(1)))
    func firstReportOfAHealthyAccountPublishesNothing() async throws {
        // Arrange
        let board = HealthBoard()
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let marker = try AccountKey("fedcba9876543210fedcba9876543210")
        let changes = board.changes()
        await board.authorizationChanged(.authorized)

        // Act
        await board.report(.clear, from: .sync, account: account)
        await board.forget(marker)
        let first = await changes.first { _ in true }

        // Assert
        #expect(first?.account == marker)
        #expect(first?.health == .healthy)
    }

    /// A follower that starts after a problem was reported (the host's reporter or the agent's `agent.sqlite` writer,
    /// which start beside a runtime that may report first) is handed that problem as current, and the next change
    /// only once: subscribing to `changes()` after the report would never deliver it, since the board publishes a
    /// change once (PN-S42: an app that showed a retired account's `storeIntegrity` before its reporter subscribed
    /// never reported it).
    @Test(.timeLimit(.minutes(1)))
    func followerStartedAfterAReportIsHandedItAsCurrent() async throws {
        // Arrange
        let board = HealthBoard()
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let healthy = try AccountKey("abcdefabcdefabcdefabcdefabcdefab")
        let marker = try AccountKey("fedcba9876543210fedcba9876543210")
        await board.authorizationChanged(.authorized)
        await board.report(.problem(.syncStalled), from: .sync, account: account)
        await board.report(.clear, from: .sync, account: healthy)

        // Act
        let following = await board.follow()
        await board.forget(marker)
        let next = await following.changes.first { _ in true }

        // Assert
        #expect(following.current.map(\.account) == [account])
        #expect(following.current.map(\.health) == [.degraded(.syncStalled)])
        #expect(next?.account == marker)
    }
}
