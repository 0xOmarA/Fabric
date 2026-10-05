package import Foundation

/// Where the scratch folders of test processes live: `<repository>/.build/test-scratch/` by default.
///
/// The project keeps every temporary file inside the repository, so tests never write into the per-user
/// temporary folder (`FileManager.temporaryDirectory`), which nothing ever empties. The repository is found from
/// this file's own path at compile time, so every git worktree and clone uses its own `.build`, whatever the
/// working folder of the test process or the `--scratch-path` of its build. `scripts/test.sh` points
/// `FABRIC_TEST_SCRATCH_ROOT` at a folder of its run, which it deletes when the run ends. The override may name a
/// folder other tools use too: sweeps delete only the entries the facility names itself (`ProcessEntryName`).
package enum ScratchRoot {
    /// The environment value that replaces the default root; it must hold an absolute path.
    package static let environmentVariable = "FABRIC_TEST_SCRATCH_ROOT"

    /// The repository this file was compiled in: three levels above `Sources/FabricTestScratch/ScratchRoot.swift`.
    package static let repository: URL = URL(filePath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    /// The default root inside the repository's `.build` folder, which git ignores.
    package static let defaultRoot: URL = repository.appending(path: ".build/test-scratch", directoryHint: .isDirectory)

    /// The root for a process with `environment`: the override when one is set and not empty, else the default.
    package static func resolve(environment: [String: String]) throws(ScratchFailure) -> URL {
        guard let override = environment[environmentVariable], !override.isEmpty else {
            return defaultRoot
        }
        guard override.hasPrefix("/") else {
            throw .rootOverrideNotAbsolute(override)
        }
        return URL(filePath: override, directoryHint: .isDirectory)
    }
}
