import FabricAPI
import FabricAccount
import FabricCore
import FabricNet
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The logout journal against tuwunel (EI 1.11; C66): local completion first and without the network, the
/// server logout last, and every step resumable. L1: tuwunel decides whether the device's token still works.
///
/// The kill test arms each crash point in a scope of its own (`CrashPoints.withRules`), so only the journal it drives
/// stops there; a logout of another test that reaches the same point at the same moment goes on.
@Suite(.serialized, .scratchDirectory)
struct LogoutJournalIntegrationTests {
    /// With the network path down, the journal wipes everything local (store directory, caches, sealing key,
    /// notifications) and waits at `serverLogout` with the pending-logout item; nothing reaches the server and
    /// the token still works. Once the path is back the server logout goes out, tuwunel rejects the token, and the
    /// item and both registry rows are gone. The offline state is read once the row has reached `serverLogout`: the
    /// wipe deletes the sealing key before its compare-and-set moves the stage on.
    @Test(.timeLimit(.minutes(2)))
    func logoutWithoutNetworkWipesLocallyThenLogsOutServer() async throws {
        try await LogoutScenario.with { scenario in
            // Arrange
            let device = try await scenario.signIn("offline")
            try await scenario.observe(.pathUnsatisfied)
            let journal = scenario.journal()
            _ = try await journal.beginLogout(device.account, consent: scenario.consent(device))
            async let finished = journal.resume(device.account)
            try await eventually("the local wipe finishes while offline and the journal waits at the server logout", timeout: .seconds(30)) {
                let remains = try await scenario.remains(of: device)
                guard remains.registryRow, !remains.directory, !remains.sealingKey,
                    case .found(let row) = try await scenario.registry.account(device.account)
                else {
                    return false
                }
                return row.stage == .loggingOut(.serverLogout)
            }
            let offline = try await scenario.remains(of: device)
            let stageOffline = try await scenario.registry.account(device.account)
            let acceptedOffline = try await scenario.tokenAccepted(device)
            let requestsOffline = try await scenario.logoutRequests()

            // Act
            try await scenario.observe(.pathSatisfied(PrimaryInterface(name: "en0")))
            let progress = await finished

            // Assert
            guard case .found(let row) = stageOffline else {
                Issue.record("the account row was gone while offline")
                return
            }
            #expect(row.stage == .loggingOut(.serverLogout))
            #expect(
                offline
                    == LocalRemains(
                        directory: false, tombstone: false, caches: false, sealingKey: false, pendingItem: true, registryRow: true,
                        pendingRow: true))
            #expect(scenario.removals.accounts == [device.account])
            #expect(acceptedOffline)
            #expect(requestsOffline == 0)
            #expect(progress == .completed(.sessionEnded))
            #expect(try await scenario.tokenAccepted(device) == false)
            #expect(try await scenario.remains(of: device) == .nothing)
        }
    }

    /// A kill at each point of the journal (a failing crash point abandons the drive, as SIGKILL would: every
    /// effect up to the point stays, nothing after it happens) is followed by a fresh journal in a new process
    /// that resumes the same step and completes it: nothing local remains, tuwunel rejects the token, and the
    /// account's notifications were removed. Single-process variant: the system variant that kills the host
    /// process is W11.6's (EI 4.3). Each point is armed for the killed journal's tasks only, and no store boundary
    /// under the scenario's data root is reached by a task that lost the scope.
    @Test(.timeLimit(.minutes(5)))
    func killAtEachLogoutStepCompletesWipe() async throws {
        try await LogoutScenario.with { scenario in
            // Arrange
            var devices: [LogoutCrashPoint: SignedInDevice] = [:]
            for point in LogoutCrashPoint.allCases {
                devices[point] = try await scenario.signIn("kill-\(point.rawValue.lowercased())")
            }

            // Act
            var interruptions: [LogoutCrashPoint: JournalProgress] = [:]
            var completions: [LogoutCrashPoint: JournalProgress] = [:]
            var faults: [CrashScopeFault] = []
            for point in LogoutCrashPoint.allCases {
                guard let device = devices[point] else { continue }
                let killed = scenario.journal()
                _ = try await killed.beginLogout(device.account, consent: scenario.consent(device))
                let rule = CrashScopeRule(name: point.point.name, match: .every, action: .fail)
                interruptions[point] = await CrashPoints.withRules([rule], world: scenario.paths.root) { scope in
                    let progress = await killed.resume(device.account)
                    faults += scope.faults
                    return progress
                }
                completions[point] = await scenario.journal().resume(device.account)
            }

            // Assert
            #expect(faults.isEmpty)
            for point in LogoutCrashPoint.allCases {
                guard let device = devices[point] else {
                    Issue.record("no device for \(point)")
                    continue
                }
                #expect(interruptions[point] == .interrupted(point), "\(point)")
                #expect(completions[point] == .completed(.sessionEnded), "\(point)")
                #expect(try await scenario.remains(of: device) == .nothing, "\(point)")
                #expect(try await scenario.tokenAccepted(device) == false, "\(point)")
                #expect(scenario.removals.accounts.contains(device.account), "\(point)")
            }
        }
    }
}
