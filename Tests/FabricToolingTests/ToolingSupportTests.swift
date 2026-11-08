import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// `Tooling.run` keeps what a child writes to its temporary folder inside the test's scratch scope, so a nested
/// `swift package` leaves no lock file or `TemporaryDirectory.*` folder in the per-user temporary folder, and keeps
/// the machine's git configuration away from every git a child runs.
@Suite(.scratchDirectory)
struct ToolingSupportTests {
    /// A child that is not told a temporary folder gets one inside the test's scratch scope, where the scope
    /// deletes it when the test ends, and not the test process's own folder; the run folders of the lint and bench
    /// runs it starts go below that folder too, so no two tests share a runs lock.
    @Test func childTemporaryFolderIsInsideTheTestScratchScope() async throws {
        // Arrange
        let scope = try TestScratch.folder().path(percentEncoded: false)

        // Act
        let result = try await Tooling.run(
            URL(filePath: "/bin/sh"), arguments: ["-c", "printf '%s\\n' \"$TMPDIR\" \"$FABRIC_LINT_TMP_ROOT\" \"$FABRIC_BENCH_TMP_ROOT\""])
        let folders = result.standardOutput.split(separator: "\n").map(String.init)
        let folder = folders.first ?? ""
        let isFolder = try URL(filePath: folder).resourceValues(forKeys: [.isDirectoryKey]).isDirectory

        // Assert
        #expect(result.status == 0)
        #expect(folder.hasPrefix(scope))
        #expect(isFolder == true)
        #expect(folders == [folder, folder + "lint-tmp", folder + "bench-tmp"])
    }

    /// A caller that names `TMPDIR` itself (a run of the runner script under test) keeps its own value.
    @Test func callerChosenTemporaryFolderOverridesTheScopeFolder() async throws {
        // Arrange
        let chosen = try TestScratch.newFolder(named: "chosen").path(percentEncoded: false)

        // Act
        let result = try await Tooling.run(
            URL(filePath: "/bin/sh"), arguments: ["-c", "printf %s \"$TMPDIR\""], environment: ["TMPDIR": chosen])

        // Assert
        #expect(result.status == 0)
        #expect(result.standardOutput == chosen)
    }

    /// A scratch repository commits while everything the test process inherits points git at a configuration that
    /// signs with a failing program, runs a refusing hook and adds a refusing template hook: the global file
    /// (`GIT_CONFIG_GLOBAL`, `HOME`, `XDG_CONFIG_HOME`), the system file, `GIT_CONFIG_COUNT` and `GIT_TEMPLATE_DIR`;
    /// and while the user's default ignore and attributes files ignore the committed file and give it an attribute.
    /// The same commit fails when that configuration reaches git, so the fixture is hostile.
    @Test func scratchRepositoryReadsNoUserOrSystemGitConfiguration() async throws {
        // Arrange
        let machine = try HostileGitMachine.make()
        let root = try TestScratch.newFolder(named: "repository")
        let git = URL(filePath: "/usr/bin/git")
        let path = root.path(percentEncoded: false)
        func inRoot(_ arguments: [String], environment: [String: String] = [:]) async throws -> ProcessResult {
            try await Tooling.run(git, arguments: ["-C", path] + arguments, environment: environment, inheriting: machine.environment)
        }
        await #expect(try inRoot(["init", "-q", "-b", "develop"]).status == 0)
        try "base\n".write(to: root.appending(path: "file.txt"), atomically: true, encoding: .utf8)

        // Act
        let added = try await inRoot(["add", "file.txt"])
        let attributes = try await inRoot(["check-attr", "-a", "file.txt"])
        let refused = try await inRoot(["commit", "-q", "-m", "refused"], environment: ["GIT_CONFIG_GLOBAL": machine.globalConfig])
        let committed = try await inRoot(["commit", "-q", "-m", "base"])
        let commit = try await inRoot(["cat-file", "commit", "HEAD"])
        let origins = try await inRoot(["config", "--list", "--show-origin"])

        // Assert
        #expect(added.status == 0, "\(added.standardError)")
        #expect(attributes.status == 0)
        #expect(attributes.standardOutput == "")
        #expect(refused.status != 0)
        #expect(committed.status == 0, "\(committed.standardError)")
        #expect(!commit.standardOutput.contains("gpgsig"))
        #expect(commit.standardOutput.contains("author Fabric Tests <tests@fabric.invalid>"))
        #expect(FileManager.default.fileExists(atPath: root.appending(path: ".git/HEAD").path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: ".git/hooks/pre-commit").path(percentEncoded: false)))
        let foreign = origins.standardOutput.split(separator: "\n").filter { !$0.hasPrefix("file:.git/config\t") }
        #expect(foreign == ["command line:\tcore.excludesfile=/dev/null", "command line:\tcore.attributesfile=/dev/null"])
    }
}

