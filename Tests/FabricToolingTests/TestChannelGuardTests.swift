import FabricTestScratchTesting
import Foundation
import Testing

/// Nothing a test builds or runs shares a name with a real identity (backbone 1.4): the checked-in channel is the tests
/// one, which every test executable is compiled as, and `scripts/bundle.sh` names and compiles every suite bundle as
/// the tests channel, writing a real channel into `BuildIdentity.swift` only for a real bundle of that channel. The
/// acceptance runner and the system-test rigs build only suite bundles and read the tests channel's log subsystem.
@Suite(.scratchDirectory)
struct TestChannelGuardTests {
    /// The real identities, by `Identity.plist` entry: their bundle identifiers are also their log subsystems, signal
    /// prefixes, sign-in schemes and Keychain prefixes.
    private static let realEntries = ["release", "development"]

    /// `BuildIdentity.swift` is checked in as the tests channel with the benchmarks excluded, and the tests channel's
    /// identifier and data root there are `Identity.plist`'s `tests` entry: an identifier that is neither real
    /// identity's, does not start with `app.fabric.test.` (one test run's Keychain namespace) and does start with
    /// `app.fabric.mac.` (the sign-in scheme's required prefix, E13). The test scripts never rewrite the file, so every
    /// unit, integration and system test executable is compiled as that channel.
    @Test func theCheckedInChannelIsTheTestsOne() throws {
        // Arrange
        let source = try String(contentsOf: Self.buildIdentity, encoding: .utf8)
        let identity = try Self.identityPlist()
        let tests = try #require(identity["tests"])
        let scripts = try ["test.sh", "test-target.sh"].map { try String(contentsOf: Tooling.script($0), encoding: .utf8) }

        // Act
        let channelLines = source.components(separatedBy: "\n").filter { $0.contains("package static let channel: Channel = ") }
        let realIdentifiers = Self.realEntries.compactMap { identity[$0]?["BundleIdentifier"] }

        // Assert
        #expect(channelLines == ["    package static let channel: Channel = .tests"])
        #expect(source.contains("    package static let benchmarks: BenchmarkSupport = .excluded\n"))
        #expect(source.contains("case .tests: \"\(tests["BundleIdentifier"] ?? "")\""))
        #expect(source.contains("case .tests: \"\(tests["DisplayName"] ?? "")\""))
        #expect(realIdentifiers.count == 2)
        #expect(!realIdentifiers.contains(tests["BundleIdentifier"] ?? ""))
        #expect(tests["BundleIdentifier"]?.hasPrefix("app.fabric.mac.") == true)
        #expect(tests["BundleIdentifier"]?.hasPrefix("app.fabric.test.") == false)
        #expect(scripts.allSatisfy { !$0.contains("BuildIdentity") })
    }

    /// Every suite bundle (`gui`, `keychain`, `bench`, `platform`) is compiled as the tests channel, `--channel` or
    /// not, and the bench bundle only gains the benchmarks; only a real bundle (no `--suite`) is compiled as its
    /// `--channel`. The step `bundle.sh` runs before `swift build` is extracted from the script and run on a copy of
    /// the checked-in `BuildIdentity.swift`; a copy a killed assembly left on a real channel is refused unchanged.
    @Test func suiteBundlesAreCompiledAsTheTestsChannelAndRealBundlesAsTheirOwn() async throws {
        // Arrange
        let scratch = try Tooling.makeScratchDirectory()
        let step = try Self.compileStepScript(in: scratch)
        let cases: [(suite: String, channel: String, compiled: String, benchmarks: String)] = [
            ("gui", "development", ".tests", ".excluded"), ("gui", "release", ".tests", ".excluded"),
            ("keychain", "development", ".tests", ".excluded"), ("bench", "development", ".tests", ".included"),
            ("platform", "development", ".tests", ".excluded"), ("", "release", ".release", ".excluded"),
            ("", "development", ".development", ".excluded"),
        ]

        // Act
        var outcomes: [(status: Int32, channel: String, benchmarks: String)] = []
        for (index, entry) in cases.enumerated() {
            let file = try Self.copyOfBuildIdentity(in: scratch, named: "case\(index).swift")
            let result = try await Tooling.run(
                URL(filePath: "/bin/bash"), arguments: [step.path(percentEncoded: false), file.path(percentEncoded: false), entry.suite, entry.channel])
            outcomes.append((result.status, try Self.line(of: file, "channel: Channel = "), try Self.line(of: file, "benchmarks: BenchmarkSupport = ")))
        }
        let stale = try Self.copyOfBuildIdentity(in: scratch, named: "stale.swift")
        try String(contentsOf: stale, encoding: .utf8).replacingOccurrences(of: "Channel = .tests", with: "Channel = .development")
            .write(to: stale, atomically: true, encoding: .utf8)
        let refused = try await Tooling.run(
            URL(filePath: "/bin/bash"), arguments: [step.path(percentEncoded: false), stale.path(percentEncoded: false), "gui", "development"])

        // Assert
        #expect(outcomes.map(\.status) == Array(repeating: 0, count: cases.count))
        #expect(outcomes.map(\.channel) == cases.map(\.compiled))
        #expect(outcomes.map(\.benchmarks) == cases.map(\.benchmarks))
        #expect(refused.status == 1)
        #expect(refused.standardError.contains("does not name the checked-in tests channel"), "\(refused.standardError)")
        #expect(try Self.line(of: stale, "channel: Channel = ") == ".development")
    }

