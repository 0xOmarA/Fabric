import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/bundle.sh`'s hardened runtime for the `Fabric` executable (backbone 1.4, CR-W12-58, CR-W12-88): an app
/// signed with the identity gets `--options runtime` and exactly the entitlements of `Packaging/Fabric.entitlements`,
/// an ad-hoc unit-test bundle's app gets neither, and the post-signing check refuses an identity-signed app without the
/// runtime or with entitlements other than the file's (disable-library-validation among them, which probe AA-P5 showed
/// the re-signed WebRTC framework does not need). A debuggable `gui` bundle (`--debuggable`, which BB-A28's bundle
/// variant runs on so `heap` and `sample` can read its agent) adds exactly `get-task-allow`, which every other bundle
/// is refused.
///
/// The tests run the script's own `app_entitlements_json`, `sign_bundle` and `check_app_hardening` functions,
/// extracted from the script, on scratch bundles signed ad hoc (no test here can use the owner's identity); the
/// identity-signed case is reached through a `codesign` stand-in that records its arguments, and the check through
/// ad-hoc signatures read with `ACCEPT_ADHOC` off, which is what the check sees for an identity-signed app. The
/// `--debuggable` refusals run the script itself, with an `Identity.plist` no keychain lists, so a run that got past a
/// refusal would stop at the identity check before building anything.
@Suite(.scratchDirectory)
struct BundleAppHardeningTests {
    /// Signed with the identity, the app's `codesign` call carries the hardened runtime and the entitlements file, and
    /// the framework's call carries neither; signed ad hoc for a unit-test bundle, the app's call carries neither.
    @Test func identitySigningHardensTheAppAndAdHocSigningDoesNot() async throws {
        // Arrange
        let scratch = try Tooling.makeScratchDirectory()
        let app = try Self.appWithFramework(in: scratch)
        let script = try Self.signScript(in: scratch)
        let entitlements = Self.entitlementsFile.path(percentEncoded: false)
        let path = app.path(percentEncoded: false)

        // Act
        let identity = try await Self.signCalls(app, mode: "identity", script: script, in: scratch).calls
        let adHoc = try await Self.signCalls(app, mode: "adhoc", script: script, in: scratch).calls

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
    @Test func appHardenedWithExactlyTheEntitlementsFilePasses() async throws {
        // Arrange
        let scratch = try Tooling.makeScratchDirectory()
        let script = try Self.checkScript(in: scratch)
        let app = try await Self.signedApp(in: scratch, named: "Hardened", options: ["--options", "runtime", "--entitlements", Self.entitlementsPath])

        // Act
        let checked = try await Self.check(app, with: script, acceptAdHoc: false)

        // Assert
        #expect(checked.status == 0, "\(checked.standardError)")
    }

    /// An app with the entitlements but without the hardened runtime is refused for the missing runtime.
    @Test func appWithoutTheHardenedRuntimeIsRefused() async throws {
        // Arrange
        let scratch = try Tooling.makeScratchDirectory()
        let script = try Self.checkScript(in: scratch)
        let app = try await Self.signedApp(in: scratch, named: "Soft", options: ["--entitlements", Self.entitlementsPath])

        // Act
        let checked = try await Self.check(app, with: script, acceptAdHoc: false)

        // Assert
        #expect(checked.status == 1)
        #expect(checked.standardError.contains("Soft.app/ lacks the hardened runtime"), "\(checked.standardError)")
    }

    /// A hardened app whose entitlements add disable-library-validation is refused for entitlements that differ from
    /// the file's.
    @Test func appWithLibraryValidationDisabledIsRefused() async throws {
        // Arrange
        let scratch = try Tooling.makeScratchDirectory()
        let script = try Self.checkScript(in: scratch)
        let widened = try await Self.entitlements(addingLibraryValidationTo: scratch)
        let app = try await Self.signedApp(in: scratch, named: "Wider", options: ["--options", "runtime", "--entitlements", widened.path(percentEncoded: false)])

        // Act
        let checked = try await Self.check(app, with: script, acceptAdHoc: false)

        // Assert
        #expect(checked.status == 1)
        #expect(checked.standardError.contains("disable-library-validation"), "\(checked.standardError)")
        #expect(checked.standardError.contains("differ from those of"), "\(checked.standardError)")
    }

    /// A hardened app without entitlements is refused, because a hardened process is denied the microphone, camera
    /// and location without them.
    @Test func hardenedAppWithoutEntitlementsIsRefused() async throws {
        // Arrange
        let scratch = try Tooling.makeScratchDirectory()
        let script = try Self.checkScript(in: scratch)
        let app = try await Self.signedApp(in: scratch, named: "Bare", options: ["--options", "runtime"])

        // Act
        let checked = try await Self.check(app, with: script, acceptAdHoc: false)

        // Assert
        #expect(checked.status == 1)
        #expect(checked.standardError.contains("carries no entitlements"), "\(checked.standardError)")
    }

    /// A unit-test bundle's ad-hoc app passes without the hardened runtime, and is refused with it, because an ad-hoc
    /// hardened process cannot load its ad-hoc WebRTC framework.
    @Test func adHocTestBundleAppMustNotBeHardened() async throws {
        // Arrange
        let scratch = try Tooling.makeScratchDirectory()
        let script = try Self.checkScript(in: scratch)
        let plain = try await Self.signedApp(in: scratch, named: "Plain", options: [])
        let hardened = try await Self.signedApp(in: scratch, named: "Hardened", options: ["--options", "runtime"])

        // Act
        let accepted = try await Self.check(plain, with: script, acceptAdHoc: true)
        let refused = try await Self.check(hardened, with: script, acceptAdHoc: true)

        // Assert
        #expect(accepted.status == 0, "\(accepted.standardError)")
        #expect(refused.status == 1)
        #expect(refused.standardError.contains("is ad-hoc signed with the hardened runtime"), "\(refused.standardError)")
    }

    /// Signed with the identity for a debuggable `gui` bundle, the app's `codesign` call carries the hardened runtime
    /// and an entitlements file holding exactly the checked-in file's entitlements plus `get-task-allow`, and that
    /// file is gone once the call returns.
    @Test func debuggableSigningAddsOnlyGetTaskAllowInAFileThatIsRemoved() async throws {
        // Arrange
        let scratch = try Tooling.makeScratchDirectory()
        let app = try Self.appWithFramework(in: scratch)
        let script = try Self.signScript(in: scratch)
        let temporary = try Tooling.makeScratchDirectory()
        let path = app.path(percentEncoded: false)
        let expected = try Self.entitlementFlags(adding: Self.getTaskAllow)

        // Act
        let signed = try await Self.signCalls(app, mode: "identity", debuggable: true, script: script, in: scratch, temporary: temporary)

        // Assert
        let call = try #require(signed.calls.last)
        #expect(signed.calls.count == 2)
        #expect(call.hasPrefix("--force --sign SHA --identifier \(Self.identifier) --options runtime --entitlements \(temporary.path(percentEncoded: false))"))
        #expect(call.hasSuffix(" --timestamp=none \(path)"))
        #expect(signed.granted == [expected])
        #expect(try FileManager.default.contentsOfDirectory(atPath: temporary.path(percentEncoded: false)).isEmpty)
    }

    /// A hardened app whose entitlements add `get-task-allow` is refused unless the check is for a debuggable `gui`
    /// bundle, where exactly that set passes and the plain file's set is refused for the missing `get-task-allow`.
    @Test func getTaskAllowPassesOnlyTheDebuggableCheck() async throws {
        // Arrange
        let scratch = try Tooling.makeScratchDirectory()
        let script = try Self.checkScript(in: scratch)
        let widened = try await Self.entitlements(adding: Self.getTaskAllow, in: scratch)
        let debuggable = try await Self.signedApp(
            in: scratch, named: "Debuggable", options: ["--options", "runtime", "--entitlements", widened.path(percentEncoded: false)])
        let plain = try await Self.signedApp(in: scratch, named: "Plain", options: ["--options", "runtime", "--entitlements", Self.entitlementsPath])

        // Act
        let production = try await Self.check(debuggable, with: script, acceptAdHoc: false)
        let accepted = try await Self.check(debuggable, with: script, acceptAdHoc: false, debuggable: true)
        let missing = try await Self.check(plain, with: script, acceptAdHoc: false, debuggable: true)

        // Assert
        #expect(production.status == 1)
        #expect(production.standardError.contains(Self.getTaskAllow), "\(production.standardError)")
        #expect(production.standardError.contains("differ from those of \(Self.entitlementsPath) {"), "\(production.standardError)")
        #expect(accepted.status == 0, "\(accepted.standardError)")
        #expect(missing.status == 1)
        #expect(missing.standardError.contains("differ from those of \(Self.entitlementsPath) plus get-task-allow"), "\(missing.standardError)")
    }

    /// `--debuggable` is refused before anything is built or signed for a production assembly, another suite's, a
    /// `gui` assembly that also builds the audit bundle, and `sign` or `verify` of a bundle whose `Info.plist` names
    /// no `gui` suite; `verify` of an unsigned `gui` bundle gets past the refusal to the signature checks, which reject
    /// it.
    @Test func debuggableIsRefusedForProductionAuditAndOtherSuiteBundles() async throws {
        // Arrange
        let scratch = try Tooling.makeScratchDirectory()
        let output = scratch.appending(path: "output", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let unlisted = try Self.identityPlist(in: scratch)
        let production = try Self.app(in: scratch, named: "Production")
        let keychain = try Self.app(in: scratch, named: "Keychain", suite: "keychain")
        let gui = try Self.app(in: scratch, named: "Gui", suite: "gui")
        let common = ["--identity-plist", unlisted.path(percentEncoded: false)]
        let assembly = ["--output", output.path(percentEncoded: false), "--debuggable"] + common

        // Act
        let refused = try await [
            Self.bundleScript(assembly), Self.bundleScript(["--suite", "keychain"] + assembly), Self.bundleScript(["--suite", "gui", "--audit"] + assembly),
            Self.bundleScript(["sign", production.path(percentEncoded: false), "--debuggable"] + common),
            Self.bundleScript(["verify", keychain.path(percentEncoded: false), "--debuggable"] + common),
        ]
        let admitted = try await Self.bundleScript(["verify", gui.path(percentEncoded: false), "--debuggable"] + common)

        // Assert
        #expect(refused.map(\.status) == [1, 1, 1, 1, 1])
        #expect(refused.allSatisfy { $0.standardError.contains("--debuggable is for gui-suite bundles only") }, "\(refused.map(\.standardError))")
        #expect(admitted.status == 1)
        #expect(!admitted.standardError.contains("--debuggable"), "\(admitted.standardError)")
        #expect(admitted.standardError.contains("codesign --verify --deep --strict rejects"), "\(admitted.standardError)")
        #expect(try FileManager.default.contentsOfDirectory(atPath: output.path(percentEncoded: false)).isEmpty)
    }

    /// The identifier of every scratch bundle of this suite.
    private static let identifier = "org.fabric.tooling.hardening"

    /// The entitlement a debuggable `gui` bundle adds.
    private static let getTaskAllow = "com.apple.security.get-task-allow"

    /// The checked-in entitlements file `bundle.sh` signs the app with.
    private static let entitlementsFile = Tooling.repositoryRoot.appending(path: "Packaging/Fabric.entitlements")

    /// Its path.
    private static var entitlementsPath: String {
        entitlementsFile.path(percentEncoded: false)
    }

    /// A `<name>.app` whose executable is a copy of `/usr/bin/true`, with the `Info.plist` `codesign` needs to sign it
    /// as a bundle, naming `suite` as its `FabricTestSuite` when one is given.
    private static func app(in folder: URL, named name: String, suite: String? = nil) throws -> URL {
        let app = folder.appending(path: "\(name).app", directoryHint: .isDirectory)
        let executables = app.appending(path: "Contents/MacOS", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: executables, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(filePath: "/usr/bin/true"), to: executables.appending(path: "Fabric"))
        var plist = ["CFBundleIdentifier": identifier, "CFBundleExecutable": "Fabric", "CFBundlePackageType": "APPL"]
        if let suite {
            plist["FabricTestSuite"] = suite
        }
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
    private static func signedApp(in folder: URL, named name: String, options: [String]) async throws -> URL {
        let app = try app(in: folder, named: name)
        let signed = try await Tooling.run(
            URL(filePath: "/usr/bin/codesign"),
            arguments: ["--force", "--sign", "-", "--identifier", identifier] + options + [app.path(percentEncoded: false)])
        guard signed.status == 0 else {
            throw ToolingError.scratchSetupFailed("codesign failed: \(signed.standardError)")
        }
        return app
    }

    /// A copy of the entitlements file with `com.apple.security.cs.disable-library-validation` added.
    private static func entitlements(addingLibraryValidationTo folder: URL) async throws -> URL {
        try await entitlements(adding: "com.apple.security.cs.disable-library-validation", in: folder)
    }

    /// A copy of the entitlements file with the entitlement `key` added, set to `true`.
    private static func entitlements(adding key: String, in folder: URL) async throws -> URL {
        let url = folder.appending(path: "widened-\(key).entitlements")
        try FileManager.default.copyItem(at: entitlementsFile, to: url)
        let edited = try await Tooling.run(
            URL(filePath: "/usr/bin/plutil"),
            arguments: ["-replace", key.replacing(".", with: "\\."), "-bool", "true", url.path(percentEncoded: false)])
        guard edited.status == 0 else {
            throw ToolingError.scratchSetupFailed("plutil failed: \(edited.standardError)")
        }
        return url
    }

    /// The checked-in entitlements file's flags with `key` added, set to `true`.
    private static func entitlementFlags(adding key: String) throws -> [String: Bool] {
        let flags = try PropertyListDecoder().decode([String: Bool].self, from: Data(contentsOf: entitlementsFile))
        return flags.merging([key: true]) { _, added in added }
    }

    /// An `Identity.plist` naming a fingerprint no keychain lists, so a run that got past a refusal would stop at the
    /// identity check before building anything.
    private static func identityPlist(in folder: URL) throws -> URL {
        let url = folder.appending(path: "Identity.plist")
        try PropertyListSerialization.data(fromPropertyList: ["SigningIdentity": String(repeating: "0", count: 40)], format: .xml, options: 0)
            .write(to: url)
        return url
    }

    /// Runs `scripts/bundle.sh` itself with `arguments`.
    private static func bundleScript(_ arguments: [String]) async throws -> ProcessResult {
        try await Tooling.run(URL(filePath: "/bin/bash"), arguments: [Tooling.script("bundle.sh").path(percentEncoded: false)] + arguments)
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

    /// A script that runs `sign_bundle` on `$1` in signing mode `$2`, debuggable when `$4` is 1, with a `codesign`
    /// stand-in that appends each call's arguments as one line to `$3` and the entitlements file a call names, as
    /// sorted JSON, to `$5` while the file still exists.
    private static func signScript(in folder: URL) throws -> URL {
        var script = [
            "fail() { echo \"bundle.sh: $*\" >&2; exit 1; }",
            "codesign() {",
            "  echo \"$*\" >> \"$CALLS\"",
            "  local previous=\"\" argument",
            "  for argument in \"$@\"; do",
            "    if [[ \"$previous\" == --entitlements ]]; then plutil -convert json -o - \"$argument\" | jq -S -c . >> \"$GRANTED\"; fi",
            "    previous=\"$argument\"",
            "  done",
            "  return 0",
            "}",
            "ENTITLEMENTS='\(entitlementsFile.path(percentEncoded: false))'",
            "SIGNING_SHA1=SHA",
            "SIGN_MODE=\"$2\"",
            "CALLS=\"$3\"",
            "DEBUGGABLE=\"$4\"",
            "GRANTED=\"$5\"",
        ]
        script += try functions(["app_entitlements_json", "sign_bundle"])
        script.append("sign_bundle \"$1\" \(identifier)")
        let url = folder.appending(path: "sign-app.sh")
        try script.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// The `codesign` calls `sign_bundle` makes for `app` in `mode`, one argument line per call, and the entitlement
    /// flags of each entitlements file a call named, with `temporary` as the script's `TMPDIR`.
    private static func signCalls(
        _ app: URL, mode: String, debuggable: Bool = false, script: URL, in folder: URL, temporary: URL? = nil
    ) async throws -> SignCalls {
        let suffix = debuggable ? "\(mode)-debuggable" : mode
        let calls = folder.appending(path: "calls-\(suffix)")
        let granted = folder.appending(path: "granted-\(suffix)")
        try Data().write(to: granted)
        let arguments = [
            script.path(percentEncoded: false), app.path(percentEncoded: false), mode, calls.path(percentEncoded: false), debuggable ? "1" : "0",
            granted.path(percentEncoded: false),
        ]
        let environment = temporary.map { ["TMPDIR": $0.path(percentEncoded: false)] } ?? [:]
        let run = try await Tooling.run(URL(filePath: "/bin/bash"), arguments: arguments, environment: environment)
        guard run.status == 0 else {
            throw ToolingError.scratchSetupFailed("sign_bundle failed: \(run.standardError)")
        }
        let flags = try String(contentsOf: granted, encoding: .utf8).split(separator: "\n").map {
            try JSONDecoder().decode([String: Bool].self, from: Data($0.utf8))
        }
        return SignCalls(calls: try String(contentsOf: calls, encoding: .utf8).split(separator: "\n").map(String.init), granted: flags)
    }

    /// A script that runs `check_app_hardening` on `$1` with `ACCEPT_ADHOC` set to `$2` and `DEBUGGABLE` to `$3`.
    private static func checkScript(in folder: URL) throws -> URL {
        var script = [
            "fail() { echo \"bundle.sh: $*\" >&2; exit 1; }",
            "ENTITLEMENTS='\(entitlementsFile.path(percentEncoded: false))'",
            "ACCEPT_ADHOC=\"$2\"",
            "DEBUGGABLE=\"$3\"",
        ]
        script += try functions(["app_entitlements_json", "check_app_hardening"])
        script.append("check_app_hardening \"$1\"")
        let url = folder.appending(path: "check-app.sh")
        try script.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// Runs the extracted check on `app` as a unit-test bundle (`acceptAdHoc`) or any other bundle, as a debuggable
    /// `gui` bundle when `debuggable`.
    private static func check(_ app: URL, with script: URL, acceptAdHoc: Bool, debuggable: Bool = false) async throws -> ProcessResult {
        try await Tooling.run(
            URL(filePath: "/bin/bash"),
            arguments: [script.path(percentEncoded: false), app.path(percentEncoded: false), acceptAdHoc ? "1" : "0", debuggable ? "1" : "0"])
    }
}

/// What `sign_bundle` asked of the `codesign` stand-in.
private struct SignCalls {
    /// Each call's arguments, one line per call.
    let calls: [String]
    /// The entitlement flags of each entitlements file a call named, read while the call ran.
    let granted: [[String: Bool]]
}