/// A machine whose git configuration breaks every commit, reachable through each way git finds configuration.
private struct HostileGitMachine {
    /// The hostile global configuration file.
    let globalConfig: String
    /// The test process's environment with every variable pointing git at the hostile configuration.
    let environment: [String: String]

    /// Writes the configuration, a refusing hook folder, a template whose hook refuses and the default ignore and
    /// attributes files that git reads from `XDG_CONFIG_HOME`, in the scratch scope.
    static func make() throws -> HostileGitMachine {
        let folder = try TestScratch.newFolder(named: "machine")
        let hooks = folder.appending(path: "hooks", directoryHint: .isDirectory)
        let template = folder.appending(path: "template", directoryHint: .isDirectory)
        let home = folder.appending(path: "home", directoryHint: .isDirectory)
        let xdg = folder.appending(path: "xdg", directoryHint: .isDirectory)
        try writeRefusingHook(in: hooks)
        try writeRefusingHook(in: template.appending(path: "hooks", directoryHint: .isDirectory))
        let config = """
            [commit]
            \tgpgsign = true
            [gpg]
            \tformat = ssh
            [gpg "ssh"]
            \tprogram = /usr/bin/false
            [user]
            \tsigningkey = ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHostileKeyThatNeverSigns
            [core]
            \thooksPath = \(hooks.path(percentEncoded: false))
            [init]
            \ttemplateDir = \(template.path(percentEncoded: false))

            """
        let configFile = folder.appending(path: "gitconfig")
        try config.write(to: configFile, atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try config.write(to: home.appending(path: ".gitconfig"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: xdg.appending(path: "git"), withIntermediateDirectories: true)
        try config.write(to: xdg.appending(path: "git/config"), atomically: true, encoding: .utf8)
        try "file.txt\n".write(to: xdg.appending(path: "git/ignore"), atomically: true, encoding: .utf8)
        try "* hostile\n".write(to: xdg.appending(path: "git/attributes"), atomically: true, encoding: .utf8)
        let configPath = configFile.path(percentEncoded: false)
        let hostile = [
            "HOME": home.path(percentEncoded: false), "XDG_CONFIG_HOME": xdg.path(percentEncoded: false),
            "GIT_CONFIG_GLOBAL": configPath, "GIT_CONFIG_SYSTEM": configPath,
            "GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": "commit.gpgsign", "GIT_CONFIG_VALUE_0": "true",
            "GIT_TEMPLATE_DIR": template.path(percentEncoded: false),
        ]
        return HostileGitMachine(
            globalConfig: configPath,
            environment: ProcessInfo.processInfo.environment.merging(hostile) { _, new in new })
    }

    /// Writes an executable `pre-commit` hook that refuses every commit into `folder`.
    private static func writeRefusingHook(in folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let hook = folder.appending(path: "pre-commit")
        try "#!/bin/sh\nexit 1\n".write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path(percentEncoded: false))
    }
}