    /// The plist `bundle.sh` renders for every suite but `platform` is the tests channel's, `--channel` or not, the
    /// platform suite's is PN's scratch identifier, and only a real bundle's names a real identity.
    @Test func suiteBundlesAreNamedAsTheTestsChannel() async throws {
        // Arrange
        let scratch = try Tooling.makeScratchDirectory()
        let identity = try Self.identityPlist()
        let tests = try #require(identity["tests"]?["BundleIdentifier"])
        let platform = try #require(identity["platform"]?["BundleIdentifier"])
        let real = Self.realEntries.compactMap { identity[$0]?["BundleIdentifier"] }
        let options = [
            ["--suite", "gui"], ["--suite", "gui", "--channel", "release"], ["--suite", "keychain"], ["--suite", "bench"],
            ["--suite", "platform"], ["--channel", "release"], ["--channel", "development"],
        ]

        // Act
        var labels: [String] = []
        for (index, option) in options.enumerated() {
            let output = scratch.appending(path: "agent\(index).plist")
            let render = try await Tooling.run(Tooling.script("bundle.sh"), arguments: ["agent-plist", "--output", output.path(percentEncoded: false)] + option)
            #expect(render.status == 0, "\(option): \(render.standardError)")
            labels.append(try Self.label(of: output))
        }

        // Assert
        #expect(labels == [tests, tests, tests, tests, platform, real[0], real[1]].map { $0 + ".agent" })
    }

