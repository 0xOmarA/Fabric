import Foundation

@testable import FabricTestHarness

/// A stand-in for tuwunel that the harness's own tests start through the real `TuwunelLauncher` (its lifeline
/// wrapper, its readiness on the listening line and one `/versions` request), so a test of the harness does not pay
/// for a real server's start and shutdown.
enum StandInServer {
    /// Writes an executable shell script named `name` into `folder` with body `script`, and returns its location.
    static func write(named name: String, in folder: URL, script: String) throws -> URL {
        let executable = folder.appending(path: name, directoryHint: .notDirectory)
        try ("#!/bin/sh\n" + script + "\n").write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path(percentEncoded: false))
        return executable
    }

    /// A launcher whose tuwunel is `executable` (`FABRIC_TUWUNEL`); everything else comes from this process's
    /// environment.
    static func launcher(executable: URL) -> TuwunelLauncher {
        TuwunelLauncher(environment: environment(executable: executable))
    }

    /// This process's harness environment with `executable` as its tuwunel (`FABRIC_TUWUNEL`).
    static func environment(executable: URL) -> HarnessEnvironment {
        let variables = ProcessInfo.processInfo.environment.merging(["FABRIC_TUWUNEL": executable.path(percentEncoded: false)]) { _, new in new }
        return HarnessEnvironment(variables: variables)
    }

    /// The shell body of a stand-in that runs `fake_tuwunel.py` answering `/versions` with `status`.
    static func answering(status: Int) -> String {
        let environment = HarnessEnvironment.current
        let script = environment.peersDirectory.appending(path: "harness/fake_tuwunel.py").path(percentEncoded: false)
        return "exec '\(environment.python.path(percentEncoded: false))' -u '\(script)' --versions-status \(status) \"$@\""
    }
}
