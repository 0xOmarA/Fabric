import FabricTestScratchTesting
import Foundation
import Testing

/// scripts/lib/gui-bundle.sh's `gui_bundle_jobs_sweep`: a bundle check stopped by the watchdog never runs its teardown,
/// so the runner removes the scratch agent jobs whose plist lies in the run's own folder, and only those. A stand-in
/// `launchctl` (`FABRIC_LAUNCHCTL`) lists the jobs, prints each one's plist path and records each removal, so nothing
/// reaches the user's launchd session.
@Suite(.scratchDirectory)
struct BundleJobSweepTests {
    /// Of three scratch jobs and one other job, only the scratch job whose plist lies under the run's folder is removed.
    @Test func sweepRemovesOnlyTheRunsOwnScratchJobs() async throws {
        // Arrange
        let scratch = try Tooling.makeScratchDirectory()
        let run = scratch.appending(path: "run").path(percentEncoded: false)
        let removed = scratch.appending(path: "removed.log")
        let standIn = scratch.appending(path: "launchctl")
        let jobs = [
            ("app.fabric.mac.tests.guitest.own", "\(run)/test-scratch/x/agent-job-1/own.plist"),
            ("app.fabric.mac.tests.guitest.other", "\(scratch.path(percentEncoded: false))/elsewhere/other.plist"),
            ("app.fabric.mac.tests.guitest.sibling", "\(run)-sibling/agent-job-2/sibling.plist"),
            ("app.fabric.acceptance.3.agent", "\(run)/acceptance.plist"),
        ]
        let prints = jobs.map { "  */\($0.0)) echo \"    path = \($0.1)\" ;;" }.joined(separator: "\n")
        try """
            #!/bin/sh
            case "$1" in
              list) printf 'PID\\tStatus\\tLabel\\n'; \(jobs.map { "printf -- '-\\t0\\t\($0.0)\\n'" }.joined(separator: "; ")) ;;
              print) case "$2" in
            \(prints)
              esac ;;
              bootout) echo "$2" >> "\(removed.path(percentEncoded: false))" ;;
            esac
            """.write(to: standIn, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: standIn.path(percentEncoded: false))
        let library = Tooling.script("lib/gui-bundle.sh").path(percentEncoded: false)

        // Act
        let result = try await Tooling.run(
            URL(filePath: "/bin/bash"), arguments: ["-c", "source \"$0\" && gui_bundle_jobs_sweep \"$1\"", library, run],
            environment: ["FABRIC_LAUNCHCTL": standIn.path(percentEncoded: false)])
        let lines = (try? String(contentsOf: removed, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []

        // Assert
        #expect(result.status == 0)
        #expect(lines == ["gui/\(getuid())/app.fabric.mac.tests.guitest.own"])
    }
}
