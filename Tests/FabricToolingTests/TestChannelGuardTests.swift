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

    /// The manifest compiles FabricCore with the channel the build's environment names and nothing else: no setting
    /// without `FABRIC_BUILD_CHANNEL`, or with a value that is not a real channel; `FABRIC_CHANNEL_RELEASE` or
    /// `FABRIC_CHANNEL_DEVELOPMENT` only on a real build.
    /// No other target takes them. SwiftPM evaluates the checked-in `Package.swift`, copied alone into a scratch folder
    /// for each case, the cases side by side.
    @Test func theManifestCompilesTheChannelTheBuildEnvironmentNames() async throws {
        let manifest = try String(contentsOf: Tooling.repositoryRoot.appending(path: "Package.swift"), encoding: .utf8)
        var packages: [URL] = []
        for _ in 0..<4 {
            let folder = try Tooling.makeScratchDirectory()
            try manifest.write(to: folder.appending(path: "Package.swift"), atomically: true, encoding: .utf8)
            packages.append(folder)
        }
        let cases: [(environment: [String: String], defines: [String])] = [
            ([:], []), (["FABRIC_BUILD_CHANNEL": "app.fabric.mac"], []),
            (["FABRIC_BUILD_CHANNEL": "release"], ["FABRIC_CHANNEL_RELEASE"]),
            (["FABRIC_BUILD_CHANNEL": "development"], ["FABRIC_CHANNEL_DEVELOPMENT"]),
        ]
        var base = ProcessInfo.processInfo.environment
        base["FABRIC_BUILD_CHANNEL"] = nil
        let inherited = base
        let folders = packages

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

        #expect(defines == cases.map { $0.defines.isEmpty ? [:] : ["FabricCore": $0.defines] })
    }

    /// Every script that builds tests, checks them or lints refuses to start while the environment names a build
    /// channel, first of all, saying why: only `bundle.sh` sets them, for its own build. Each run
    /// gets an argument the script would refuse anyway and a `swift` that only records that it ran, so a script
    /// without the refusal fails here at once, for another reason, and builds nothing.
    @Test func theTestScriptsRefuseABuildChannelInTheEnvironment() async throws {
        let scratch = try Tooling.makeScratchDirectory()
        let stub = try Self.recordingSwift(in: scratch)
        let runs: [(script: String, arguments: [String])] = [
            ("test.sh", ["no-such-suite"]), ("test-target.sh", ["NoSuchTargetTests"]),
            ("lint.sh", ["--no-such-option"]),
        ]
        let environments = [["FABRIC_BUILD_CHANNEL": "release"]]

        var outcomes: [(name: String, status: Int32, standardError: String)] = []
        for run in runs {
            for environment in environments {
                let result = try await Tooling.run(
                    Tooling.script(run.script), arguments: run.arguments, environment: environment.merging(stub.environment) { _, new in new })
                outcomes.append(("\(run.script) \(environment.keys.sorted())", result.status, result.standardError))
            }
        }

        for outcome in outcomes {
            #expect(outcome.status != 0, "\(outcome.name)")
            #expect(
                outcome.standardError.contains("only scripts/bundle.sh sets it") && outcome.standardError.contains("must be the tests channel"),
                "\(outcome.name): \(outcome.standardError)")
        }
        #expect(!FileManager.default.fileExists(atPath: stub.record.path(percentEncoded: false)))
    }

    /// `scripts/test-target.sh FabricPlatformChecks` is refused before it builds anything, naming `scripts/test.sh
    /// platform`: the target needs the test driver that runner starts and assembles real bundles, and run alone its
    /// checks stall (2026-11-15). A run that names it beside another target is refused too.
    @Test func theTargetScriptRefusesThePlatformChecks() async throws {
        let scratch = try Tooling.makeScratchDirectory()
        let stub = try Self.recordingSwift(in: scratch)
        let folder = scratch.appending(path: "never-built", directoryHint: .isDirectory).path(percentEncoded: false)
        let script = Tooling.script("test-target.sh")

        let alone = try await Tooling.run(script, arguments: ["FabricPlatformChecks", "--scratch-path", folder], environment: stub.environment)
        let beside = try await Tooling.run(
            script, arguments: ["FabricCoreTests", "FabricPlatformChecks", "--scratch-path", folder, "--", "--filter", "X"], environment: stub.environment)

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
        let scratch = try Tooling.makeScratchDirectory()
        let identity = try Self.identityPlist()
        let tests = try #require(identity["tests"]?["BundleIdentifier"])
        let platform = try #require(identity["platform"]?["BundleIdentifier"])
        let real = Self.realEntries.compactMap { identity[$0]?["BundleIdentifier"] }
        let options = [
            ["--suite", "gui"], ["--suite", "gui", "--channel", "release"], ["--suite", "keychain"],
            ["--suite", "platform"], ["--channel", "release"], ["--channel", "development"],
        ]

        var labels: [String] = []
        for (index, option) in options.enumerated() {
            let output = scratch.appending(path: "agent\(index).plist")
            let render = try await Tooling.run(Tooling.script("bundle.sh"), arguments: ["agent-plist", "--output", output.path(percentEncoded: false)] + option)
            #expect(render.status == 0, "\(option): \(render.standardError)")
            labels.append(try Self.label(of: output))
        }

        #expect(labels == [tests, tests, tests, platform, real[0], real[1]].map { $0 + ".agent" })
    }

    /// `Packaging/Identity.plist`'s `Bundles`, entry by entry.
    private static func identityPlist() throws -> [String: [String: String]] {
        let data = try Data(contentsOf: Tooling.repositoryRoot.appending(path: "Packaging/Identity.plist"))
        return try PropertyListDecoder().decode(IdentityFile.self, from: data).bundles
    }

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
