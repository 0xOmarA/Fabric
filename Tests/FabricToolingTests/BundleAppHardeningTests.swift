import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/bundle.sh`'s hardened runtime for the `Fabric` executable (backbone 1.4, CR-W12-58, CR-W12-88): an app
/// signed with the identity gets `--options runtime` and exactly the entitlements of `Packaging/Fabric.entitlements`,
/// an ad-hoc unit-test bundle's app gets neither, and the post-signing check refuses an identity-signed app without the
/// runtime or with entitlements other than the file's (disable-library-validation among them, which probe AA-P5 showed
/// the re-signed WebRTC framework does not need).
///
/// The tests run the script's own `sign_bundle` and `check_app_hardening` functions, extracted from the script, on
/// scratch bundles signed ad hoc (no test here can use the owner's identity); the identity-signed case is reached
/// through a `codesign` stand-in that records its arguments, and the check through ad-hoc signatures read with
/// `ACCEPT_ADHOC` off, which is what the check sees for an identity-signed app.
@Suite(.scratchDirectory)
struct BundleAppHardeningTests {
    /// Signed with the identity, the app's `codesign` call carries the hardened runtime and the entitlements file, and
    /// the framework's call carries neither; signed ad hoc for a unit-test bundle, the app's call carries neither.
    @Test func identitySigningHardensTheAppAndAdHocSigningDoesNot() throws {
        // Arrange
        let scratch = try Tooling.makeScratchDirectory()
        let app = try Self.appWithFramework(in: scratch)
        let script = try Self.signScript(in: scratch)
        let entitlements = Self.entitlementsFile.path(percentEncoded: false)
        let path = app.path(percentEncoded: false)

        // Act
        let identity = try Self.signCalls(app, mode: "identity", script: script, in: scratch)
        let adHoc = try Self.signCalls(app, mode: "adhoc", script: script, in: scratch)

        // Assert
        #expect(identity.count == 2 && adHoc.count == 2)
        #expect(identity.first?.contains("WebRTC.framework") == true)
        #expect(identity.first?.contains("--options") == false)
        #expect(
            identity.last
                == "--force --sign SHA --identifier \(Self.identifier) --options runtime --entitlements \(entitlements) --timestamp=none \(path)")
        #expect(adHoc.last == "--force --sign - --identifier \(Self.identifier) --timestamp=none \(path)")
    }

    /// An app hardened with exactly the entitlements file passes the check.
    @Test func appHardenedWithExactlyTheEntitlementsFilePasses() throws {
        // Arrange
        let scratch = try Tooling.makeScratchDirectory()
        let script = try Self.checkScript(in: scratch)
        let app = try Self.signedApp(in: scratch, named: "Hardened", options: ["--options", "runtime", "--entitlements", Self.entitlementsPath])

        // Act
        let checked = try Self.check(app, with: script, acceptAdHoc: false)

        // Assert
        #expect(checked.status == 0, "\(checked.standardError)")
    }

    /// An app with the entitlements but without the hardened runtime is refused for the missing runtime.
    @Test func appWithoutTheHardenedRuntimeIsRefused() throws {
        // Arrange
        let scratch = try Tooling.makeScratchDirectory()
        let script = try Self.checkScript(in: scratch)
        let app = try Self.signedApp(in: scratch, named: "Soft", options: ["--entitlements", Self.entitlementsPath])

        // Act
        let checked = try Self.check(app, with: script, acceptAdHoc: false)

        // Assert
        #expect(checked.status == 1)
        #expect(checked.standardError.contains("Soft.app/ lacks the hardened runtime"), "\(checked.standardError)")
    }

    /// A hardened app whose entitlements add disable-library-validation is refused for entitlements that differ from
    /// the file's.
    @Test func appWithLibraryValidationDisabledIsRefused() throws {
        // Arrange
        let scratch = try Tooling.makeScratchDirectory()
        let script = try Self.checkScript(in: scratch)
        let widened = try Self.entitlements(addingLibraryValidationTo: scratch)
        let app = try Self.signedApp(in: scratch, named: "Wider", options: ["--options", "runtime", "--entitlements", widened.path(percentEncoded: false)])

        // Act
        let checked = try Self.check(app, with: script, acceptAdHoc: false)

        // Assert
        #expect(checked.status == 1)
        #expect(checked.standardError.contains("disable-library-validation"), "\(checked.standardError)")
        #expect(checked.standardError.contains("differ from those of"), "\(checked.standardError)")
    }

    /// A hardened app without entitlements is refused, because a hardened process is denied the microphone, camera
    /// and location without them.
    @Test func hardenedAppWithoutEntitlementsIsRefused() throws {
        // Arrange
        let scratch = try Tooling.makeScratchDirectory()
        let script = try Self.checkScript(in: scratch)
        let app = try Self.signedApp(in: scratch, named: "Bare", options: ["--options", "runtime"])

        // Act
        let checked = try Self.check(app, with: script, acceptAdHoc: false)

        // Assert
        #expect(checked.status == 1)
        #expect(checked.standardError.contains("carries no entitlements"), "\(checked.standardError)")
    }

    /// A unit-test bundle's ad-hoc app passes without the hardened runtime, and is refused with it, because an ad-hoc
    /// hardened process cannot load its ad-hoc WebRTC framework.
    @Test func adHocTestBundleAppMustNotBeHardened() throws {
        // Arrange
        let scratch = try Tooling.makeScratchDirectory()
        let script = try Self.checkScript(in: scratch)
        let plain = try Self.signedApp(in: scratch, named: "Plain", options: [])
        let hardened = try Self.signedApp(in: scratch, named: "Hardened", options: ["--options", "runtime"])

        // Act
        let accepted = try Self.check(plain, with: script, acceptAdHoc: true)
        let refused = try Self.check(hardened, with: script, acceptAdHoc: true)

        // Assert
        #expect(accepted.status == 0, "\(accepted.standardError)")
        #expect(refused.status == 1)
        #expect(refused.standardError.contains("is ad-hoc signed with the hardened runtime"), "\(refused.standardError)")
    }

    /// The identifier of every scratch bundle of this suite.
    private static let identifier = "org.fabric.tooling.hardening"

    /// The checked-in entitlements file `bundle.sh` signs the app with.
    private static let entitlementsFile = Tooling.repositoryRoot.appending(path: "Packaging/Fabric.entitlements")

    /// Its path.
    private static var entitlementsPath: String {
        entitlementsFile.path(percentEncoded: false)
    }

    /// A `<name>.app` whose executable is a copy of `/usr/bin/true`, with the `Info.plist` `codesign` needs to sign it
    /// as a bundle.
    private static func app(in folder: URL, named name: String) throws -> URL {
        let app = folder.appending(path: "\(name).app", directoryHint: .isDirectory)
        let executables = app.appending(path: "Contents/MacOS", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: executables, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(filePath: "/usr/bin/true"), to: executables.appending(path: "Fabric"))
        let plist = ["CFBundleIdentifier": identifier, "CFBundleExecutable": "Fabric", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: app.appending(path: "Contents/Info.plist"))
        return app
    }

    /// An app with an empty `Contents/Frameworks/WebRTC.framework` folder, which `sign_bundle` signs first.
    private static func appWithFramework(in folder: URL) throws -> URL {
        let app = try app(in: folder, named: "Framed")
        let framework = app.appending(path: "Contents/Frameworks/WebRTC.framework", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: framework, withIntermediateDirectories: true)
        return app
    }

    /// An app signed ad hoc as `identifier` with the extra `codesign` options.
    private static func signedApp(in folder: URL, named name: String, options: [String]) throws -> URL {
        let app = try app(in: folder, named: name)
        let signed = try Tooling.run(
            URL(filePath: "/usr/bin/codesign"),
            arguments: ["--force", "--sign", "-", "--identifier", identifier] + options + [app.path(percentEncoded: false)])
        guard signed.status == 0 else {
            throw ToolingError.scratchSetupFailed("codesign failed: \(signed.standardError)")
        }
        return app
    }

    /// A copy of the entitlements file with `com.apple.security.cs.disable-library-validation` added.
    private static func entitlements(addingLibraryValidationTo folder: URL) throws -> URL {
        let url = folder.appending(path: "widened.entitlements")
        try FileManager.default.copyItem(at: entitlementsFile, to: url)
        let edited = try Tooling.run(
            URL(filePath: "/usr/bin/plutil"),
            arguments: ["-replace", "com\\.apple\\.security\\.cs\\.disable-library-validation", "-bool", "true", url.path(percentEncoded: false)])
        guard edited.status == 0 else {
            throw ToolingError.scratchSetupFailed("plutil failed: \(edited.standardError)")
        }
        return url
    }

    /// The lines of `bundle.sh`'s functions `names`, extracted from the script.
    private static func functions(_ names: [String]) throws -> [String] {
        let lines = try String(contentsOf: Tooling.script("bundle.sh"), encoding: .utf8).components(separatedBy: "\n")
        var extracted: [String] = []
        for name in names {
            let start = try #require(lines.firstIndex(of: "\(name)() {"))
            let end = try #require(lines[start...].firstIndex(of: "}"))
            extracted += lines[start...end]
        }
        return extracted
    }

    /// A script that runs `sign_bundle` on `$1` in signing mode `$2` with a `codesign` stand-in that appends each
    /// call's arguments as one line to `$3`.
    private static func signScript(in folder: URL) throws -> URL {
        var script = [
            "fail() { echo \"bundle.sh: $*\" >&2; exit 1; }",
            "codesign() { echo \"$*\" >> \"$CALLS\"; }",
            "ENTITLEMENTS='\(entitlementsFile.path(percentEncoded: false))'",
            "SIGNING_SHA1=SHA",
            "SIGN_MODE=\"$2\"",
            "CALLS=\"$3\"",
        ]
        script += try functions(["sign_bundle"])
        script.append("sign_bundle \"$1\" \(identifier)")
        let url = folder.appending(path: "sign-app.sh")
        try script.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// The `codesign` calls `sign_bundle` makes for `app` in `mode`, one argument line per call.
    private static func signCalls(_ app: URL, mode: String, script: URL, in folder: URL) throws -> [String] {
        let calls = folder.appending(path: "calls-\(mode)")
        let arguments = [script.path(percentEncoded: false), app.path(percentEncoded: false), mode, calls.path(percentEncoded: false)]
        let run = try Tooling.run(URL(filePath: "/bin/bash"), arguments: arguments)
        guard run.status == 0 else {
            throw ToolingError.scratchSetupFailed("sign_bundle failed: \(run.standardError)")
        }
        return try String(contentsOf: calls, encoding: .utf8).split(separator: "\n").map(String.init)
    }

    /// A script that runs `check_app_hardening` on `$1` with `ACCEPT_ADHOC` set to `$2`.
    private static func checkScript(in folder: URL) throws -> URL {
        var script = [
            "fail() { echo \"bundle.sh: $*\" >&2; exit 1; }",
            "ENTITLEMENTS='\(entitlementsFile.path(percentEncoded: false))'",
            "ACCEPT_ADHOC=\"$2\"",
        ]
        script += try functions(["check_app_hardening"])
        script.append("check_app_hardening \"$1\"")
        let url = folder.appending(path: "check-app.sh")
        try script.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// Runs the extracted check on `app` as a unit-test bundle (`acceptAdHoc`) or any other bundle.
    private static func check(_ app: URL, with script: URL, acceptAdHoc: Bool) throws -> ProcessResult {
        try Tooling.run(
            URL(filePath: "/bin/bash"), arguments: [script.path(percentEncoded: false), app.path(percentEncoded: false), acceptAdHoc ? "1" : "0"])
    }
}
