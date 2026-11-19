import FabricTestScratchTesting
import Foundation
import Testing

/// The fault proxy's Python unit checks (`Tests/Peers/proxy/test_*.py`, ES 1.13.3): its virtual clock's checkpoint
/// table, `Date` and parked sleepers, how long its real clock sleeps, what a sync answer counts as news, token expiry, the rate-limit bucket, virtual ages, a forwarded
/// answer's `Date`, the virtual long poll against a scripted server, the port holder of a refusing listener, the
/// `older-server` profile's `/versions` and `/capabilities` answers and the second ask of a connection the server turned
/// away. Each
/// module runs in the shared venv's Python (which has aiohttp), isolated and without writing bytecode into the
/// repository, and must run exactly its number of checks, so a module whose checks stopped being discovered fails too.
@Suite(.scratchDirectory)
struct ProxyUnitCheckTests {
    /// The proxy's folder, where the checks import its modules from.
    private static let proxyFolder = Tooling.repositoryRoot.appending(path: "Tests/Peers/proxy", directoryHint: .isDirectory)

    /// Every check of the module passes, and the module ran as many checks as it holds.
    @Test(arguments: ProxyCheckModule.allCases)
    func proxyCheckModulePassesEveryCheck(module: ProxyCheckModule) async throws {
        // Arrange
        let python = Tooling.repositoryRoot.appending(path: ".tools/venv/bin/python")
        let folder = Self.proxyFolder.path(percentEncoded: false)

        // Act
        let result = try await Tooling.run(
            python, arguments: ["-I", "-B", "-m", "unittest", "discover", "-s", folder, "-t", folder, "-p", "\(module.rawValue).py"])

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(result.standardError.contains("\nRan \(module.checks) tests in "), "\(result.standardError)")
    }
}

/// A module of the proxy's Python unit checks and how many checks it holds.
enum ProxyCheckModule: String, CaseIterable, Sendable {
    /// `test_clock.py`: the checkpoint table, the virtual `Date`, which sleepers count as parked and the real clock's
    /// sleeps.
    case clock = "test_clock"
    /// `test_timers.py`: news in a sync answer, token expiry, the rate-limit bucket, virtual ages and a forwarded
    /// answer's `Date`.
    case timers = "test_timers"
    /// `test_virtual_long_poll.py`: the listener's virtual long poll (parked only while the server's last empty answer
    /// was built after every write it had answered, asked again after each write of its tenant), its re-asks for torn
    /// answers against a scripted server, presence a client's filter left out (no news, never passed on), the presence
    /// choices a tenant's listeners share, and the end of a removed rule's rewrites.
    case virtualLongPoll = "test_virtual_long_poll"
    /// `test_refusal.py`: a refusing listener's port holder.
    case refusal = "test_refusal"
    /// `test_older_server.py`: the `older-server` profile's `/versions` and `/capabilities` answers, every other answer
    /// unchanged, and a profile of the wrong shape refused.
    case olderServer = "test_older_server"
    /// `test_upstream.py`: a connection the server turned away (refused or reset at its connect) asked again once another
    /// exchange with that server ends, failing at once as before when none is underway, and a virtual long poll's long
    /// ask not counted as underway, and FIFO write admission shared across listeners to one upstream.
    case upstream = "test_upstream"

    /// The number of checks the module holds.
    var checks: Int {
        switch self {
        case .clock: 12
        case .timers: 20
        case .virtualLongPoll: 52
        case .refusal: 3
        case .olderServer: 6
        case .upstream: 10
        }
    }
}
