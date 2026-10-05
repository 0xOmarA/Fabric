internal import Foundation

/// Launches the Python counterparts under `Tests/Peers` as JSON-line processes.
///
/// Python runs unbuffered (a line is on the pipe the moment it is printed) and without bytecode caches (the
/// scripts live in the repository, so `__pycache__` folders would dirty it), with `TMPDIR` pointing at its run
/// folder: a counterpart's temporary files (nio's scratch store) go there, so one that a test kills, and that
/// never deletes them, leaves nothing outside the run folder. The counterpart exits when its standard input
/// closes, which is the lifeline: if the test process dies, the pipe closes and so does the peer.
enum PythonPeer {
    /// Starts `script` (a path below `Tests/Peers`) with `arguments`, logging under a numbered run folder of
    /// the suite `name`.
    static func launch(
        name: String, script: String, arguments: [String] = []
    ) async throws(HarnessFailure) -> JSONLinePeer {
        let environment = HarnessEnvironment.current
        guard FileManager.default.isExecutableFile(atPath: environment.python.path()) else {
            throw .toolMissing(name: "python", path: environment.python.path())
        }
        let scriptURL = environment.peersDirectory.appending(path: script, directoryHint: .notDirectory)
        guard FileManager.default.fileExists(atPath: scriptURL.path()) else {
            throw .toolMissing(name: script, path: scriptURL.path())
        }
        let directory = try await HarnessPool.shared.allocateDirectory(suite: name)
        let process = try ManagedProcess.launch(
            ProcessSpec(
                name: name, executable: environment.python, arguments: [scriptURL.path()] + arguments,
                environment: [
                    "PYTHONUNBUFFERED": "1", "PYTHONDONTWRITEBYTECODE": "1", "TMPDIR": directory.path(percentEncoded: false),
                ],
                logFile: directory.appending(path: "\(name).log", directoryHint: .notDirectory),
                input: .commands, output: .lines))
        return JSONLinePeer(process: process)
    }
}
