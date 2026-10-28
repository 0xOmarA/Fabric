import FabricAPI
import FabricAccount
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricTestScratchTesting
import Testing

/// The composition's one `RestrictionBoard` and the session state it feeds (ES 1.4.5; DESIGN 3.20.5, 3.20.6;
/// CR-W12-72): the board starts from the registry's stored locks and follows the process's restriction reports, a
/// `SessionModel` over the production `RegistrySessionFacts` reads it again at each change, and an account the board
/// has no report of reads the lock the registry stores.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RestrictionBoardTests {
    /// The server's reason.
    static let reason = UserText("Locked by an administrator")

    /// A board started from a stored lock reads it with its reason; a suspension report replaces it, a lift clears it,
    /// and each change, and only a change, names the account on the board's change stream.
    @Test func boardStartsFromStoredLocksAndFollowsTheReports() async throws {
        // Arrange
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let marker = try AccountKey("fedcba9876543210fedcba9876543210")
        let board = RestrictionBoard(stored: [account: AccountLock(reason: Self.reason)])
        let changes = board.changes()
        let atLaunch = board.restriction(of: account)

        // Act
        board.apply(.restricted(account, .suspended, reason: nil))
        let suspended = board.restriction(of: account)
        board.apply(.restricted(account, .suspended, reason: nil))
        board.apply(.lifted(account))
        let lifted = board.restriction(of: account)
        board.apply(.lifted(marker))
        var named: [AccountKey] = []
        for await changed in changes {
            guard changed != marker else {
                break
            }
            named.append(changed)
        }

        // Assert
        #expect(atLaunch == .restricted(.locked, reason: Self.reason))
        #expect(suspended == .restricted(.suspended, reason: nil))
        #expect(lifted == .unrestricted)
        #expect(named == [account, account])
    }

    /// The session of a signed-in account turns `restricted(.locked)` with the server's reason when the board reports
    /// the lock, and offers nothing (no sign-in, since signing in again cannot lift a lock); it is `active` again when
    /// the board reports the lift.
    @Test func sessionFollowsTheBoardAndOffersNoSignInWhileLocked() async throws {
        // Arrange
        let fixture = try await SessionFixture.signedIn()
        let board = RestrictionBoard()
        let process = try fixture.relaunch(restrictions: board)
        await process.attach()
        _ = await process.checkCustody()
        let model = SessionModel(account: fixture.account, facts: process.facts, removal: RegistryRemoval(registry: fixture.registry))
        await Self.settle { model.state == .account(.active) }

        // Act
        board.apply(.restricted(fixture.account, .locked, reason: Self.reason))
        await Self.settle { model.state == .account(.restricted(.locked)) }
        let locked = model.state
        let reason = model.restriction
        let actions = model.actions
        board.apply(.lifted(fixture.account))
        await Self.settle { model.state == .account(.active) }

        // Assert
        #expect(locked == .account(.restricted(.locked)))
        #expect(reason == .restricted(.locked, reason: Self.reason))
        #expect(actions.isEmpty)
        #expect(model.restriction == .unrestricted)
    }

    /// An account the board has no report of reads the lock the registry stores (another process learned it), with its
    /// reason; once this process reports the lift, the board's report wins over the stored lock not yet cleared.
    @Test func lookupReadsTheStoredLockUntilTheBoardReports() async throws {
        // Arrange
        let fixture = try await SessionFixture.signedIn()
        let board = RestrictionBoard()
        let process = try fixture.relaunch(restrictions: board)
        await process.attach()
        _ = await process.checkCustody()
        try await fixture.registry.storeLock(AccountLock(reason: Self.reason), for: fixture.account)

        // Act
        let stored = await process.facts.lookup(fixture.account)
        board.apply(.lifted(fixture.account))
        let reported = await process.facts.lookup(fixture.account)

        // Assert
        #expect(Self.restriction(of: stored) == .restricted(.locked, reason: Self.reason))
        #expect(Self.restriction(of: reported) == .unrestricted)
    }

    /// The restriction of a registered account's lookup.
    static func restriction(of lookup: SessionLookup) -> RestrictionFact? {
        guard case .registered(let facts) = lookup else {
            return nil
        }
        return facts.restriction
    }

    /// Lets the model's listeners run until `done` holds; the runner's no-progress watchdog bounds the wait.
    static func settle(until done: () -> Bool) async {
        while !done(), !Task.isCancelled {
            await Task.yield()
        }
    }
}
