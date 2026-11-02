internal import Foundation

/// Launches the Python counterparts under `Tests/Peers` as JSON-line processes.
///
/// Python runs unbuffered (a line is on the pipe the moment it is printed), with its bytecode cache in the run
/// folder (`PYTHONPYCACHEPREFIX`): the scripts live in the repository, so `__pycache__` folders beside them would
/// dirty it, while a cache the run's interpreters share compiles each module once per run instead of at every
/// launch. `TMPDIR` points at the counterpart's own run folder: its temporary files (nio's stores) go there, so one
/// that a test kills, and that never deletes them, leaves nothing outside the run folder. The counterpart exits when
/// its standard input closes, which is the lifeline: if the test process dies, the pipe closes and so does the peer.
enum PythonPeer {
    /// Starts `script` (a path below `Tests/Peers`) with `arguments`, logging under a numbered run folder of
    /// the suite `name`.
    static func launch(
        name: String, script: String, arguments: [String] = []
    ) async throws(HarnessFailure) -> JSONLinePeer {
        JSONLinePeer(process: try await launchProcess(name: name, script: script, arguments: arguments))
    }

    /// Starts `script` as `launch(name:script:arguments:)` does and returns the process, for a caller that reads
    /// its output itself (`PeerHost` routes each line to the peer it names).
    static func launchProcess(
        name: String, script: String, arguments: [String] = []
    ) async throws(HarnessFailure) -> ManagedProcess {
        let environment = HarnessEnvironment.current
        guard FileManager.default.isExecutableFile(atPath: environment.python.path()) else {
            throw .toolMissing(name: "python", path: environment.python.path())
        }
        let scriptURL = environment.peersDirectory.appending(path: script, directoryHint: .notDirectory)
        guard FileManager.default.fileExists(atPath: scriptURL.path()) else {
            throw .toolMissing(name: script, path: scriptURL.path())
        }
        let directory = try await HarnessPool.shared.allocateDirectory(suite: name)
        let bytecodeCache = try await bytecodeCacheDirectory()
        return try ManagedProcess.launch(
            ProcessSpec(
                name: name, executable: environment.python, arguments: [scriptURL.path()] + arguments,
                environment: [
                    "PYTHONUNBUFFERED": "1",
                    "PYTHONPYCACHEPREFIX": bytecodeCache.path(percentEncoded: false),
                    "TMPDIR": directory.path(percentEncoded: false),
                ],
                logFile: directory.appending(path: "\(name).log", directoryHint: .notDirectory),
                input: .commands, output: .lines))
    }

    /// The bytecode cache every Python counterpart of the run shares: `pycache` in the run folder.
    static func bytecodeCacheDirectory() async throws(HarnessFailure) -> URL {
        try await HarnessPool.shared.runDirectory().appending(path: "pycache", directoryHint: .isDirectory)
    }
}