    /// The acceptance runner names its shared bundle from the tests entry, reads the tests channel's subsystem and admits
    /// a shared app or notification identity only when `bundle.sh` recorded it as compiled as the tests channel; no rows
    /// file names a real identity's subsystem; every system test that assembles a bundle passes `--suite`.
    @Test func theRunnerAndTheRigsUseOnlyTheTestsChannel() throws {
        // Arrange
        let acceptance = Tooling.repositoryRoot.appending(path: "scripts/acceptance", directoryHint: .isDirectory)
        let files = try FileManager.default.contentsOfDirectory(at: acceptance, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "py" }
        let kit = try String(contentsOf: acceptance.appending(path: "kit.py"), encoding: .utf8)
        let bundle = try String(contentsOf: Tooling.script("bundle.sh"), encoding: .utf8)
        let realSubsystem = try NSRegularExpression(pattern: #"(subsystem|SUBSYSTEM)[^\n]*"app\.fabric\.mac(\.dev)?""#)
        let rigs = try Self.swiftFiles(under: Tooling.repositoryRoot.appending(path: "Tests", directoryHint: .isDirectory))
            .filter { !$0.path(percentEncoded: false).contains("/Tests/Platform/") }
            .filter { try String(contentsOf: $0, encoding: .utf8).contains("appending(path: \"scripts/bundle.sh\")") }

        // Act
        let naming = try files.filter { file in
            let text = try String(contentsOf: file, encoding: .utf8)
            return realSubsystem.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }.map(\.lastPathComponent)
        let unsuited = try rigs.filter { !(try String(contentsOf: $0, encoding: .utf8).contains("\"--suite\"")) }.map(\.lastPathComponent)

        // Assert
        #expect(kit.contains("values[\"Bundles\"][\"tests\"][\"BundleIdentifier\"] = SHARED"))
        #expect(kit.contains("SUBSYSTEM: str = _TESTS_ENTRY[\"BundleIdentifier\"]"))
        #expect(kit.contains("BUILD_CHANNEL_KEY = \"FabricBuildChannel\""))
        #expect(kit.contains("TESTS_CHANNEL = \"tests\""))
        #expect(bundle.contains("plutil -replace FabricBuildChannel -string \"$BUILD_CHANNEL\""))
        #expect(naming == [])
        #expect(!rigs.isEmpty)
        #expect(unsuited == [])
    }

    /// `Sources/FabricCore/Paths/BuildIdentity.swift`.
    private static let buildIdentity = Tooling.repositoryRoot.appending(path: "Sources/FabricCore/Paths/BuildIdentity.swift")

    /// `Packaging/Identity.plist`'s `Bundles`, entry by entry.
    private static func identityPlist() throws -> [String: [String: String]] {
        let data = try Data(contentsOf: Tooling.repositoryRoot.appending(path: "Packaging/Identity.plist"))
        return try PropertyListDecoder().decode(IdentityFile.self, from: data).bundles
    }

    /// A copy of the checked-in `BuildIdentity.swift` in `folder`.
    private static func copyOfBuildIdentity(in folder: URL, named name: String) throws -> URL {
        let copy = folder.appending(path: name)
        try FileManager.default.copyItem(at: buildIdentity, to: copy)
        return copy
    }

    /// What follows `prefix` on the one line of `file` that holds it.
    private static func line(of file: URL, _ prefix: String) throws -> String {
        let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n").filter { $0.contains(prefix) }
        let line = try #require(lines.count == 1 ? lines.first : nil)
        return try #require(line.components(separatedBy: prefix).last)
    }

    /// A script running `bundle.sh`'s own step from `BUILD_CHANNEL="$(build_channel)"` to its `fi`, with the functions it
    /// calls, on `$1` as `BuildIdentity.swift` for suite `$2` (empty for none) and channel `$3`.
    private static func compileStepScript(in folder: URL) throws -> URL {
        let lines = try String(contentsOf: Tooling.script("bundle.sh"), encoding: .utf8).components(separatedBy: "\n")
        var script = ["fail() { echo \"bundle.sh: $*\" >&2; exit 1; }"]
        for name in ["build_channel", "check_checked_in_identity", "write_build_identity"] {
            let start = try #require(lines.firstIndex(of: "\(name)() {"))
            let end = try #require(lines[start...].firstIndex(of: "}"))
            script += lines[start...end]
        }
        let start = try #require(lines.firstIndex(of: "BUILD_CHANNEL=\"$(build_channel)\""))
        let end = try #require(lines[start...].firstIndex(of: "fi"))
        let work = folder.appending(path: "work", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        script += ["BUILD_IDENTITY=\"$1\"", "SUITE=\"$2\"", "CHANNEL=\"$3\"", "WORK='\(work.path(percentEncoded: false))'"]
        script += lines[start...end]
        let url = folder.appending(path: "compile-step.sh")
        try script.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// The `Label` of the plist at `url`.
    private static func label(of url: URL) throws -> String {
        try PropertyListDecoder().decode(AgentLabel.self, from: try Data(contentsOf: url)).label
    }

    /// Every Swift file under `folder`.
    private static func swiftFiles(under folder: URL) throws -> [URL] {
        let walk = try #require(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil))
        return walk.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
    }
}

/// The part of `Packaging/Identity.plist` these tests read.
private struct IdentityFile: Decodable {
    /// `Bundles`: each entry's `BundleIdentifier`, `DisplayName` and `BundleName`.
    let bundles: [String: [String: String]]

    /// The plist key.
    private enum CodingKeys: String, CodingKey {
        /// `Bundles`.
        case bundles = "Bundles"
    }
}

/// The label of a launch-agent plist.
private struct AgentLabel: Decodable {
    /// `Label`.
    let label: String

    /// The plist key.
    private enum CodingKeys: String, CodingKey {
        /// `Label`.
        case label = "Label"
    }
}
