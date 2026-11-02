import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
@testable import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestServer
import FabricWork
import Testing

/// `disableBackup` killed mid-run resumes from its journal alone (EI 1.28: a write never resends its bytes after a
/// restart, it fetches the document again; C73; the A50 repair R196). The first runtime runs inside a crash scope over
/// the account's data root whose `halt` rule kills it in process at one instant: from then on every commit of its tasks
/// fails and the server drops its calls, so nothing it does afterwards reaches the store or the server. A second
/// runtime over the same store and server then finishes the operation.
@Suite(.scratchDirectory)
struct DisableBackupResumeTests {
    /// Killed at `e2ee.afterIdentityStep(1)`: `{"enabled": false}` reached the server but the answer was never recorded.
    /// The restarted runtime fetches the flag again, finds it set and ends the operation: the flag is put exactly once,
    /// the operation succeeds, the local preference is disabled, and no backup version is created, changed or deleted.
    @Test func disableBackupKilledAfterItsWriteResumesWithoutWritingAgain() async throws {
        // Arrange
        let account = try await BackupLaunch.signedIn()
        let flag = RequestPattern(.get, account.accountDataPath("m.key_backup"))
        let put = RequestPattern(.put, account.accountDataPath("m.key_backup"))
        account.server.enqueue(.response(.ok(["enabled": true])), for: flag)
        account.server.answerAlways(flag, with: .response(.ok(["enabled": false])))
        account.server.answerAlways(put, with: .response(.ok([:])))
        let kill = CrashScopeRule(name: "e2ee.afterIdentityStep", match: .index(1), action: .halt)
        let (deaths, death) = AsyncStream.makeStream(of: CrashBoundary.self)

        // Act
        let killed = try await CrashPoints.withRules([kill], world: account.root, onHalt: { Self.record($0, in: death) }) { _ in
            try await Self.startDisabling(account, untilKilled: deaths) { _ in }
        }
        let restarted = try await account.launch()
        let status = try await restarted.ended(killed.operation)
        let reading = try await restarted.reading()
        let puts = account.server.count(matching: put)
        let versionWrites = restarted.versionWriteCount()
        await restarted.quit()

        // Assert
        #expect(killed.boundary?.point.text == "e2ee.afterIdentityStep(1)")
        #expect(puts == 1)
        #expect(status == .ended(.succeeded))
        #expect(reading.state.preference == .disabled)
        #expect(versionWrites == 0)
    }

    /// Killed while the flag's fetch was answered and before anything was put: the commit that would record the answer
    /// kills the runtime. The restarted runtime fetches the flag again, puts `{"enabled": false}` once and reads it back:
    /// the flag is put exactly once over both runs, the operation succeeds and the local preference is disabled.
    @Test func disableBackupKilledBeforeItsWritePutsTheFlagOnceAfterTheRestart() async throws {
        // Arrange
        let account = try await BackupLaunch.signedIn()
        let flag = RequestPattern(.get, account.accountDataPath("m.key_backup"))
        let put = RequestPattern(.put, account.accountDataPath("m.key_backup"))
        account.server.answerAlways(put, with: .response(.ok([:])))
        let (deaths, death) = AsyncStream.makeStream(of: CrashBoundary.self)

        // Act
        let killed = try await CrashPoints.withRules([], world: account.root, onHalt: { Self.record($0, in: death) }) { scope in
            try await Self.startDisabling(account, untilKilled: deaths) { server in
                _ = await server.awaitRequest(flag)
                scope.arm(CrashScopeRule(name: "store.beforeCommit", match: .every, action: .halt))
                _ = server.answer(flag, with: .ok(["enabled": true]))
            }
        }
        let putsBeforeRestart = account.server.count(matching: put)
        account.server.enqueue(.response(.ok(["enabled": true])), for: flag)
        account.server.answerAlways(flag, with: .response(.ok(["enabled": false])))
        let restarted = try await account.launch()
        let status = try await restarted.ended(killed.operation)
        let reading = try await restarted.reading()
        let puts = account.server.count(matching: put)
        await restarted.quit()

        // Assert
        #expect(killed.boundary?.point.name == "store.beforeCommit")
        #expect(putsBeforeRestart == 0)
        #expect(puts == 1)
        #expect(status == .ended(.succeeded))
        #expect(reading.state.preference == .disabled)
    }

    /// Launches the account's runtime inside the calling crash scope, starts `disableBackup` with cross-signing declined
    /// (so no bootstrap takes the account-security lane), lets `steer` act on the server, and returns once the scope's
    /// `halt` killed the runtime, or the operation ended without dying (no boundary then), and the runtime has quit.
    private static func startDisabling(
        _ account: BackupAccount, untilKilled deaths: AsyncStream<CrashBoundary>, steer: @Sendable (MemoryHomeserver) async -> Void
    ) async throws -> KilledOperation {
        let launch = try await account.launch()
        try await launch.declineCrossSigning()
        let operation = try await launch.startOperation(PreparedIdentityOperation.disableBackup())
        await steer(account.server)
        let boundary = await withTaskGroup(of: CrashBoundary?.self) { group -> CrashBoundary? in
            group.addTask {
                var iterator = deaths.makeAsyncIterator()
                return await iterator.next()
            }
            group.addTask {
                _ = try? await launch.ended(operation)
                return nil
            }
            let first = await group.next() ?? nil
            await launch.launch.quit()
            group.cancelAll()
            return first
        }
        return KilledOperation(operation: operation, boundary: boundary)
    }

    /// Hands the boundary the world died at to the test, once.
    private static func record(_ boundary: CrashBoundary, in death: AsyncStream<CrashBoundary>.Continuation) {
        death.yield(boundary)
        death.finish()
    }
}

/// The operation a killed runtime started, and where it died.
private struct KilledOperation: Sendable {
    /// The operation's intent.
    let operation: IntentID
    /// The boundary the `halt` rule matched; nil when the runtime ended without dying.
    let boundary: CrashBoundary?
}
