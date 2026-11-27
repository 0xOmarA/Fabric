import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/typecheck-tests.sh` names the compile errors of test code in function bodies, the two that broke test builds
/// on 2026-11-13 (a call that throws without `try`, a switch missing a case), at their file and line, without colour
/// codes, and passes a target with none.
///
/// The check runs the tool on copies of real test targets against the modules of the build folder this bundle was built
/// in, with `--no-build` (the outer `swift test` holds that folder's lock, so the child may run no SwiftPM there):
/// FabricCoreTests with both breaks appended to one of its files and FabricJSONTests unchanged, with the flags the tool
/// picks (any test target's compile task SwiftPM still keeps, which need not be either copied target's: after
/// `scripts/test.sh unit` it is whichever test target was built last); and a broken copy of FabricJSONTests with a
/// library's flags taken on purpose, the tool's path when SwiftPM keeps no test target's task. Both targets depend only
/// on modules this bundle depends on, so the folder holds them whenever this test runs, whatever else was built there.
/// A folder with no usable description fails the test with the tool's reason in the issue, never passes it.
/// `--changed`'s choice of test targets is checked on a small package description of its own.
@Suite(.scratchDirectory)
struct TypecheckToolTests {
    /// Gives the bundle this test runs from, whose build folder the tool checks against.
    private final class Anchor {}

    /// The code appended to a broken copy: a call without `try` and a switch missing a case.
    static let planted = """

        enum PlantedTypecheckLight { case red, green }

        func plantedTypecheckThrows() throws {}

        func plantedTypecheckMissingTry() throws {
            plantedTypecheckThrows()
        }

        func plantedTypecheckSwitch(_ light: PlantedTypecheckLight) -> Int {
            switch light {
            case .red: return 0
            }
        }

        """

    /// The broken copy names both breaks, and only them, at the planted lines; the unchanged copy passes; the run fails;
    /// the tool says whose flags it took.
    @Test func bothPlantedBreaksAreNamedAndAnUnchangedTargetPasses() async throws {
        // Arrange
        let scratchPath = try Self.buildFolder()
        let broken = try Self.copy(target: "FabricCoreTests")
        let clean = try Self.copy(target: "FabricJSONTests")
        let breaks = try Self.plant(in: broken)

        // Act
        let output = try await Self.typecheck(
            scratchPath, ["--sources", "FabricCoreTests=\(broken.path(percentEncoded: false))", "--sources", "FabricJSONTests=\(clean.path(percentEncoded: false))"])

        // Assert
        let lines = output.text.split(separator: "\n")
        #expect(output.status == 1, "\(output.text)")
        #expect(lines.contains { $0.hasPrefix("typecheck-tests: compiler flags from ") }, "\(output.text)")
        #expect(!output.text.contains("\u{1B}["), "colour codes in the output: \(output.text)")
        #expect(Self.errors(in: output.text) == breaks, "\(output.text)")
        #expect(lines.contains { $0.hasPrefix("typecheck-tests: FabricCoreTests: ") && $0.hasSuffix(", failed") }, "\(output.text)")
        #expect(lines.contains { $0.hasPrefix("typecheck-tests: FabricJSONTests: ") && $0.hasSuffix(", ok") }, "\(output.text)")
    }

    /// A run removes its work folder and the wrapper's when it ends, here failing on the planted breaks after the
    /// compiler read the file lists in it. (2026-11-23: the per-user temporary folder held 1,192 `typecheck-tests-*`
    /// folders older than three hours, about 5 GB, one per run.)
    @Test func aRunLeavesNoWorkFolderBehind() async throws {
        // Arrange
        let scratchPath = try Self.buildFolder()
        let broken = try Self.copy(target: "FabricCoreTests")
        _ = try Self.plant(in: broken)
        let temporary = try Tooling.makeScratchDirectory()

        // Act
        let result = try await Tooling.run(
            URL(filePath: "/bin/bash"),
            arguments: [
                Tooling.script("typecheck-tests.sh").path(percentEncoded: false), "--no-build", "--scratch-path", scratchPath, "--slots", "4",
                "--sources", "FabricCoreTests=\(broken.path(percentEncoded: false))",
            ],
            environment: ["TMPDIR": temporary.path(percentEncoded: false)])
        let left = try FileManager.default.contentsOfDirectory(atPath: temporary.path(percentEncoded: false))

        // Assert
        let output = result.standardOutput + result.standardError
        #expect(result.status == 1, "\(output)")
        #expect(output.contains("typecheck-tests: FabricCoreTests: ") && output.contains(", failed"), "\(output)")
        #expect(left.filter { $0.hasPrefix("typecheck-tests") } == [], "\(left)")
    }

    /// A run stopped by SIGTERM while it holds its work folder removes it and exits 143; and a run's start removes the
    /// `typecheck-tests-*` folders older than an hour whose owner is gone (an ended process, or none named), and keeps
    /// one whose owner runs, a young one and any other folder. The stopped child waits in short sleeps, never in
    /// `signal.pause()`: a SIGTERM landing between its print and the pause would be handled after the pause began, and
    /// the child would wait forever (the hang of the merge check of 2026-11-27 09:08).
    @Test func aStoppedRunRemovesItsFolderAndAStartSweepsOnlyLeftoversWhoseOwnerIsGone() async throws {
        // Arrange
        let parent = try Tooling.makeScratchDirectory()
        let child = #"""
            import importlib.util, sys, time
            spec = importlib.util.spec_from_file_location("tool", sys.argv[1])
            tool = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(tool)
            with tool.work_folder() as work:
                print(work, flush=True)
                while True:
                    time.sleep(0.05)
            """#
        let program = """
            import json, os, signal, subprocess, sys
            tool_path, parent, child = sys.argv[1], sys.argv[2], sys.argv[3]
            def folder(name, age):
                path = os.path.join(parent, name)
                os.mkdir(path)
                open(os.path.join(path, "FabricCoreTests.SwiftFileList"), "w").close()
                when = os.stat(path).st_mtime - age
                os.utime(path, (when, when))
                return name
            ended = subprocess.Popen(["/usr/bin/true"])
            ended.wait()
            live = folder(f"typecheck-tests-{os.getpid()}-live", 7200)
            folder("typecheck-tests-legacy1", 7200)
            folder(f"typecheck-tests-{ended.pid}-ended", 7200)
            folder("typecheck-tests-young1", 0)
            folder("unrelated-old", 7200)
            stopped = subprocess.Popen(
                [sys.executable, "-I", "-c", child, tool_path], stdout=subprocess.PIPE, text=True, env=dict(os.environ, TMPDIR=parent))
            held = stopped.stdout.readline().strip()
            existed = os.path.isdir(held)
            stopped.send_signal(signal.SIGTERM)
            stopped.wait()
            print(json.dumps({"live": live, "existed": existed, "status": stopped.returncode, "left": sorted(os.listdir(parent))}))
            """

        // Act
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/python3"),
            arguments: ["-I", "-c", program, Tooling.script("lib/typecheck-tests.py").path(percentEncoded: false), parent.path(percentEncoded: false), child])
        let report = try JSONSerialization.jsonObject(with: Data(result.standardOutput.utf8)) as? [String: Any]

        // Assert
        let live = try #require(report?["live"] as? String, "\(result.standardOutput)\(result.standardError)")
        #expect(report?["existed"] as? Bool == true, "\(result.standardOutput)")
        #expect(report?["status"] as? Int == 143, "\(result.standardOutput)\(result.standardError)")
        #expect(report?["left"] as? [String] == [live, "typecheck-tests-young1", "unrelated-old"].sorted(), "\(result.standardOutput)")
    }

    /// A target the caller compiled in full in the same round, named with `--except`, is left out with that reason
    /// though its copy holds both planted breaks; the other target is checked and passes, so the run passes.
    @Test func aTargetTheCallerCompiledIsLeftOutAndNamed() async throws {
        // Arrange
        let scratchPath = try Self.buildFolder()
        let broken = try Self.copy(target: "FabricCoreTests")
        let clean = try Self.copy(target: "FabricJSONTests")
        _ = try Self.plant(in: broken)

        // Act
        let output = try await Self.typecheck(
            scratchPath,
            ["--sources", "FabricCoreTests=\(broken.path(percentEncoded: false))", "--sources", "FabricJSONTests=\(clean.path(percentEncoded: false))",
             "--except", "FabricCoreTests"])

        // Assert
        let lines = output.text.split(separator: "\n")
        #expect(output.status == 0, "\(output.text)")
        #expect(lines.contains("typecheck-tests: FabricCoreTests: not checked here: the caller compiled it in full in this round (--except)"), "\(output.text)")
        #expect(lines.contains { $0.hasPrefix("typecheck-tests: FabricJSONTests: ") && $0.hasSuffix(", ok") }, "\(output.text)")
        #expect(Self.errors(in: output.text).isEmpty, "\(output.text)")
        #expect(lines.contains { $0.hasSuffix("1 compiled in full by the caller (--except): FabricCoreTests") }, "\(output.text)")
    }

    /// With a library's compile flags taken on purpose, a broken copy of FabricJSONTests names both breaks and nothing
    /// else, so the rest of the real target type-checks clean with them.
    @Test func aLibrarysFlagsNameBothBreaksAndNothingElse() async throws {
        // Arrange
        let scratchPath = try Self.buildFolder()
        let broken = try Self.copy(target: "FabricJSONTests")
        let breaks = try Self.plant(in: broken)

        // Act
        let output = try await Self.typecheck(scratchPath, ["--flags-from-library", "--sources", "FabricJSONTests=\(broken.path(percentEncoded: false))"])

        // Assert
        #expect(output.status == 1, "\(output.text)")
        #expect(output.text.contains("(--flags-from-library)"), "\(output.text)")
        #expect(Self.errors(in: output.text) == breaks, "\(output.text)")
    }

    /// A library's flags come from a library of the plain kind when there is one, never from one with main-actor default
    /// isolation or an implicit import, however many arguments it has; when only such a library is kept, its flags lose
    /// those settings. (2026-11-13: FabricUI's flags made a Swift Testing macro expansion in FabricJSONTests main-actor
    /// isolated, and the check failed a clean target.)
    @Test func aLibrarysFlagsNeverCarryMainActorIsolationOrImplicitImports() async throws {
        // Arrange
        let main = #"["swiftc", "-module-name", "FabricUI", "-default-isolation", "MainActor", "-Xfrontend", "-import-module", "-Xfrontend", "AppKit", "-g", "-Onone"]"#
        let plain = #"["swiftc", "-module-name", "FabricCore", "-g"]"#
        let program = """
            import importlib.util, json, sys
            spec = importlib.util.spec_from_file_location("tool", sys.argv[1])
            tool = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(tool)
            print(json.dumps([tool.library_flags({"FabricUI": \(main), "FabricCore": \(plain)}), tool.library_flags({"FabricUI": \(main)})]))
            """

        // Act
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/python3"), arguments: ["-I", "-c", program, Tooling.script("lib/typecheck-tests.py").path(percentEncoded: false)])

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(
            result.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
                == #"[["FabricCore", ["swiftc", "-module-name", "FabricCore", "-g"]], ["FabricUI", ["swiftc", "-module-name", "FabricUI", "-g", "-Onone"]]]"#,
            "\(result.standardOutput)\(result.standardError)")
    }

    /// A test target is checked with its own implicit imports from Package.swift and with no other target's.
    /// (2026-11-23: FabricSearchTests imports FabricSearchEngine implicitly; checked with another target's flags, its
    /// files naming IndexToken or SearchTextColumns without their own import failed while the real build passed.)
    @Test func aTestTargetIsCheckedWithItsOwnImplicitImportsOnly() async throws {
        // Arrange
        let program = """
            import importlib.util, json, sys
            spec = importlib.util.spec_from_file_location("tool", sys.argv[1])
            tool = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(tool)
            imports = tool.implicit_imports(sys.argv[2])
            other = ["swiftc", "-module-name", "FabricAPITests", "-Xfrontend", "-import-module", "-Xfrontend", "AppKit", "-g"]
            template = tool.without_own_settings(other)
            print(json.dumps(tool.command_for(template, "FabricAPITests", "FabricSearchTests", "unused.SwiftFileList", 1, 1,
                                              imports.get("FabricSearchTests", ()))))
            """

        // Act
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/python3"),
            arguments: ["-I", "-c", program, Tooling.script("lib/typecheck-tests.py").path(percentEncoded: false),
                        Tooling.repositoryRoot.path(percentEncoded: false)])

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(
            result.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
                == #"["swiftc", "-module-name", "FabricSearchTests", "-g", "-Xfrontend", "-import-module", "-Xfrontend", "FabricSearchEngine", "-typecheck", "-j1", "-driver-batch-count", "1"]"#,
            "\(result.standardOutput)\(result.standardError)")
    }

    /// Appends ``planted`` to the first Swift file of `folder` and returns the two errors the compiler must print, each as
    /// `path:line` and its message.
    static func plant(in folder: URL) throws -> Set<String> {
        let file = try #require(
            FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "swift" }.min { $0.lastPathComponent < $1.lastPathComponent })
        let original = try String(contentsOf: file, encoding: .utf8)
        let base = original.split(separator: "\n", omittingEmptySubsequences: false).count - (original.hasSuffix("\n") ? 1 : 0)
        let plantedLines = planted.split(separator: "\n", omittingEmptySubsequences: false)
        let tryLine = try #require(plantedLines.firstIndex { $0.contains("plantedTypecheckThrows()") && !$0.contains("func") })
        let switchLine = try #require(plantedLines.firstIndex { $0.contains("switch light") })
        try (original + planted).write(to: file, atomically: true, encoding: .utf8)
        let path = file.path(percentEncoded: false)
        return [
            "\(path):\(base + tryLine + 1) call can throw but is not marked with 'try'",
            "\(path):\(base + switchLine + 1) switch must be exhaustive",
        ]
    }

    /// Each error line of `output` as `path:line` and its message.
    static func errors(in output: String) -> Set<String> {
        Set(output.split(separator: "\n").compactMap { line -> String? in
            guard let match = line.firstMatch(of: /^(.+):(\d+):\d+: error: (.+)$/) else {
                return nil
            }
            return "\(match.1):\(match.2) \(match.3)"
        })
    }

    /// Runs the tool with `--no-build` on `scratchPath` and `arguments`; its exit status and everything it printed.
    static func typecheck(_ scratchPath: String, _ arguments: [String]) async throws -> (status: Int32, text: String) {
        let result = try await Tooling.run(
            URL(filePath: "/bin/bash"),
            arguments: [Tooling.script("typecheck-tests.sh").path(percentEncoded: false), "--no-build", "--scratch-path", scratchPath, "--slots", "4"] + arguments)
        return (result.status, result.standardOutput + result.standardError)
    }

    /// A package description of three library targets and four test targets: `Base` at the bottom, `Middle` on it,
    /// `Side` alone; `BaseTests` on `Base`, `MiddleTests` on `Middle`, `SideTests` on `Side`, `LoneTests` on nothing.
    static let package = """
        {"path": "/package", "targets": [
          {"name": "Base", "type": "library", "path": "Sources/Base", "sources": ["Base.swift"], "target_dependencies": []},
          {"name": "Middle", "type": "library", "path": "Sources/Middle", "sources": ["Middle.swift"], "target_dependencies": ["Base"]},
          {"name": "Side", "type": "library", "path": "Sources/Side", "sources": ["Side.swift"]},
          {"name": "BaseTests", "type": "test", "path": "Tests/BaseTests", "sources": ["A.swift"], "target_dependencies": ["Base"]},
          {"name": "MiddleTests", "type": "test", "path": "Tests/MiddleTests", "sources": ["A.swift"], "target_dependencies": ["Middle"]},
          {"name": "SideTests", "type": "test", "path": "Tests/SideTests", "sources": ["A.swift"], "target_dependencies": ["Side"]},
          {"name": "LoneTests", "type": "test", "path": "Tests/LoneTests", "sources": ["A.swift"], "target_dependencies": []}
        ]}
        """

    /// `--changed` checks the test targets that hold a changed file or depend on one through any chain, every test
    /// target when the manifest or a Swift file of `Sources` or `Tests` in no target changed, and none for a change
    /// outside the package's targets.
    @Test(arguments: [
        (["Sources/Middle/Middle.swift"], "MiddleTests"),
        (["Sources/Base/Base.swift"], "BaseTests,MiddleTests"),
        (["Tests/LoneTests/A.swift", "docs/WORKING.md"], "LoneTests"),
        (["Sources/Side/Side.swift", "Sources/Middle/Middle.swift"], "MiddleTests,SideTests"),
        (["Package.swift"], "BaseTests,LoneTests,MiddleTests,SideTests"),
        (["Sources/Orphan/Stray.swift"], "BaseTests,LoneTests,MiddleTests,SideTests"),
        (["scripts/acceptance/axdrive.swift", "docs/WORKING.md"], ""),
        (["Sources/MiddleExtra/Other.swift"], "BaseTests,LoneTests,MiddleTests,SideTests"),
    ])
    func changedFilesSelectTheTestTargetsThatCanBreak(changed: [String], expected: String) async throws {
        // Arrange
        let folder = try Tooling.makeScratchDirectory()
        let description = folder.appending(path: "package.json")
        let list = folder.appending(path: "changed.txt")
        let selected = folder.appending(path: "selected")
        try Self.package.write(to: description, atomically: true, encoding: .utf8)
        try (changed.joined(separator: "\n") + "\n").write(to: list, atomically: true, encoding: .utf8)

        // Act
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/python3"),
            arguments: [
                "-I", Tooling.script("lib/typecheck-tests.py").path(percentEncoded: false), "--scratch-path", folder.path(percentEncoded: false),
                "--describe", description.path(percentEncoded: false), "--changed", list.path(percentEncoded: false),
                "--select-to", selected.path(percentEncoded: false),
            ])

        // Assert
        #expect(result.status == 0, "\(result.standardOutput)\(result.standardError)")
        #expect(try String(contentsOf: selected, encoding: .utf8) == expected, "\(result.standardOutput)")
    }

    /// The SwiftPM build folder of this bundle: the folder holding the `out` folder the bundle lies in.
    static func buildFolder() throws -> String {
        var folder = Bundle(for: Anchor.self).bundleURL
        while folder.lastPathComponent != "out", folder.pathComponents.count > 1 {
            folder = folder.deletingLastPathComponent()
        }
        let scratch = folder.deletingLastPathComponent()
        let descriptions = folder.appending(path: "Intermediates.noindex/XCBuildData", directoryHint: .isDirectory)
        try #require(FileManager.default.fileExists(atPath: descriptions.path(percentEncoded: false)), "no build folder above \(Bundle(for: Anchor.self).bundleURL.path())")
        return scratch.path(percentEncoded: false)
    }

    /// A copy of a test target's folder in the test's scratch scope.
    static func copy(target: String) throws -> URL {
        let copy = try Tooling.makeScratchDirectory().appending(path: target, directoryHint: .isDirectory)
        try FileManager.default.copyItem(at: Tooling.repositoryRoot.appending(path: "Tests/\(target)", directoryHint: .isDirectory), to: copy)
        return copy
    }
}
