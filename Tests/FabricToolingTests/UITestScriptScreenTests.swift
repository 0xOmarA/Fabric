import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/gui-automation.sh` starts no UI-test runner while the run asks for the built-in display: in both modes it
/// prints a skip line and exits 0 before it assembles a bundle or calls `xcodebuild test` (the runner's launch comes
/// before any test's `setUp` and may ask for its Accessibility permission). Otherwise it hands the run's
/// `FABRIC_WINDOW_SCREEN` to the runner (`TEST_RUNNER_FABRIC_WINDOW_SCREEN`, which reaches the test process as
/// `FABRIC_WINDOW_SCREEN`). Each run is a `--dry-run` over an assembled-looking bundle with stand-in `xcode-select` and
/// `xcodebuild` first on `PATH`: it prints the calls it would make and starts, builds and writes nothing.
@Suite(.scratchDirectory)
struct UITestScriptScreenTests {
    /// The skip line's start.
    static let skipLine = "gui-automation.sh: skipped "

    /// Under the request, in any case, neither mode assembles a bundle or calls `xcodebuild`, and each says why.
    @Test(arguments: ["builtin", "BuiltIn"]) func bothModesRefuseBeforeXcodebuildUnderTheRequest(screen: String) async throws {
        // Arrange
        let stage = try Self.stage()

        // Act
        let notify = try await Self.dryRun(["gui-notify", "--banner", "Hello"], in: stage, screen: screen)
        let automation = try await Self.dryRun(["gui-automation"], in: stage, screen: screen)

        // Assert
        for (mode, result) in [("gui-notify", notify), ("gui-automation", automation)] {
            #expect(result.status == 0, "\(mode): \(result.standardError)")
            #expect(result.standardOutput.hasPrefix(Self.skipLine + mode + ": FABRIC_WINDOW_SCREEN=builtin"), "\(mode): \(result.standardOutput)")
            #expect(!result.standardOutput.contains("would run:"), "\(mode): \(result.standardOutput)")
            #expect(!result.standardOutput.contains("would generate"), "\(mode): \(result.standardOutput)")
        }
    }

    /// `--build-only` launches nothing, so it still builds under the request.
    @Test func buildOnlyStillBuildsUnderTheRequest() async throws {
        // Arrange
        let stage = try Self.stage()

        // Act
        let result = try await Self.dryRun(["gui-automation", "--build-only"], in: stage, screen: "builtin")

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(!result.standardOutput.contains(Self.skipLine))
        #expect(result.standardOutput.contains(" build-for-testing"))
    }

    /// Without the request both modes call `xcodebuild test`, and pass on a value of the variable that does not ask
    /// for the built-in display beside their own variables.
    @Test func bothModesTestAndPassTheRunsValueOnWithoutTheRequest() async throws {
        // Arrange
        let stage = try Self.stage()

        // Act
        let notify = try await Self.dryRun(["gui-notify", "--banner", "Hello", "--app", stage.app], in: stage, screen: "main")
        let automation = try await Self.dryRun(["gui-automation", "--app", stage.app], in: stage, screen: "main")

        // Assert
        #expect(notify.status == 0 && automation.status == 0, "\(notify.standardError) \(automation.standardError)")
        #expect(notify.standardOutput.contains(" test -only-testing:FabricXCUITests/NotificationClickUITests"))
        #expect(automation.standardOutput.contains(" test -only-testing:FabricXCUITests/FabricAppUITests"))
        #expect(notify.standardOutput.contains(" TEST_RUNNER_FABRIC_WINDOW_SCREEN=main "))
        #expect(notify.standardOutput.contains(" TEST_RUNNER_FABRIC_XCUI_BUNDLE_ID=app.fabric.mac.screen-test "))
        #expect(automation.standardOutput.contains(" TEST_RUNNER_FABRIC_WINDOW_SCREEN=main "))
    }

    /// Without the variable neither mode names it, and both test.
    @Test func neitherModePassesARequestTheRunDidNotMake() async throws {
        // Arrange
        let stage = try Self.stage()

        // Act
        let notify = try await Self.dryRun(["gui-notify", "--banner", "Hello", "--app", stage.app], in: stage, screen: nil)
        let automation = try await Self.dryRun(["gui-automation", "--app", stage.app], in: stage, screen: nil)

        // Assert
        #expect(notify.status == 0 && automation.status == 0)
        #expect(notify.standardOutput.contains(" test -only-testing:") && automation.standardOutput.contains(" test -only-testing:"))
        #expect(!notify.standardOutput.contains("FABRIC_WINDOW_SCREEN"))
        #expect(!automation.standardOutput.contains("FABRIC_WINDOW_SCREEN"))
    }

    /// A scratch folder with stand-in tools and a bundle that has an Info.plist naming its identifier.
    private struct Stage {
        /// The stand-in tools.
        let tools: URL
        /// The bundle's path.
        let app: String
    }

    /// Makes the stand-in `xcode-select` (which names a developer directory inside Xcode.app), `xcodebuild` (which must
    /// never run in a dry run, so it fails) and the bundle.
    private static func stage() throws -> Stage {
        let scratch = try Tooling.makeScratchDirectory()
        let tools = scratch.appending(path: "tools", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
        let scripts = [
            "xcode-select": "#!/bin/sh\necho /Applications/Xcode.app/Contents/Developer\n",
            "xcodebuild": "#!/bin/sh\necho 'xcodebuild ran in a dry run' >&2\nexit 1\n",
        ]
        for (name, text) in scripts {
            let url = tools.appending(path: name)
            try text.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path(percentEncoded: false))
        }
        let app = scratch.appending(path: "Fabric.app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: app.appending(path: "Contents/MacOS"), withIntermediateDirectories: true)
        let plist = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "app.fabric.mac.screen-test"], format: .xml, options: 0)
        try plist.write(to: app.appending(path: "Contents/Info.plist"))
        return Stage(tools: tools, app: app.path(percentEncoded: false))
    }

    /// Runs the script with `arguments` and `--dry-run`, the stand-ins first on `PATH`, and the run's
    /// `FABRIC_WINDOW_SCREEN` set to `screen` (unset when nil, whatever this process's environment says).
    private static func dryRun(_ arguments: [String], in stage: Stage, screen: String?) async throws -> ProcessResult {
        var base = ProcessInfo.processInfo.environment
        base["FABRIC_WINDOW_SCREEN"] = nil
        var environment = ["PATH": stage.tools.path(percentEncoded: false) + ":/usr/bin:/bin"]
        if let screen {
            environment["FABRIC_WINDOW_SCREEN"] = screen
        }
        return try await Tooling.run(Tooling.script("gui-automation.sh"), arguments: arguments + ["--dry-run"], environment: environment, inheriting: base)
    }
}
