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
    @Test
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

    /// The same for the followers of every problem (`detailChanges()`, which the window's health banner reads): a
    /// permission read as denied before the account's first report is announced for the account at that report, so a
    /// banner that read the account before the permission was read reads it again and draws the permission's line. Before,
    /// the account's problems already held the denied permission, the first report changed none of them, and the banner
    /// was never told (corpus row 19's render came to rest without the notifications line).
    @Test
    func permissionReadBeforeTheFirstReportIsAnnouncedToProblemFollowers() async throws {
        // Arrange
        let board = HealthBoard()
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let marker = try AccountKey("fedcba9876543210fedcba9876543210")
        let details = board.detailChanges()
        await board.authorizationChanged(.denied)

        // Act
        await board.report(.clear, from: .sync, account: account)
        await board.report(.problem(.syncStalled), from: .sync, account: marker)
        let first = await details.first { _ in true }

        // Assert
        #expect(first == account)
    }

    /// An account whose first report leaves it healthy publishes nothing: subscribers already take an account nothing was
    /// published for as healthy.
    @Test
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
    @Test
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

    /// Every problem of an account is read and announced, not only the one its health shows: a full disk reported while
    /// the denied permission is the shown problem changes no published health, but `problems(of:)` lists both, most
    /// important first, and `detailChanges()` names the account, so the window can draw the full disk's card under the
    /// permission's line (DESIGN.md 3.20.4); the catch-up is read beside the problems.
    @Test
    func problemsHiddenByTheShownOneAreReadAndAnnounced() async throws {
        // Arrange
        let board = HealthBoard()
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let marker = try AccountKey("fedcba9876543210fedcba9876543210")
        await board.authorizationChanged(.denied)
        await board.report(.clear, from: .sync, account: account)
        let changes = board.changes()
        let details = board.detailChanges()

        // Act
        await board.report(.problem(.storageUnavailable(.full)), from: .ownership, account: account)
        await board.forget(marker)
        let published = await changes.first { _ in true }
        let announced = await details.first { _ in true }
        await board.reportCatchUp(.catchingUp(.slowLink), account: account)
        let problems = await board.problems(of: account)
        let catchUp = await board.catchUp(of: account)
        let health = await board.health(of: account)

        // Assert
        #expect(published?.account == marker)
        #expect(announced == account)
        #expect(problems == [.notificationsNotAuthorized(.denied), .storageUnavailable(.full)])
        #expect(catchUp == .slowLink)
        #expect(health == .degraded(.notificationsNotAuthorized(.denied)))
    }
}
