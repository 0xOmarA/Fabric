import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/test.sh`: preflight failures name the missing tool and nothing runs afterwards.
@Suite(.scratchDirectory)
struct TestRunnerScriptTests {
    /// A missing tuwunel binary stops the runner in preflight, before lint or any build starts, and names the
    /// path. Runs in a `RunnerStandIns` repository, so no lock, sweep or tool of the real checkout is touched.
    @Test("testScriptFailsWhenAToolIsMissing")
    func runnerScriptFailsNamingTheMissingTuwunel() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        let environment = repository.environment.merging(["FABRIC_TUWUNEL": "/nonexistent/tuwunel"]) { _, new in new }

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["unit"], environment: environment)

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("test.sh: tuwunel is missing or does not run: /nonexistent/tuwunel"))
        #expect(!result.standardError.contains("lint"))
        #expect(try repository.lines(of: repository.lintLog).isEmpty)
        #expect(try repository.lines(of: repository.swiftLog).isEmpty)
    }

    /// A Python without the interop modules fails the preflight naming the first missing module, never a
    /// silent skip, and nothing runs after it. The stand-in Python lacks only `nio`.
    @Test func runnerScriptFailsNamingAMissingPythonModule() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        let python = repository.scratch.appending(path: "python-without-nio")
        try "#!/bin/sh\n[ \"$2\" = \"import nio\" ] && exit 1\nexit 0\n".write(to: python, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: python.path(percentEncoded: false))
        let environment = repository.environment.merging(["FABRIC_PYTHON": python.path(percentEncoded: false)]) { _, new in new }

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["unit"], environment: environment)

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("test.sh: python module nio is missing in \(python.path(percentEncoded: false))"))
        #expect(try repository.lines(of: repository.lintLog).isEmpty)
        #expect(try repository.lines(of: repository.swiftLog).isEmpty)
    }

    /// A missing interpreter fails the preflight with its path, and nothing runs after it.
    @Test func runnerScriptFailsNamingAMissingPython() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        let environment = repository.environment.merging(["FABRIC_PYTHON": "/nonexistent/python"]) { _, new in new }

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["unit"], environment: environment)

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("test.sh: python is missing: /nonexistent/python"))
        #expect(try repository.lines(of: repository.lintLog).isEmpty)
        #expect(try repository.lines(of: repository.swiftLog).isEmpty)
    }

    /// Opt-in suites (here the platform suite, which changes settings of this Mac) never start without an
    /// explicit `--opt-in`.
    @Test func runnerScriptRefusesAnOptInSuiteWithoutTheFlag() async throws {
        // Arrange
        let suite = "platform"

        // Act
        let result = try await Tooling.run(Tooling.script("test.sh"), arguments: [suite])

        // Assert
        #expect(result.status == 1)
        #expect(
            result.standardError.contains("the platform suite is opt-in: it changes settings of this Mac and restores them; pass --opt-in"))
    }

    /// A mistyped suite name is an error, not an empty run that reports success.
    @Test func runnerScriptRefusesAnUnknownSuite() async throws {
        // Arrange
        let suite = "everything"

        // Act
        let result = try await Tooling.run(Tooling.script("test.sh"), arguments: [suite])

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("test.sh: unknown suite everything"))
    }

    /// The dispatch-only subcommands hand their arguments to the script owned by a later package and run
    /// nothing else.
    @Test func runnerScriptDispatchesProfilingToItsScriptWhenPresent() async throws {
        // Arrange
        let scratch = try Tooling.makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let copy = scratch.appending(path: "scripts", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Tooling.script("test.sh"), to: copy.appending(path: "test.sh"))
        let stand = "#!/usr/bin/env bash\necho \"dispatched with: $*\"\n"
        let standURL = copy.appending(path: "gui-automation.sh")
        try stand.write(to: standURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: standURL.path())

        // Act
        let result = try await Tooling.run(copy.appending(path: "test.sh"), arguments: ["gui-notify"])

        // Assert
        #expect(result.status == 0)
        #expect(result.standardOutput == "dispatched with: gui-notify\n")
    }

    /// A `--filter` narrows `swift test` suites only: each dispatch-only subcommand refuses one instead of dropping
    /// it and running everything, and its script never starts.
    @Test(arguments: ["profile", "gui-automation", "gui-notify"])
    func runnerScriptRefusesAFilterForADispatchOnlySubcommand(subcommand: String) async throws {
        // Arrange
        let scratch = try Tooling.makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let copy = scratch.appending(path: "scripts", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Tooling.script("test.sh"), to: copy.appending(path: "test.sh"))
        let stand = "#!/usr/bin/env bash\necho \"dispatched with: $*\"\n"
        for name in ["profile.sh", "gui-automation.sh"] {
            let standURL = copy.appending(path: name)
            try stand.write(to: standURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: standURL.path())
        }

        // Act
        let result = try await Tooling.run(copy.appending(path: "test.sh"), arguments: [subcommand, "--", "--filter", "agentIdleSoak"])

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("--filter narrows a swift test suite; the dispatch-only subcommand \(subcommand) takes none"))
        #expect(!result.standardOutput.contains("dispatched with"))
    }

    /// `--print-calls` is a dry run: a subcommand that runs more than `swift test` refuses it before anything
    /// starts. A dispatch-only subcommand's script (a stand-in that records every start) never runs, and bench, the
    /// opted-in platform suite and the lint run neither lint, build, test, bench nor assemble a driver, and the
    /// release report (a release build and bench.sh beside its `swift test` call) neither.
    @Test(arguments: [["gui-notify"], ["profile"], ["report"], ["platform", "--opt-in"], ["lint"]])
    func runnerScriptRefusesPrintCallsForASubcommandThatRunsMoreThanSwiftTest(invocation: [String]) async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        let dispatchLog = repository.scratch.appending(path: "dispatch.log")
        let scripts = repository.runner.deletingLastPathComponent()
        for name in ["profile.sh", "gui-automation.sh"] {
            let standURL = scripts.appending(path: name)
            try "#!/bin/sh\necho \"\(name) $*\" >> \"$DISPATCH_LOG\"\n".write(to: standURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: standURL.path())
        }
        let environment = repository.environment.merging(["DISPATCH_LOG": dispatchLog.path(percentEncoded: false)]) { _, new in new }

        // Act
        let result = try await Tooling.run(repository.runner, arguments: invocation + ["--print-calls"], environment: environment)

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains(
            "--print-calls prints the swift test calls of a suite; \(invocation[0]) selects or starts more than that"))
        #expect(try repository.lines(of: dispatchLog).isEmpty)
        #expect(try repository.lines(of: repository.swiftLog).isEmpty)
        #expect(try repository.lines(of: repository.lintLog).isEmpty)
        #expect(try repository.lines(of: repository.benchLog).isEmpty)
        #expect(try repository.lines(of: repository.bundleLog).isEmpty)
    }

    /// A dispatch target that a later package has not delivered yet fails with the script's name.
    @Test func runnerScriptReportsADispatchTargetThatDoesNotExistYet() async throws {
        // Arrange
        let scratch = try Tooling.makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let copy = scratch.appending(path: "scripts", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Tooling.script("test.sh"), to: copy.appending(path: "test.sh"))

        // Act
        let result = try await Tooling.run(copy.appending(path: "test.sh"), arguments: ["profile"])

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("scripts/profile.sh is not present yet"))
    }
}

/// `scripts/fetch-webrtc.sh`: the archive is installed only when its SHA-256 matches.
@Suite(.scratchDirectory)
struct FetchWebRTCScriptTests {
    /// A scratch folder holding a one-file archive that stands in for the XCFramework zip.
    private struct FakeArchive {
        /// Scratch folder removed by the caller.
        let scratch: URL
        /// `file://` URL of the archive.
        let url: String
        /// SHA-256 of the archive bytes.
        let sha256: String
        /// Folder the script is told to install into.
        let destination: URL
    }

    /// Zips a one-file framework folder and records the archive digest, so the script can be pointed at it.
    private func makeArchive() async throws -> FakeArchive {
        let scratch = try Tooling.makeScratchDirectory()
        let payload = scratch.appending(path: "payload/WebRTC.xcframework", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: payload, withIntermediateDirectories: true)
        try "fake framework".write(to: payload.appending(path: "Info.plist"), atomically: true, encoding: .utf8)
        let archive = scratch.appending(path: "WebRTC.xcframework.zip")
        let zip = try await Tooling.run(
            URL(filePath: "/usr/bin/zip"), arguments: ["-q", "-r", archive.path(), "WebRTC.xcframework"],
            currentDirectory: scratch.appending(path: "payload"))
        #expect(zip.status == 0)
        let digest = try await Tooling.run(URL(filePath: "/usr/bin/shasum"), arguments: ["-a", "256", archive.path()])
        let sha256 = String(digest.standardOutput.prefix(64))
        return FakeArchive(
            scratch: scratch, url: archive.absoluteString, sha256: sha256,
            destination: scratch.appending(path: "vendor", directoryHint: .isDirectory))
    }

    /// The environment that points the script at the fake archive and the scratch destination.
    private func environment(for archive: FakeArchive, sha256: String) -> [String: String] {
        [
            "FABRIC_WEBRTC_URL": archive.url,
            "FABRIC_WEBRTC_SHA256": sha256,
            "FABRIC_WEBRTC_DEST": archive.destination.path(),
        ]
    }

    /// A tampered or truncated archive is never unpacked: the digest check runs before anything lands in the
    /// destination.
    @Test func fetchFailsAndInstallsNothingWhenTheHashDoesNotMatch() async throws {
        // Arrange
        let archive = try await makeArchive()
        defer { try? FileManager.default.removeItem(at: archive.scratch) }
        let wrong = String(repeating: "0", count: 64)

        // Act
        let result = try await Tooling.run(
            Tooling.script("fetch-webrtc.sh"), environment: environment(for: archive, sha256: wrong))

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("SHA-256 mismatch: expected \(wrong), got \(archive.sha256)"))
        #expect(
            !FileManager.default.fileExists(atPath: archive.destination.appending(path: "WebRTC.xcframework").path()))
        #expect(try FileManager.default.contentsOfDirectory(atPath: archive.destination.path()).isEmpty)
    }

    /// The happy path installs the unpacked framework into the destination folder.
    @Test func fetchInstallsTheFrameworkWhenTheHashMatches() async throws {
        // Arrange
        let archive = try await makeArchive()
        defer { try? FileManager.default.removeItem(at: archive.scratch) }

        // Act
        let result = try await Tooling.run(
            Tooling.script("fetch-webrtc.sh"), environment: environment(for: archive, sha256: archive.sha256))
        let installed = try String(
            contentsOf: archive.destination.appending(path: "WebRTC.xcframework/Info.plist"), encoding: .utf8)

        // Assert
        #expect(result.status == 0)
        #expect(installed == "fake framework")
    }

    /// An installed framework makes the script a silent no-op, with no download and no digest check.
    @Test func fetchDoesNothingWhenTheFrameworkIsAlreadyPresent() async throws {
        // Arrange
        let archive = try await makeArchive()
        defer { try? FileManager.default.removeItem(at: archive.scratch) }
        let present = archive.destination.appending(path: "WebRTC.xcframework", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: present, withIntermediateDirectories: true)
        let wrong = String(repeating: "0", count: 64)

        // Act
        let result = try await Tooling.run(
            Tooling.script("fetch-webrtc.sh"), environment: environment(for: archive, sha256: wrong))

        // Assert
        #expect(result.status == 0)
        #expect(result.standardError.isEmpty)
    }

    /// A failed download exits non-zero and leaves the destination without a framework.
    @Test func fetchFailsWhenTheArchiveCannotBeDownloaded() async throws {
        // Arrange
        let archive = try await makeArchive()
        defer { try? FileManager.default.removeItem(at: archive.scratch) }
        var settings = environment(for: archive, sha256: archive.sha256)
        settings["FABRIC_WEBRTC_URL"] = "file:///nonexistent/WebRTC.zip"

        // Act
        let result = try await Tooling.run(Tooling.script("fetch-webrtc.sh"), environment: settings)

        // Assert
        #expect(result.status != 0)
        #expect(
            !FileManager.default.fileExists(atPath: archive.destination.appending(path: "WebRTC.xcframework").path()))
    }

    /// Pins the digest and archive name of the published M154 build, so changing either is a deliberate edit.
    @Test func checkedInScriptPinsThePublishedDigestOfTheM154Archive() throws {
        // Arrange
        let script = try String(contentsOf: Tooling.script("fetch-webrtc.sh"), encoding: .utf8)

        // Act
        let pinned = script.contains("a2bcdda93578c82452ceb6e49d54a2746e1bcb4caf7c2fa601ffac8028b58c16")

        // Assert
        #expect(pinned)
        #expect(script.contains("WebRTC-M154.xcframework.zip"))
    }
}
