import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// A real bundle (one without `--suite`) is never assembled under a default channel. Every build the owner has is the
/// release channel; one cut as Fabric Dev would be another app to macOS: a new sign-in and a new device on his
/// company's server, a notification-permission prompt, and every message notified twice (audit U-B-3). So
/// `scripts/bundle.sh assemble` and `scripts/preview.sh build` refuse to start without `--channel`, the preview's checks
/// (`scripts/preview/check.py`) refuse to run without it and fail a bundle whose compiled channel, identifier or display
/// name is not the named one's, and the note that goes with the build (`HANDOVER.md`, `scripts/preview/handover.py`)
/// states the channel, the name and the identifier read from the bundle, and refuses a bundle of another channel.
///
/// Nothing here builds, signs or launches anything: `swift` is a stand-in that records being called, the signing
/// identity is one no keychain holds (so an assembly that got past the channel stops at the identity), and the preview
/// script runs from a throwaway repository with no commits, where a build it started would stop at its first git step.
@Suite(.scratchDirectory)
struct RealBundleChannelTests {
    /// The sentence `bundle.sh` refuses a real assembly without a channel with.
    static let bundleRefusal = "a real bundle (no --suite) needs its channel named: --channel release"

    /// `bundle.sh assemble` without `--suite` and without `--channel` stops before anything is built, with exit 64 and
    /// the sentence that names both channels; with `--channel release`, or for a suite bundle without one, it goes on to
    /// the signing identity, which refuses the unlisted one, and still builds nothing.
    @Test func aRealBundleIsNotAssembledWithoutItsChannel() async throws {
        // Arrange
        let scratch = try Tooling.makeScratchDirectory()
        let output = scratch.appending(path: "output", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let identity = scratch.appending(path: "Identity.plist")
        try PropertyListSerialization.data(fromPropertyList: ["SigningIdentity": String(repeating: "0", count: 40)], format: .xml, options: 0)
            .write(to: identity)
        let (environment, record) = try Self.recordingSwift(in: scratch)
        let common = ["--output", output.path(percentEncoded: false), "--identity-plist", identity.path(percentEncoded: false)]

        // Act
        var results: [ProcessResult] = []
        for options in [[], ["assemble"], ["--channel", "release"], ["--suite", "gui"]] {
            results.append(try await Tooling.run(URL(filePath: "/bin/bash"), arguments: [Tooling.script("bundle.sh").path(percentEncoded: false)] + options + common, environment: environment))
        }

        // Assert
        #expect(results.map(\.status) == [64, 64, 1, 1], "\(results.map(\.standardError))")
        #expect(results.prefix(2).allSatisfy { $0.standardError.contains(Self.bundleRefusal) }, "\(results.map(\.standardError))")
        #expect(results.suffix(2).allSatisfy { !$0.standardError.contains("needs its channel") && $0.standardError.contains("is not a valid code-signing identity") }, "\(results.map(\.standardError))")
        #expect(!FileManager.default.fileExists(atPath: record.path(percentEncoded: false)), "swift ran")
        #expect(try FileManager.default.contentsOfDirectory(atPath: output.path(percentEncoded: false)).isEmpty)
    }

    /// `preview.sh build` without `--channel` refuses with exit 64 before its first step, and `preview.sh check` refuses
    /// without one; with `--channel release` the build goes on to its first step (the commit, which the throwaway
    /// repository does not have). No checkout, build folder or bundle is made.
    @Test func thePreviewBuildAndItsCheckRefuseWithoutAChannel() async throws {
        // Arrange
        let repository = try TestScratch.newFolder(named: "preview-repository")
        let scripts = repository.appending(path: "scripts", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Tooling.script("preview.sh"), to: scripts.appending(path: "preview.sh"))
        let initialised = try await Tooling.run(URL(filePath: "/usr/bin/git"), arguments: ["init", "-q", repository.path(percentEncoded: false)])
        try #require(initialised.status == 0, "git init: \(initialised.standardError)")
        let script = scripts.appending(path: "preview.sh").path(percentEncoded: false)

        // Act
        let build = try await Tooling.run(URL(filePath: "/bin/bash"), arguments: [script, "build", "--dest", "build/out"])
        let check = try await Tooling.run(URL(filePath: "/bin/bash"), arguments: [script, "check", "/nonexistent/Fabric.app", repository.path(percentEncoded: false)])
        let named = try await Tooling.run(URL(filePath: "/bin/bash"), arguments: [script, "build", "--channel", "release", "--ref", "no-such-ref", "--dest", "build/out"])
        let made = try FileManager.default.contentsOfDirectory(atPath: repository.path(percentEncoded: false)).filter { $0 != ".git" }.sorted()

        // Assert
        #expect(build.status == 64 && build.standardError.contains("name the channel: --channel release for the owner's app"), "\(build.standardError)")
        #expect(check.status == 64 && check.standardError.contains("check needs APP, SOURCE and the channel"), "\(check.standardError)")
        #expect(named.status == 1 && named.standardError.contains("no-such-ref names no commit"), "\(named.standardError)")
        #expect(made == ["scripts"])
    }

    /// The checks refuse to run without a channel; the note states the channel, the name and the identifier of a release
    /// bundle, and refuses to name a bundle as a channel it is not (a Fabric Dev bundle asked for as release, the owner's
    /// app asked for as development), writing nothing.
    @Test func theChecksAndTheNoteFollowTheChannelAskedFor() async throws {
        // Arrange
        let scratch = try Tooling.makeScratchDirectory()
        let release = try Self.bundle(in: scratch, named: "Release", identifier: "app.fabric.mac", display: "Fabric")
        let development = try Self.bundle(in: scratch, named: "Development", identifier: "app.fabric.mac.dev", display: "Fabric Dev")
        let preview = Tooling.repositoryRoot.appending(path: "scripts/preview")
        let note = { (name: String) in scratch.appending(path: "\(name).md") }
        let handover: ([String]) async throws -> ProcessResult = { arguments in
            try await Tooling.run(URL(filePath: "/usr/bin/python3"), arguments: ["-I", preview.appending(path: "handover.py").path(percentEncoded: false)] + arguments)
        }

        // Act
        let unchecked = try await Tooling.run(
            URL(filePath: "/usr/bin/python3"),
            arguments: ["-I", preview.appending(path: "check.py").path(percentEncoded: false), release.path(percentEncoded: false), Tooling.repositoryRoot.path(percentEncoded: false)])
        let written = try await handover([release.path(percentEncoded: false), "release", "0123abc", note("release").path(percentEncoded: false)])
        let text = try String(contentsOf: note("release"), encoding: .utf8)
        let devAsRelease = try await handover([development.path(percentEncoded: false), "release", "0123abc", note("dev-as-release").path(percentEncoded: false)])
        let releaseAsDev = try await handover([release.path(percentEncoded: false), "development", "0123abc", note("release-as-dev").path(percentEncoded: false)])

        // Assert
        #expect(unchecked.status == 64 && unchecked.standardError.contains("name the channel the bundle must be"), "\(unchecked.standardError)")
        #expect(written.status == 0, "\(written.standardError)")
        #expect(text.contains("- Channel: **release** (the owner's app)\n- Name: **Fabric**\n- Bundle identifier: `app.fabric.mac`\n"), "\(text)")
        #expect(text.contains("- Commit `0123abc`"))
        #expect(devAsRelease.status == 1 && devAsRelease.standardError.contains("not the release channel's app.fabric.mac"), "\(devAsRelease.standardError)")
        #expect(releaseAsDev.status == 1 && releaseAsDev.standardError.contains("not the development channel's app.fabric.mac.dev"), "\(releaseAsDev.standardError)")
        #expect(!FileManager.default.fileExists(atPath: note("dev-as-release").path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: note("release-as-dev").path(percentEncoded: false)))
    }

    /// A bundle folder holding only an `Info.plist` with `identifier` and `display`.
    private static func bundle(in folder: URL, named name: String, identifier: String, display: String) throws -> URL {
        let app = folder.appending(path: "\(name)/Fabric.app", directoryHint: .isDirectory)
        let contents = app.appending(path: "Contents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let info: [String: String] = [
            "CFBundleIdentifier": identifier, "CFBundleDisplayName": display, "CFBundleShortVersionString": "0.1.0", "CFBundleVersion": "1",
            "FabricBuildID": "b6a23a35",
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: contents.appending(path: "Info.plist"))
        return app
    }

    /// A `swift` that records each call in `record` and fails, first on `PATH`.
    private static func recordingSwift(in folder: URL) throws -> (environment: [String: String], record: URL) {
        let bin = folder.appending(path: "bin", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let record = folder.appending(path: "swift-ran.txt")
        let swift = bin.appending(path: "swift")
        try "#!/bin/sh\necho \"$*\" >> '\(record.path(percentEncoded: false))'\nexit 1\n".write(to: swift, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: swift.path(percentEncoded: false))
        let path = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
        return (["PATH": bin.path(percentEncoded: false) + ":" + path], record)
    }
}
