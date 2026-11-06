import FabricAPI
import FabricAccount
import FabricCore
import FabricNet
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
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
    /// item and both registry rows are gone. The journal runs as tracked work of the scenario's clocks, and the offline
    /// state is read once that work is idle: the journal parked at the coordinator's path gate. A logout request that
    /// went out regardless would be an exchange on the wire, which idleness waits for, so the proxy log shows it.
    @Test
    func logoutWithoutNetworkWipesLocallyThenLogsOutServer() async throws {
        try await LogoutScenario.with { scenario in
            // Arrange
            let device = try await scenario.signIn("offline")
            await scenario.observe(.pathUnsatisfied)
            let journal = scenario.journal()
            _ = try await journal.beginLogout(device.account, consent: scenario.consent(device))
            let finished = scenario.time.activity.root("journal.resume") { await journal.resume(device.account) }
            _ = await PendingWaits.shared.awaiting("the journal's offline work goes idle at the server logout") {
                await scenario.time.activity.idle()
            }
            let offline = try await scenario.remains(of: device)
            let stageOffline = try await scenario.registry.account(device.account)
            let acceptedOffline = try await scenario.tokenAccepted(device)
            let requestsOffline = try await scenario.logoutRequests()

            // Act
            await scenario.observe(.pathSatisfied(PrimaryInterface(name: "en0")))
            let progress = await finished.value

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
    @Test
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
