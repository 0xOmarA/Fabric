import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/bundle.sh`'s check of the agent-access helper (AA 3.2): `Contents/Helpers/fabric-mcp` is signed as
/// `<identifier>.mcp` with the hardened runtime, and its designated requirement is checked as the app's is, which for a
/// unit-test bundle signed ad hoc means a `cdhash` requirement is accepted, exactly as it is for the app. The audit
/// bundle of BB-A17 is such a bundle, so a check that refused an ad-hoc helper failed every secrets audit.
@Suite(.scratchDirectory)
struct BundleHelperSigningTests {
    /// A unit-test bundle's helper signed ad hoc with the hardened runtime (`flags=0x10002(adhoc,runtime)`, a
    /// requirement naming only its cdhash) passes; the same helper in a bundle that must carry a stable identity is
    /// refused for its cdhash; an ad-hoc helper without the hardened runtime is refused even in a unit-test bundle.
    @Test func adHocHelperIsAcceptedOnlyInATestBundleAndOnlyWithTheHardenedRuntime() async throws {
        // Arrange
        let scratch = try Tooling.makeScratchDirectory()
        let hardened = try await Self.bundleWithHelper(in: scratch, named: "Hardened", options: ["--options", "runtime"])
        let soft = try await Self.bundleWithHelper(in: scratch, named: "Soft", options: [])
        let check = try Self.checkScript(in: scratch)

        // Act
        let testBundle = try await Self.verify(hardened, with: check, acceptAdHoc: true)
        let stableBundle = try await Self.verify(hardened, with: check, acceptAdHoc: false)
        let notHardened = try await Self.verify(soft, with: check, acceptAdHoc: true)

        // Assert
        #expect(testBundle.status == 0, "\(testBundle.standardError)")
        #expect(testBundle.standardError.contains("is ad-hoc signed, accepted for a unit-test bundle"))
        #expect(stableBundle.status == 1)
        #expect(stableBundle.standardError.contains("contains a cdhash"), "\(stableBundle.standardError)")
        #expect(notHardened.status == 1)
        #expect(notHardened.standardError.contains("lacks the hardened runtime"), "\(notHardened.standardError)")
    }

    /// The identifier every scratch bundle of this suite uses.
    private static let identifier = "org.fabric.tooling.helpercheck"

    /// A `<name>.app` whose `Contents/Helpers/fabric-mcp` is a copy of `/bin/echo` signed ad hoc as
    /// `<identifier>.mcp` with the extra `codesign` options.
    private static func bundleWithHelper(in folder: URL, named name: String, options: [String]) async throws -> URL {
        let app = folder.appending(path: "\(name).app", directoryHint: .isDirectory)
        let helpers = app.appending(path: "Contents/Helpers", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: helpers, withIntermediateDirectories: true)
        let helper = helpers.appending(path: "fabric-mcp", directoryHint: .notDirectory)
        try FileManager.default.copyItem(at: URL(filePath: "/bin/echo"), to: helper)
        let signed = try await Tooling.run(
            URL(filePath: "/usr/bin/codesign"),
            arguments: ["--force", "--sign", "-", "--identifier", identifier + ".mcp"] + options + [helper.path(percentEncoded: false)])
        guard signed.status == 0 else {
            throw ToolingError.scratchSetupFailed("codesign failed: \(signed.standardError)")
        }
        return app
    }

    /// Runs the extracted check on `app` with `ACCEPT_ADHOC` set as a unit-test bundle (1) or any other bundle (0).
    private static func verify(_ app: URL, with script: URL, acceptAdHoc: Bool) async throws -> ProcessResult {
        try await Tooling.run(
            URL(filePath: "/bin/bash"),
            arguments: [script.path(percentEncoded: false), app.path(percentEncoded: false), identifier, acceptAdHoc ? "1" : "0"])
    }

    /// A script that runs `bundle.sh`'s own `check_requirement` and `verify_helper` (extracted from the script, so the
    /// test checks the functions `verify_bundle` calls) with a named signing identity that no ad-hoc signature carries,
    /// and no way to resolve another.
    private static func checkScript(in folder: URL) throws -> URL {
        let bundle = try String(contentsOf: Tooling.script("bundle.sh"), encoding: .utf8)
        let lines = bundle.components(separatedBy: "\n")
        var script = [
            "fail() { echo \"bundle.sh: $*\" >&2; exit 1; }",
            "resolve_identity() { fail \"no signing identity in this test\"; }",
            try #require(lines.first { $0.hasPrefix("DEVELOPER_MARKER=") }),
            "SIGNING_NAME='Apple Development: Tooling Test (TOOLING01)'",
            "ACCEPT_ADHOC=\"$3\"",
        ]
        for function in ["check_requirement", "verify_helper"] {
            let start = try #require(lines.firstIndex(of: "\(function)() {"))
            let end = try #require(lines[start...].firstIndex(of: "}"))
            script += lines[start...end]
        }
        script.append("verify_helper \"$1\" \"$2\"")
        let url = folder.appending(path: "check-helper.sh")
        try script.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}
