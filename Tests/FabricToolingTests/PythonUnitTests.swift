import FabricTestScratchTesting
import Foundation
import Testing

/// Each module runs in its own interpreter so imports, environment changes and patched clocks stay local.
/// A successful exit alone would also accept a module whose tests were no longer discovered.
@Suite(.scratchDirectory)
struct PythonUnitTests {
    @Test(arguments: [
        "scripts/lib/test_report.py",
        "Tests/Peers/nio/test_failure_description.py",
        "Tests/Peers/nio/test_no_wall_clock_end.py",
        "Tests/Peers/proxy/test_clock.py",
        "Tests/Peers/proxy/test_older_server.py",
        "Tests/Peers/proxy/test_refusal.py",
        "Tests/Peers/proxy/test_timers.py",
        "Tests/Peers/proxy/test_upstream.py",
        "Tests/Peers/proxy/test_virtual_long_poll.py",
        "scripts/acceptance/test_backends.py",
        "scripts/acceptance/test_check_strength.py",
        "scripts/acceptance/test_first_contact.py",
        "scripts/acceptance/test_first_run.py",
        "scripts/acceptance/test_kit_background.py",
        "scripts/acceptance/test_kit_build.py",
        "scripts/acceptance/test_kit_clicks.py",
        "scripts/acceptance/test_kit_crash.py",
        "scripts/acceptance/test_kit_defaults.py",
        "scripts/acceptance/test_kit_driver.py",
        "scripts/acceptance/test_kit_guard.py",
        "scripts/acceptance/test_kit_servers.py",
        "scripts/acceptance/test_kit_steps.py",
        "scripts/acceptance/test_kit_store_ownership.py",
        "scripts/acceptance/test_nio_peers.py",
        "scripts/acceptance/test_rowcheck.py",
        "scripts/preview/test_settings.py",
    ])
    func moduleChecksPass(_ path: String) async throws {
        let file = Tooling.repositoryRoot.appending(path: path)
        let folder = file.deletingLastPathComponent().path(percentEncoded: false)
        let python = path.hasPrefix("Tests/Peers/")
            ? Tooling.repositoryRoot.appending(path: ".tools/venv/bin/python")
            : URL(filePath: "/usr/bin/python3")

        let result = try await Tooling.run(
            python,
            arguments: ["-I", "-B", "-m", "unittest", "discover", "-s", folder, "-t", folder, "-p", file.lastPathComponent])

        let report = result.standardError
        #expect(result.status == 0, "\(report)")
        #expect(report.contains(#/Ran [1-9][0-9]* tests? in /#), "\(report)")
    }
}
