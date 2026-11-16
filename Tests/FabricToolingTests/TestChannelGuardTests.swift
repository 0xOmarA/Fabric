import FabricTestScratchTesting
import Foundation
import Testing

/// Nothing a test builds or runs shares a name with a real identity (backbone 1.4): a build is the tests channel unless
/// its environment names another, every test executable is compiled as it, and `scripts/bundle.sh` names and compiles
/// every suite bundle as the tests channel, naming a real channel (`FABRIC_BUILD_CHANNEL`, which `Package.swift` turns
/// into a compiler setting) only for its own build of a real bundle of that channel. No script rewrites
/// `BuildIdentity.swift`, so a build that is stopped leaves nothing behind. The acceptance runner and the system-test
/// rigs build only suite bundles and read the tests channel's log subsystem.
@Suite(.scratchDirectory)
struct TestChannelGuardTests {
    /// The real identities, by `Identity.plist` entry: their bundle identifiers are also their log subsystems, signal
    /// prefixes, sign-in schemes and Keychain prefixes.
    private static let realEntries = ["release", "development"]

    /// `BuildIdentity.swift` compiles as the tests channel with the benchmarks excluded unless a compiler setting names
    /// a real channel or the benchmarks, and the tests channel's identifier and data root there are `Identity.plist`'s
    /// `tests` entry: an identifier that is neither real identity's, does not start with `app.fabric.test.` (one test
    /// run's Keychain namespace) and does start with `app.fabric.mac.` (the sign-in scheme's required prefix, E13). The
    /// test scripts never name the file, so every unit, integration and system test executable is compiled as that
    /// channel.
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
        #expect(
            channelLines == [
                "    package static let channel: Channel = .release", "    package static let channel: Channel = .development",
                "    package static let channel: Channel = .tests",
            ])
        #expect(source.contains("    #if FABRIC_CHANNEL_RELEASE\n"))
        #expect(source.contains("    #elseif FABRIC_CHANNEL_DEVELOPMENT\n"))
        #expect(Self.elseBranches(of: source).contains("    package static let channel: Channel = .tests"))
        #expect(Self.elseBranches(of: source).contains("    package static let benchmarks: BenchmarkSupport = .excluded"))
        #expect(source.contains("    #if FABRIC_BENCHMARKS_INCLUDED\n"))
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
    /// the checked-in `BuildIdentity.swift`: it names the channel in the build's environment and leaves the file as it
    /// was, byte for byte; a copy an older assembly left on a real channel is refused unchanged.
    @Test func suiteBundlesAreCompiledAsTheTestsChannelAndRealBundlesAsTheirOwn() async throws {
        // Arrange
        let scratch = try Tooling.makeScratchDirectory()
        let step = try Self.compileStepScript(in: scratch)
        let original = try Data(contentsOf: Self.buildIdentity)
        let cases: [(suite: String, channel: String, compiled: String, benchmarks: String)] = [
            ("gui", "development", "tests", "excluded"), ("gui", "release", "tests", "excluded"),
            ("keychain", "development", "tests", "excluded"), ("bench", "development", "tests", "included"),
            ("platform", "development", "tests", "excluded"), ("", "release", "release", "excluded"),
            ("", "development", "development", "excluded"),
        ]

        // Act
        var outcomes: [(status: Int32, environment: [String], unchanged: Bool)] = []
        for (index, entry) in cases.enumerated() {
            let file = try Self.copyOfBuildIdentity(in: scratch, named: "case\(index).swift")
            let result = try await Tooling.run(
                URL(filePath: "/bin/bash"), arguments: [step.path(percentEncoded: false), file.path(percentEncoded: false), entry.suite, entry.channel])
            outcomes.append((result.status, result.standardOutput.split(separator: "\n").map(String.init), try Data(contentsOf: file) == original))
        }
        let stale = try Self.copyOfBuildIdentity(in: scratch, named: "stale.swift")
        try String(contentsOf: stale, encoding: .utf8).replacingOccurrences(of: "Channel = .tests", with: "Channel = .release")
            .write(to: stale, atomically: true, encoding: .utf8)
        let staleBefore = try Data(contentsOf: stale)
        let refused = try await Tooling.run(
            URL(filePath: "/bin/bash"), arguments: [step.path(percentEncoded: false), stale.path(percentEncoded: false), "gui", "development"])

        // Assert
        #expect(outcomes.map(\.status) == Array(repeating: 0, count: cases.count))
        #expect(
            outcomes.map(\.environment)
                == cases.map { ["FABRIC_BUILD_CHANNEL=\($0.compiled)", "FABRIC_BUILD_BENCHMARKS=\($0.benchmarks)"] })
        #expect(outcomes.map(\.unchanged) == Array(repeating: true, count: cases.count))
        #expect(refused.status == 1)
        #expect(refused.standardError.contains("does not name the checked-in tests channel"), "\(refused.standardError)")
        #expect(try Data(contentsOf: stale) == staleBefore)
    }

    /// `bundle.sh` writes nothing into the checkout's `BuildIdentity.swift`: the script names the file only to check
    /// it, every `swift build` it runs carries the channel's environment (`env "${BUILD_ENV[@]}"`) and nothing exports
    /// it, so a build the limiter or a person stops leaves the file on the tests channel (2026-11-15: a stopped
    /// FabricPlatformChecks run left it on the release channel, and the next test run compiled as the owner's app).
    @Test func theBundleScriptRewritesNoFileOfTheCheckout() throws {
        // Arrange
        let bundle = try String(contentsOf: Tooling.script("bundle.sh"), encoding: .utf8)
        let lines = bundle.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }

        // Act
        let naming = lines.filter { $0.contains("BUILD_IDENTITY") }
        let builds = lines.filter { $0.contains("swift build ") }
        let exporting = lines.filter { $0.contains("export ") && $0.contains("FABRIC_BUILD_") }

        // Assert
        #expect(
            naming == [
                "BUILD_IDENTITY=\"$REPO_ROOT/Sources/FabricCore/Paths/BuildIdentity.swift\"",
                "check_checked_in_identity \"$BUILD_IDENTITY\"",
            ])
        #expect(builds.count == 3)
        #expect(builds.allSatisfy { $0.contains("env \"${BUILD_ENV[@]}\" swift build ") }, "\(builds)")
        #expect(exporting == [])
        #expect(!bundle.contains("sed -i"))
    }

    /// The manifest compiles FabricCore with the channel the build's environment names and nothing else: no setting
    /// without `FABRIC_BUILD_CHANNEL`, or with a value that is not a real channel; `FABRIC_CHANNEL_RELEASE` or
    /// `FABRIC_CHANNEL_DEVELOPMENT` for a real one; `FABRIC_BENCHMARKS_INCLUDED` for `FABRIC_BUILD_BENCHMARKS=included`.
    /// No other target takes them. SwiftPM evaluates the checked-in `Package.swift`, copied alone into a scratch folder
    /// for each case, the cases side by side.
    @Test func theManifestCompilesTheChannelTheBuildEnvironmentNames() async throws {
        // Arrange
        let manifest = try String(contentsOf: Tooling.repositoryRoot.appending(path: "Package.swift"), encoding: .utf8)
        var packages: [URL] = []
        for _ in 0..<4 {
            let folder = try Tooling.makeScratchDirectory()
            try manifest.write(to: folder.appending(path: "Package.swift"), atomically: true, encoding: .utf8)
            packages.append(folder)
        }
        let cases: [(environment: [String: String], defines: [String])] = [
            ([:], []), (["FABRIC_BUILD_CHANNEL": "app.fabric.mac", "FABRIC_BUILD_BENCHMARKS": "included"], ["FABRIC_BENCHMARKS_INCLUDED"]),
            (["FABRIC_BUILD_CHANNEL": "release", "FABRIC_BUILD_BENCHMARKS": "excluded"], ["FABRIC_CHANNEL_RELEASE"]),
            (["FABRIC_BUILD_CHANNEL": "development"], ["FABRIC_CHANNEL_DEVELOPMENT"]),
        ]
        var base = ProcessInfo.processInfo.environment
        base["FABRIC_BUILD_CHANNEL"] = nil
        base["FABRIC_BUILD_BENCHMARKS"] = nil
        let inherited = base
        let folders = packages

        // Act
        let defines = try await withThrowingTaskGroup(of: (Int, [String: [String]]).self) { group in
            for (index, entry) in cases.enumerated() {
                group.addTask {
                    let result = try await Tooling.run(
                        URL(filePath: "/usr/bin/env"),
                        arguments: ["swift", "package", "--package-path", folders[index].path(percentEncoded: false), "dump-package"],
                        environment: entry.environment, inheriting: inherited)
                    #expect(result.status == 0, "\(entry.environment): \(result.standardError)")
                    return (index, try Self.fabricDefines(inDump: Data(result.standardOutput.utf8)))
                }
            }
            var found: [(Int, [String: [String]])] = []
            for try await outcome in group {
                found.append(outcome)
            }
            return found.sorted { $0.0 < $1.0 }.map(\.1)
        }

        // Assert
        #expect(defines == cases.map { $0.defines.isEmpty ? [:] : ["FabricCore": $0.defines] })
    }

    /// Every script that builds tests, checks them or lints refuses to start while the environment names a build
    /// channel or the benchmarks, first of all, saying why: only `bundle.sh` sets them, for its own build. Each run
    /// gets an argument the script would refuse anyway and a `swift` that only records that it ran, so a script
    /// without the refusal fails here at once, for another reason, and builds nothing.
    @Test func theTestScriptsRefuseABuildChannelInTheEnvironment() async throws {
        // Arrange
        let scratch = try Tooling.makeScratchDirectory()
        let stub = try Self.recordingSwift(in: scratch)
        let runs: [(script: String, arguments: [String])] = [
            ("test.sh", ["no-such-suite"]), ("test-target.sh", ["NoSuchTargetTests"]), ("typecheck-tests.sh", ["--no-such-option"]),
            ("lint.sh", ["--no-such-option"]),
        ]
        let environments = [["FABRIC_BUILD_CHANNEL": "release"], ["FABRIC_BUILD_BENCHMARKS": "included"]]

        // Act
        var outcomes: [(name: String, status: Int32, standardError: String)] = []
        for run in runs {
            for environment in environments {
                let result = try await Tooling.run(
                    Tooling.script(run.script), arguments: run.arguments, environment: environment.merging(stub.environment) { _, new in new })
                outcomes.append(("\(run.script) \(environment.keys.sorted())", result.status, result.standardError))
            }
        }

        // Assert
        for outcome in outcomes {
            #expect(outcome.status != 0, "\(outcome.name)")
            #expect(
                outcome.standardError.contains("only scripts/bundle.sh sets them") && outcome.standardError.contains("must be the tests channel"),
                "\(outcome.name): \(outcome.standardError)")
        }
        #expect(!FileManager.default.fileExists(atPath: stub.record.path(percentEncoded: false)))
    }

    /// `scripts/test-target.sh FabricPlatformChecks` is refused before it builds anything, naming `scripts/test.sh
    /// platform`: the target needs the test driver that runner starts and assembles real bundles, and run alone its
    /// checks stall (2026-11-15). A run that names it beside another target is refused too.
    @Test func theTargetScriptRefusesThePlatformChecks() async throws {
        // Arrange
        let scratch = try Tooling.makeScratchDirectory()
        let stub = try Self.recordingSwift(in: scratch)
        let folder = scratch.appending(path: "never-built", directoryHint: .isDirectory).path(percentEncoded: false)
        let script = Tooling.script("test-target.sh")

        // Act
        let alone = try await Tooling.run(script, arguments: ["FabricPlatformChecks", "--scratch-path", folder], environment: stub.environment)
        let beside = try await Tooling.run(
            script, arguments: ["FabricCoreTests", "FabricPlatformChecks", "--scratch-path", folder, "--", "--filter", "X"], environment: stub.environment)

        // Assert
        for result in [alone, beside] {
            #expect(result.status == 1)
            #expect(result.standardError.contains("run it with scripts/test.sh platform"), "\(result.standardError)")
            #expect(result.standardError.contains("needs the test driver and assembles real bundles"))
        }
        #expect(!FileManager.default.fileExists(atPath: folder))
        #expect(!FileManager.default.fileExists(atPath: stub.record.path(percentEncoded: false)))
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

    /// A script running `bundle.sh`'s own step from `BUILD_CHANNEL="$(build_channel)"` to its check of `BUILD_ENV`, with
    /// the functions it calls, on `$1` as `BuildIdentity.swift` for suite `$2` (empty for none) and channel `$3`; it
    /// prints the environment the build would run with, one variable per line.
    private static func compileStepScript(in folder: URL) throws -> URL {
        let lines = try String(contentsOf: Tooling.script("bundle.sh"), encoding: .utf8).components(separatedBy: "\n")
        var script = ["fail() { echo \"bundle.sh: $*\" >&2; exit 1; }"]
        for name in ["build_channel", "check_checked_in_identity", "build_environment"] {
            let start = try #require(lines.firstIndex(of: "\(name)() {"))
            let end = try #require(lines[start...].firstIndex(of: "}"))
            script += lines[start...end]
        }
        let start = try #require(lines.firstIndex(of: "BUILD_CHANNEL=\"$(build_channel)\""))
        let end = try #require(lines[start...].firstIndex { $0.hasPrefix("[[ ${#BUILD_ENV[@]} -eq 2 ]]") })
        script += ["BUILD_IDENTITY=\"$1\"", "SUITE=\"$2\"", "CHANNEL=\"$3\""]
        script += lines[start...end]
        script += ["printf '%s\\n' \"${BUILD_ENV[@]}\""]
        let url = folder.appending(path: "compile-step.sh")
        try script.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// A `swift` in a folder of its own that writes its arguments to `record` and fails, and the environment that puts
    /// it first on the `PATH`: a script that reaches a build under it fails at once and leaves the record behind.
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

    /// The lines of every `#else` branch of `source`, up to its `#endif`.
    private static func elseBranches(of source: String) -> [String] {
        var inside = false
        var found: [String] = []
        for line in source.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "#else" {
                inside = true
            } else if trimmed == "#endif" {
                inside = false
            } else if inside {
                found.append(line)
            }
        }
        return found
    }

    /// The `define` settings of every target of a `swift package dump-package` output that has any, by target name.
    private static func fabricDefines(inDump dump: Data) throws -> [String: [String]] {
        let package = try JSONDecoder().decode(DumpedSettings.self, from: dump)
        var found: [String: [String]] = [:]
        for target in package.targets {
            let defines = (target.settings ?? []).compactMap { $0.kind.define?.name }
            if !defines.isEmpty {
                found[target.name] = defines
            }
        }
        return found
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

/// The part of `swift package dump-package`'s output the manifest test reads: each target's settings.
private struct DumpedSettings: Decodable {
    /// The targets.
    let targets: [Target]

    /// One target.
    struct Target: Decodable {
        /// Its name.
        let name: String
        /// Its build settings, when it has any.
        let settings: [Setting]?
    }

    /// One build setting.
    struct Setting: Decodable {
        /// What it sets.
        let kind: Kind
    }

    /// A setting's kind; only `define` is read.
    struct Kind: Decodable {
        /// The condition a `define` setting names.
        let define: Define?
    }

    /// A `define` setting's payload.
    struct Define: Decodable {
        /// The condition's name.
        let name: String

        /// The payload's one key.
        private enum CodingKeys: String, CodingKey {
            /// `_0`.
            case name = "_0"
        }
    }
}
