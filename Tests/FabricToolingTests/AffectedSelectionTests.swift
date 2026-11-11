import CryptoKit
import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/affected.py` maps changed files to the test targets they affect (docs/TESTING.md section 6, run-17 package
/// E-AFFECTED). The repository tests map every tracked file through the real package graph, runtime edges and area map,
/// and check the result against what the tests themselves do, read from their sources: a test that launches a built
/// executable, reads a repository file or drives a Python peer must be selected when that thing changes.
@Suite(.scratchDirectory)
struct AffectedSelectionTests {
    /// No tracked path falls through to the fail-safe "unknown": each maps to tests, to lint, to the opt-in runs that
    /// use it, to an explicit `none`, or is wide (the caller's tier rule decides what a wide path runs).
    @Test func everyTrackedPathMapsToTestsLintOrADeclaredNothing() async throws {
        // Arrange
        let tracked = try await AffectedRepository.trackedFiles()

        // Act
        let mapped = try await AffectedRepository.everyTrackedPath()
        let unmapped = tracked.filter { path in
            guard let mapping = mapped.paths?[path] else { return true }
            return mapping.kind != "wide" && mapping.tests.isEmpty && !mapping.lint && !mapping.none && mapping.notRun.isEmpty
        }

        // Assert
        #expect(mapped.unknown == [])
        #expect(unmapped == [])
    }

    /// Every file of a source target selects the target's own test target (`FabricSyncTests` for `Sources/FabricSync`),
    /// wide or not; a target without one of its own still maps to tests or is wide.
    @Test func everySourceFileSelectsItsTargetsOwnTests() async throws {
        // Arrange
        let manifest = try await EvaluatedManifest.checkedIn()
        let sources = try await AffectedRepository.trackedFiles().filter { $0.hasPrefix("Sources/") }

        // Act
        let mapped = try await AffectedRepository.everyTrackedPath()
        let missing = sources.filter { path in
            let target = path.split(separator: "/")[1]
            let own = "\(target)Tests"
            guard let mapping = mapped.paths?[path] else { return true }
            if manifest.testTargets.contains(own) {
                return !mapping.tests.contains { $0 == own || $0.hasPrefix(own + "/") }
            }
            return mapping.kind != "wide" && mapping.tests.isEmpty && mapping.notRun.isEmpty
        }

        // Assert
        #expect(sources.count > 1000)
        #expect(missing == [])
    }

    /// A test that finds a built executable beside its bundle (`FABRIC_HOST_BIN`, `HostExecutable.url()`, the bundle's
    /// folder) runs that executable, so every file of the executable's target selects the test's area or target.
    @Test func everyTestThatLaunchesABuiltExecutableIsSelectedByItsSources() async throws {
        // Arrange
        let manifest = try await EvaluatedManifest.checkedIn()
        let tracked = try await AffectedRepository.trackedFiles()
        let launches = try await SourceReferences.executableLaunches(executables: manifest.executableTargets)

        // Act
        let mapped = try await AffectedRepository.everyTrackedPath()
        let missing = launches.flatMap { launch in
            tracked.filter { $0.hasPrefix("Sources/\(launch.executable)/") }
                .filter { !(mapped.paths?[$0]?.reaches(launch.referrer) ?? false) }
                .map { "\(launch.referrer) launches \(launch.executable) but \($0) does not select it" }
        }

        // Assert
        #expect(launches.contains(ExecutableLaunch(referrer: "FabricSystemTests/Backbone", executable: "FabricHost")))
        #expect(launches.contains(ExecutableLaunch(referrer: "FabricInteropTests/AgentAccess", executable: "FabricHost")))
        #expect(launches.contains(ExecutableLaunch(referrer: "FabricSystemTests/AgentRole", executable: "Fabric")))
        #expect(missing == [])
    }

    /// A test that names a repository file in code (`scripts/large-tables.txt`, `Tests/Fixtures/spec/`,
    /// `Sources/Fabric/main.swift`, `docs/design/DESIGN.md`) reads it at run time, so a change to that file selects the test's area or target.
    /// Folder names count for every file under them, except under Sources/, where tests name fixture folders of the
    /// same shape. The opt-in platform checks are left out: no suite of `all` runs them.
    @Test func everyRepositoryFileATestReadsSelectsThatTest() async throws {
        // Arrange
        let tracked = try await AffectedRepository.trackedFiles()
        let reads = try await SourceReferences.repositoryReads(tracked: tracked)

        // Act
        let mapped = try await AffectedRepository.everyTrackedPath()
        let missing = reads.filter { !(mapped.paths?[$0.path]?.reaches($0.referrer) ?? false) }.map(\.description)

        // Assert
        #expect(reads.contains(RuntimeRead(referrer: "FabricSyncTests", path: "scripts/large-tables.txt")))
        #expect(reads.contains(RuntimeRead(referrer: "FabricUITests/Design", path: "Tests/FabricDesignTests/Fixtures/ReferenceMeasurements.json")))
        #expect(reads.contains(RuntimeRead(referrer: "FabricDesignTests/Harness", path: "docs/design/DESIGN.md")))
        #expect(missing == [])
    }

    /// A test that starts a Python peer (by its file, its folder) or sends one of its `ext_<owner>_` commands
    /// depends on that peer, so a change to the peer selects the test's area or target.
    @Test func everyPeerATestDrivesSelectsThatTest() async throws {
        // Arrange
        let tracked = try await AffectedRepository.trackedFiles()
        let drives = try await SourceReferences.peerUses(tracked: tracked)

        // Act
        let mapped = try await AffectedRepository.everyTrackedPath()
        let missing = drives.filter { !(mapped.paths?[$0.path]?.reaches($0.referrer) ?? false) }.map(\.description)

        // Assert
        #expect(drives.contains(RuntimeRead(referrer: "FabricIntegrationTests/SyncEngine", path: "Tests/Peers/sync/ext_sync_keys.py")))
        #expect(drives.contains(RuntimeRead(referrer: "FabricCallMediaTests", path: "Tests/Peers/calls/call_peer.py")))
        #expect(missing == [])
    }

    /// The package's acceptance case: a FabricCore/Time file and one Sync file. The core file is reported wide and
    /// selects only FabricCore's own tests; the Sync file selects its dependents and the Sync areas. A target that
    /// depends on FabricCore but not on FabricSync (FabricCryptoTests) is not selected: wide is never expanded.
    @Test func coreTimeChangeWithOneSyncFileIsWideAndSelectsTheSyncArea() async throws {
        // Arrange
        let paths = ["Sources/FabricCore/Time/Time.swift", "Sources/FabricSync/Rooms/RoomState.swift"]

        // Act
        let result = try await AffectedRepository.map(paths)

        // Assert
        #expect(result.tier == "mixed")
        #expect(result.wide == ["Sources/FabricCore/Time/Time.swift"])
        #expect(result.selection.contains("FabricCoreTests"))
        #expect(result.selection.contains("FabricSyncTests"))
        #expect(result.selection.contains("FabricIntegrationTests/SyncEngine"))
        #expect(result.selection.contains("FabricRuntimeTests"))
        #expect(!result.selection.contains("FabricCryptoTests"))
        #expect(!result.selection.contains { $0.hasPrefix("FabricIntegrationTests/Encryption") })
        #expect(result.suites["integration"]?.contains("SyncEngineStreamTests") == true)
    }

    /// A change to the attachment preparation core or the in-memory attachment reads (AA 7.6, 7.7) selects the agent
    /// access interop area, whose AgentAttachmentInteropTests check that code against nio, and not only FabricSync's
    /// DataCore interop suites the package graph reaches.
    @Test func agentAttachmentCodeChangeSelectsTheAgentAttachmentInteropTests() async throws {
        // Arrange
        let paths = ["Sources/FabricSync/Send/Media/Prepare/ImageRewriter.swift", "Sources/FabricSync/Media/AttachmentReads.swift"]

        // Act
        let result = try await AffectedRepository.map(paths, perPath: true)

        // Assert
        #expect(paths.map { result.paths?[$0]?.tests.contains("FabricInteropTests/AgentAccess") } == [true, true])
        #expect(result.suites["interop"]?.contains("AgentAttachmentInteropTests") == true)
    }

    /// Settings › Agents' card rows and Review… are pressed only by `AgentsPanePressTests` (AA 4.4 step 7; DESIGN.md
    /// 5.4), a design suite that neither `all` nor the daily health run holds. A change to the pane or to the Settings
    /// composition that answers its press therefore selects that suite's area, and `affected` (the merge train's run)
    /// runs those tests in `design` and no render, so a row that loses its action fails before it lands.
    @Test func agentsPaneOrSettingsCompositionChangeRunsThePanePressTests() async throws {
        // Arrange
        let paths = [
            "Sources/FabricUI/Forms/Settings/AgentsPane.swift", "Sources/FabricAppRole/Settings/SettingsWindowController.swift",
            "Sources/FabricAppRole/Settings/SettingsAgents.swift",
        ]
        let presses = ["pressingARowChoosesItAndItsReviewOpensTheSheet()", "composedSettingsChoosesTheWaitingRowByItsPress()"].map {
            TestID(module: "FabricDesignTests", suites: ["AgentsPanePressTests"], function: $0, file: "AgentsPanePressTests.swift")
        }
        let render = TestID(
            module: "FabricDesignTests", suites: ["SettingsRenders"], function: "settingsRendersEveryPaneWithOneAccount()",
            file: "SettingsRenders.swift")

        // Act
        let result = try await AffectedRepository.map(paths, perPath: true)
        let design = try SwiftTestingSelection(words: ["--filter", result.suites["design"] ?? "^$"])

        // Assert
        #expect(paths.map { result.paths?[$0]?.tests.contains("FabricDesignTests/Press") } == [true, true, true])
        #expect((presses + [render]).filter(design.selects) == presses)
    }

    /// GlassScreenCheck captures the probe shell's window on the real screen, the tests' one approved screen capture
    /// (docs/TESTING.md section 2 "Devices", product owner 2026-11-09), so it runs only in `platform --opt-in`: no call
    /// of a default suite (`all`, `cost` and the suites they run, `design`) selects it, and a change to any file of the
    /// platform checks (`Tests/Platform/`) or the platform probe (`Sources/FabricPlatformProbe/`), each enumerated from
    /// disk, or to the driver's capture makes `affected` (the merge train's run) select no suite or pattern that would,
    /// reporting the platform checks as not run. The platform suite's own filter selects the sample, so the sample is
    /// shaped like the real check's ID.
    @Test func noDefaultOrAffectedRunSelectsTheGlassScreenCheck() async throws {
        // Arrange
        let glass = SampleTests.glassScreenCheck
        let suites = ["unit", "integration", "interop", "calls", "system", "ui", "locale", "design", "all", "cost"]
        let paths = try Self.files(under: ["Tests/Platform", "Sources/FabricPlatformProbe"]) + ["Sources/FabricTestDriver/Capture/WindowCapture.swift"]

        // Act
        var selecting: [String] = []
        for suite in suites {
            for call in try await RunnerCalls.printed(suite) where try SwiftTestingSelection(words: call.arguments).selects(glass) {
                selecting.append("\(suite): \(call.label)")
            }
        }
        let affected = try await AffectedRepository.map(paths, perPath: true)
        let narrowing = try affected.suites.filter { try SwiftTestingSelection(words: ["--filter", $0.value]).selects(glass) }

        // Assert
        #expect(paths.contains("Tests/Platform/Glass/GlassShellChecks.swift"))
        #expect(paths.contains("Sources/FabricPlatformProbe/Roles/GlassShellRole.swift"))
        #expect(try SwiftTestingSelection(words: ["--filter", "FabricPlatformChecks"]).selects(glass))
        #expect(selecting == [])
        #expect(affected.selection.filter { $0.hasPrefix("FabricPlatformChecks") } == [])
        #expect(affected.targets.filter { $0.target == "FabricPlatformChecks" }.map(\.suite) == [])
        #expect(narrowing.isEmpty, "\(narrowing)")
        #expect(paths.filter { $0.hasPrefix("Tests/Platform/") && affected.paths?[$0]?.notRun.contains("FabricPlatformChecks") != true } == [])
    }

    /// `affected`'s own rule never selects the platform checks, whatever changed: mapping every tracked file selects no
    /// FabricPlatformChecks target, area or suite, and reports them as not run instead.
    @Test func affectedNeverSelectsThePlatformChecks() async throws {
        // Arrange
        let tracked = try await AffectedRepository.trackedFiles()

        // Act
        let mapped = try await AffectedRepository.everyTrackedPath()
        let selecting = (mapped.paths ?? [:]).filter { _, mapping in mapping.tests.contains { $0 == "FabricPlatformChecks" || $0.hasPrefix("FabricPlatformChecks/") } }

        // Assert
        #expect(tracked.contains { $0.hasPrefix("Tests/Platform/") })
        #expect(mapped.selection.filter { $0.hasPrefix("FabricPlatformChecks") } == [])
        #expect(mapped.targets.filter { $0.target == "FabricPlatformChecks" }.map(\.suite) == [])
        #expect(selecting.keys.sorted() == [])
        #expect(mapped.paths?["Tests/Platform/Glass/GlassShellChecks.swift"]?.notRun.contains("FabricPlatformChecks") == true)
    }

    /// Every regular file under `folders` of the work tree, read from disk, as repository paths; hidden files are left
    /// out.
    private static func files(under folders: [String]) throws -> [String] {
        let root = Tooling.repositoryRoot.standardizedFileURL.path(percentEncoded: false)
        var paths: [String] = []
        for folder in folders {
            let url = Tooling.repositoryRoot.appending(path: folder, directoryHint: .isDirectory)
            let walk = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
            while let file = walk?.nextObject() as? URL {
                guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                    continue
                }
                let full = file.standardizedFileURL.path(percentEncoded: false)
                paths.append(String(full.dropFirst(root.hasSuffix("/") ? root.count : root.count + 1)))
            }
        }
        return paths.sorted()
    }

    /// A diff of documents only runs lint and no suite.
    @Test func docsOnlyChangeRunsLintOnly() async throws {
        // Arrange
        let paths = ["docs/TESTING.md", "docs/architecture/30-e2ee-and-identity.md"]

        // Act
        let result = try await AffectedRepository.map(paths)

        // Assert
        #expect(result.tier == "docs-only")
        #expect(result.lint)
        #expect(result.selection == [])
        #expect(result.suites == [:])
    }

    /// A doc the tests read is no docs-only change: an edit to DESIGN.md (the 2026-11-10 symbol-table break, whose
    /// docs-only diff ran lint alone) selects the design areas that read it, so the design suite's pattern runs
    /// StructureAuditTests' symbol-table check, and the ui suite's runs the token and menu tests that read its
    /// tables through SpecTables. Lint runs as for any doc.
    @Test func designDocChangeSelectsTheTestsThatReadIt() async throws {
        // Arrange
        let symbolTable = TestID(
            module: "FabricDesignTests", suites: ["StructureAuditTests"], function: "symbolTableMatchesDesignSectionTwoEight()",
            file: "StructureAuditTests.swift")
        let tokens = TestID(
            module: "FabricUITests", suites: ["DesignTokenTests"], function: "designTokensMatchTheSpecTables()", file: "DesignTokenTests.swift")
        let menuTrace = TestID(
            module: "FabricUITests", suites: ["MainMenuTests"], function: "mainMenuFollowsTheSpecTable()", file: "MainMenuTests.swift")

        // Act
        let result = try await AffectedRepository.map(["docs/design/DESIGN.md"], perPath: true)
        let design = try SwiftTestingSelection(words: ["--filter", result.suites["design"] ?? "^$"])
        let ui = try SwiftTestingSelection(words: ["--filter", result.suites["ui"] ?? "^$"])

        // Assert
        #expect(result.tier == "normal")
        #expect(result.lint)
        #expect(result.paths?["docs/design/DESIGN.md"]?.kind == "docs-read")
        #expect(result.selection == ["FabricDesignTests/Harness", "FabricUITests/Design", "FabricUITests/Menus"])
        #expect(design.selects(symbolTable))
        #expect([tokens, menuTrace].filter(ui.selects) == [tokens, menuTrace])
        #expect(Set(result.suites.keys) == ["design", "ui"])
    }

    /// A doc no test reads stays lint-only: the change is docs-only and selects no suite.
    @Test func docNoTestReadsStaysLintOnly() async throws {
        // Arrange
        let paths = ["docs/TESTING.md"]

        // Act
        let result = try await AffectedRepository.map(paths, perPath: true)

        // Assert
        #expect(result.tier == "docs-only")
        #expect(result.lint)
        #expect(result.paths?["docs/TESTING.md"]?.kind == "docs")
        #expect(result.selection == [])
        #expect(result.suites == [:])
    }

    /// A path no rule knows is the fail-safe: everything runs.
    @Test func unmappedPathRunsEverything() async throws {
        // Arrange
        let paths = ["Sources/FabricSync/Rooms/RoomState.swift", "Toolbox/new-kind-of-file.yaml"]

        // Act
        let result = try await AffectedRepository.map(paths)

        // Assert
        #expect(result.tier == "everything")
        #expect(result.everything)
        #expect(result.unknown == ["Toolbox/new-kind-of-file.yaml"])
    }

    /// A changed support file of an area-mapped target (code without tests of its own, used across areas) selects
    /// the whole target, and a changed test file only its area.
    @Test func supportFileSelectsTheWholeTargetAndATestFileItsArea() async throws {
        // Arrange
        let support = "Tests/FabricSystemTests/Backbone/Support/SystemHost.swift"
        let test = try await AffectedRepository.trackedFiles().first {
            $0.hasPrefix("Tests/FabricIntegrationTests/Spaces/") && $0.hasSuffix("Tests.swift")
        }
        let testPath = try #require(test)

        // Act
        let result = try await AffectedRepository.map([support, testPath])

        // Assert
        #expect(result.selection.contains("FabricSystemTests"))
        #expect(result.selection.filter { $0.hasPrefix("FabricIntegrationTests") } == ["FabricIntegrationTests/Spaces"])
    }

    /// The pattern for an area run selects the tests of that area's files and no test of another area: Swift Testing
    /// matches it against the test's ID, which ends in the test's file name.
    @Test func areaPatternSelectsTheChangedAreasTestsAndNoOthers() async throws {
        // Arrange
        let changed = try await #require(try AffectedRepository.trackedFiles().first {
            $0.hasPrefix("Tests/FabricIntegrationTests/Spaces/") && $0.hasSuffix("Tests.swift")
        })
        let file = String(changed.split(separator: "/").last ?? "")
        let inArea = TestID(module: "FabricIntegrationTests", suites: ["SpacesSuite"], function: "joins()", file: file)
        let elsewhere = TestID(
            module: "FabricIntegrationTests", suites: ["SyncEngineYieldTests"], function: "yieldBeforeFirstByteCancelsAtOnce()",
            file: "SyncEngineYieldTests.swift")
        let otherModule = TestID(module: "FabricSyncTests", suites: ["SpacesSuite"], function: "joins()", file: file)

        // Act
        let result = try await AffectedRepository.map([changed])
        let selection = try SwiftTestingSelection(words: ["--filter", result.suites["integration"] ?? "^$"])

        // Assert
        #expect(Array(result.suites.keys) == ["integration"])
        #expect([inArea, elsewhere, otherModule].filter(selection.selects) == [inArea])
    }

    /// Every first-level folder of an area-mapped target (and its own files, as `(root)`) has an area in
    /// scripts/area-map.json, and every area names a folder that exists, so no new folder silently runs whole.
    @Test func areaMapListsExactlyTheFoldersOfItsTargets() async throws {
        // Arrange
        let map = try AreaMapFile.load()
        let tracked = try await AffectedRepository.trackedFiles()

        // Act
        let folders = Dictionary(uniqueKeysWithValues: map.areas.keys.map { target in
            let files = tracked.filter { $0.hasPrefix("Tests/\(target)/") }.map { $0.split(separator: "/").dropFirst(2) }
            return (target, Set(files.map { $0.count > 1 ? String($0.first ?? "") : "(root)" }))
        })

        // Assert
        #expect(map.areas.count == 5)
        for (target, areas) in map.areas {
            #expect(Set(areas) == folders[target], "areas of \(target)")
        }
    }

    /// Each target runs in the suite of scripts/test.sh that names it in `run_suite` (`ui` for FabricAppRoleTests,
    /// `design` for FabricDesignTests); every other target runs in `unit`.
    @Test func suiteOfEveryTestTargetMatchesTheRunner() async throws {
        // Arrange
        let manifest = try await EvaluatedManifest.checkedIn()
        let named = try RunnerSuites.targetsNamedInRunSuite()

        // Act
        let mapped = try await AffectedRepository.everyTrackedPath()
        let suites = Dictionary(uniqueKeysWithValues: mapped.targets.map { ($0.target, $0.suite) })
        let expected = Dictionary(
            uniqueKeysWithValues: manifest.testTargets.subtracting(["FabricPlatformChecks"]).map { ($0, named[$0] ?? "unit") })

        // Assert
        #expect(named["FabricIntegrationTests"] == "integration")
        #expect(named["FabricAppRoleTests"] == "ui")
        #expect(suites == expected)
    }
}

/// The oracle's own reading rules on code written for the case, so what counts as a read does not depend on what the
/// test sources happen to contain.
struct SourceReferenceRuleTests {
    /// Lint tests name fixture-relative paths that also exist in the repository: the location of an expected finding
    /// and a line of a debt list are literal text, while a path opened on its own, or a folder a path is built under, is
    /// a read.
    @Test func pathInsideLongerLiteralTextIsNotARead() throws {
        // Arrange
        let tracked: Set<String> = [
            "Sources/FabricHost/Launch/HostProcess.swift", "scripts/test.sh", "Tests/Fixtures/spec/a.json", "Tests/Fixtures/spec/b.json",
        ]
        let code = #"""
            let expected = ["Sources/FabricHost/Launch/HostProcess.swift:12: unbounded loop"]
            try root.write("scripts/debt/L21.txt", "scripts/test.sh:bench  # serial run\n")
            let message = "scripts/test.sh is not present yet"
            let opened = Tooling.repositoryRoot.appending(path: "Sources/FabricHost/Launch/HostProcess.swift")
            let spec = Tooling.repositoryRoot.appending(path: "Tests/Fixtures/spec/\(name).json")
            """#

        // Act
        let named = try SourceReferences.namedPaths(in: code, tracked: tracked)

        // Assert
        #expect(named == ["Sources/FabricHost/Launch/HostProcess.swift", "Tests/Fixtures/spec/a.json", "Tests/Fixtures/spec/b.json"])
    }
}

/// The mapper's own mechanics on a small throwaway repository with a graph of its own, so each rule is checked
/// without depending on how the real graph happens to look.
@Suite(.scratchDirectory)
struct AffectedFixtureTests {
    /// A module's own test target is area-mapped; a change in a folder none of its areas names runs it whole, while a
    /// bigger target that only depends on the module is reported as narrowed out.
    @Test func ownTestTargetRunsWholeWhenNoAreaNamesTheChangedFolder() async throws {
        // Arrange
        let fixture = try AffectedFixture.make()

        // Act
        let result = try await fixture.map(["Sources/FabricSync/Other/Other.swift"])

        // Assert
        #expect(result.selection == ["FabricSyncTests"])
        #expect(result.narrowedOut == ["FabricIntegrationTests"])
    }

    /// A change in a folder an area names selects that area of every target that maps it, and the dependents through
    /// the graph.
    @Test func changeInAnAreasFolderSelectsThatAreaOfEachTarget() async throws {
        // Arrange
        let fixture = try AffectedFixture.make()

        // Act
        let result = try await fixture.map(["Sources/FabricAccount/Account.swift"])

        // Assert
        #expect(result.selection == ["FabricAccountTests", "FabricIntegrationTests/Login", "FabricSyncTests/Login"])
    }

    /// A target edge (`FabricHost -> FabricIntegrationTests`) makes a change in the executable's closure reach the
    /// test target that launches it, narrowed by its areas.
    @Test func runtimeEdgeMakesTheLaunchingTargetDependOnTheExecutable() async throws {
        // Arrange
        let fixture = try AffectedFixture.make()

        // Act
        let result = try await fixture.map(["Sources/FabricHost/main.swift"])

        // Assert
        #expect(result.selection == ["FabricIntegrationTests/Host"])
    }

    /// scripts/lib/swift-flags.sh holds the debug build options that scripts/test.sh and scripts/lint.sh share and
    /// names the symbol graph folder L6 reads, so a change to it is wide and runs lint, although no lint input
    /// pattern matches scripts/lib/.
    @Test func sharedBuildOptionsChangeIsWideAndRunsLint() async throws {
        // Arrange
        let fixture = try AffectedFixture.make()

        // Act
        let result = try await fixture.map(["scripts/lib/swift-flags.sh"])

        // Assert
        #expect(result.wide == ["scripts/lib/swift-flags.sh"])
        #expect(result.lint)
    }

    /// A changed file inside a folder Package.swift excludes from an area-mapped target (a fixture shaped like a test
    /// file, never compiled) selects the whole target, as data its tests read, not the area it lies in; and what it
    /// declares routes the target to no suite of its own (a `CallsTests` suite there adds no `calls` run).
    @Test func excludedFixtureSelectsItsWholeTargetAndNoSuiteOfItsOwn() async throws {
        // Arrange
        let fixture = try AffectedFixture.make()
        let path = "Tests/FabricIntegrationTests/Fixtures/Calls/VideoCallsTests.swift"
        let url = fixture.root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "struct VideoCallsTests {\n    @Test func connects() {}\n}\n".write(to: url, atomically: true, encoding: .utf8)

        // Act
        let result = try await fixture.map([path])

        // Assert
        #expect(result.selection == ["FabricIntegrationTests"])
        #expect(result.suites == ["integration": #"^(?:FabricIntegrationTests\.)"#])
    }

    /// The graph comes from the dump cached under the manifest's SHA-256: a manifest SwiftPM could not even evaluate
    /// maps through its cached dump, and no `swift package` call is made.
    @Test func cachedDumpOfTheManifestIsUsedWithoutEvaluatingIt() async throws {
        // Arrange
        let fixture = try AffectedFixture.make()

        // Act
        let result = try await fixture.map(["Sources/FabricSync/Engine/Engine.swift"], useCache: true)

        // Assert
        #expect(result.selection == ["FabricIntegrationTests/SyncEngine", "FabricSyncTests/SyncEngine"])
    }

    /// A test that reads a doc without a docs edge selecting it stops the mapper, whatever the change: the Login
    /// helper opens docs/GUIDE.md and the SyncEngine test reads it through the helper's type, so both areas are named;
    /// a comment, prose in a literal and a quote inside a multi-line literal are no reads.
    @Test func docReaderWithoutAnEdgeFailsTheMapping() async throws {
        // Arrange
        let fixture = try AffectedFixture.make()
        try fixture.write(AffectedFixture.docReaders)

        // Act
        let result = try await fixture.mapAllowingFailure(["Sources/FabricAccount/Account.swift"])

        // Assert
        #expect(result.status == 2)
        #expect(result.standardError.contains(
            "FabricIntegrationTests/Login reads docs/GUIDE.md (Tests/FabricIntegrationTests/Login/GuideTable.swift), but no path edge"))
        #expect(result.standardError.contains(
            "FabricIntegrationTests/SyncEngine reads docs/GUIDE.md (Tests/FabricIntegrationTests/SyncEngine/GuideTests.swift), but no path edge"))
        #expect(!result.standardError.contains("FabricSyncTests"))
        #expect(!result.standardError.contains("NOTES.md"))
    }

    /// With the edge, a change to the doc selects the areas that read it, as a normal change that also lints; a doc
    /// no test reads stays docs-only and runs lint alone.
    @Test func docEdgeSelectsItsReadersAndAnUnreadDocStaysLintOnly() async throws {
        // Arrange
        let fixture = try AffectedFixture.make()
        try fixture.write(AffectedFixture.docReaders.merging([
            "scripts/test-runtime-edges.txt": AffectedFixture.edges + AffectedFixture.guideEdge,
        ]) { _, edge in edge })

        // Act
        let read = try await fixture.map(["docs/GUIDE.md"])
        let unread = try await fixture.map(["docs/NOTES.md"])

        // Assert
        #expect(read.tier == "normal")
        #expect(read.lint)
        #expect(read.selection == ["FabricIntegrationTests/Login", "FabricIntegrationTests/SyncEngine"])
        #expect(read.suites.keys.sorted() == ["integration"])
        #expect(unread.tier == "docs-only")
        #expect(unread.lint)
        #expect(unread.selection == [])
        #expect(unread.suites == [:])
    }

    /// In a git work tree a doc is what git tracks (or an untracked file under docs/ git does not ignore): a test
    /// naming an ignored build/x.md that exists on disk, as the runner's tests name build/test-report.md (which every
    /// scripts/test.sh run writes at the root), or an untracked DRAFT.md at the root, reads no doc, so the mapping
    /// succeeds; the tracked docs/GUIDE.md and a new docs/NEW.md its helper opens are still read and selected.
    @Test func ignoredOrUntrackedMarkdownATestNamesIsNoDocRead() async throws {
        // Arrange
        let fixture = try AffectedFixture.make()
        try fixture.write(AffectedFixture.docReaders.merging([
            "scripts/test-runtime-edges.txt": AffectedFixture.edges + AffectedFixture.guideEdge
                + "docs/NEW.md -> FabricIntegrationTests/Login  # GuideTable\n",
            ".gitignore": "/build/\n/.build/\n/graph.json\n",
            "Tests/FabricSyncTests/SyncEngine/ReportTests.swift": #"""
                import Foundation

                enum ScratchReport {
                    static let report = URL(filePath: NSTemporaryDirectory()).appending(path: "build/x.md")
                    static let draft = URL(filePath: NSTemporaryDirectory()).appending(path: "DRAFT.md")
                }

                struct ReportTests {
                    @Test func writesTheReport() { _ = (ScratchReport.report, ScratchReport.draft) }
                }

                """#,
        ]) { _, edge in edge })
        try await fixture.git(["init", "-q"])
        try await fixture.git(["add", "-A"])
        try await fixture.git(["commit", "-q", "-m", "Fixture"])
        try fixture.write([
            "build/x.md": "# Report\n", "DRAFT.md": "# Draft\n",
            "docs/NEW.md": "# New\n",
            "Tests/FabricIntegrationTests/Login/NewTable.swift": #"""
                enum NewTable {
                    static let path = "docs/NEW.md"
                }

                """#,
        ])

        // Act
        let report = try await fixture.mapAllowingFailure(["build/x.md"])
        let draft = try await fixture.mapAllowingFailure(["DRAFT.md"])
        let guide = try await fixture.map(["docs/GUIDE.md"])
        let new = try await fixture.map(["docs/NEW.md"])

        // Assert
        #expect(report.status == 0, "\(report.standardError)")
        #expect(draft.status == 0, "\(draft.standardError)")
        #expect(guide.selection == ["FabricIntegrationTests/Login", "FabricIntegrationTests/SyncEngine"])
        #expect(new.selection == ["FabricIntegrationTests/Login"])
    }

    /// A docs edge that names a target none of whose tests read the doc is stale and stops the mapper, so an edge
    /// cannot outlive the test it was written for.
    @Test func docsEdgeNamingATargetThatDoesNotReadTheDocFailsTheMapping() async throws {
        // Arrange
        let fixture = try AffectedFixture.make()
        let stale = "docs/GUIDE.md -> FabricIntegrationTests/Login FabricIntegrationTests/SyncEngine FabricAccountTests  # stale\n"
        try fixture.write(AffectedFixture.docReaders.merging(["scripts/test-runtime-edges.txt": AffectedFixture.edges + stale]) { _, edge in edge })

        // Act
        let result = try await fixture.mapAllowingFailure(["Sources/FabricAccount/Account.swift"])

        // Assert
        #expect(result.status == 2)
        #expect(result.standardError.contains(
            "the docs edge docs/GUIDE.md -> FabricAccountTests, but no test of FabricAccountTests reads docs/GUIDE.md"))
        #expect(!result.standardError.contains("FabricIntegrationTests/Login reads"))
    }

    /// `scripts/test.sh affected` maps the work tree's change against develop and runs each suite that holds a
    /// selected target once, narrowed to the selection: unit to FabricSyncTests, integration to the SyncEngine area's
    /// files; no lint for a source change.
    @Test func runnerRunsEachSelectedSuiteOnceNarrowedToTheSelection() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        try AffectedFixture.populate(repository.repositoryRoot, scripts: true)
        try await repository.git(["add", "-A"])
        try await repository.git(["commit", "-q", "-m", "Fixture graph"])
        try await repository.git(["checkout", "-q", "-b", "change"])
        try "// changed\n".write(
            to: repository.repositoryRoot.appending(path: "Sources/FabricSync/Engine/Engine.swift"), atomically: true, encoding: .utf8)
        let syncUnit = TestID(module: "FabricSyncTests", suites: ["EngineTests"], function: "runs()", file: "EngineTests.swift")
        let engineArea = TestID(
            module: "FabricIntegrationTests", suites: ["SyncEngineTests"], function: "syncs()", file: "SyncEngineTests.swift")
        let loginArea = TestID(module: "FabricIntegrationTests", suites: ["LoginTests"], function: "logs()", file: "LoginTests.swift")

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["affected"], environment: repository.environment)
        let calls = try repository.lines(of: repository.swiftLog).filter { $0.hasPrefix("test ") }
        let selections = try calls.map { try SwiftTestingSelection(words: $0.split(separator: " ").map(String.init)) }

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(selections.count == 2)
        #expect(selections.map { [syncUnit, engineArea, loginArea].filter($0.selects) } == [[syncUnit], [engineArea]])
        #expect(try repository.lines(of: repository.lintLog).isEmpty)
    }

    /// A docs-only change runs lint and nothing else: one whole lint call (no rule skipped, so L6 runs its own build),
    /// no build of the runner's and no `swift test`.
    @Test func runnerRunsLintAloneForADocsOnlyChange() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        try AffectedFixture.populate(repository.repositoryRoot, scripts: true)
        try await repository.git(["add", "-A"])
        try await repository.git(["commit", "-q", "-m", "Fixture graph"])
        try await repository.git(["checkout", "-q", "-b", "change"])
        let docs = repository.repositoryRoot.appending(path: "docs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        try "# Notes\n".write(to: docs.appending(path: "NOTES.md"), atomically: true, encoding: .utf8)

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["affected"], environment: repository.environment)

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(try repository.lines(of: repository.lintLog) == ["unset"])
        #expect(try repository.lines(of: repository.swiftLog).isEmpty)
    }

    /// A change that both lints (a doc) and selects a suite (a source file) lints in two halves around the suite's
    /// build, as `all` does: every rule but L6 before it, L6 on the graphs it wrote into the package's
    /// `.build/symbolgraphs` right after it, and only then `swift test`.
    @Test func runnerLintsAllButL6BeforeTheBuildAndL6AfterItWhenTheChangeLintsAndSelectsASuite() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        try AffectedFixture.populate(repository.repositoryRoot, scripts: true)
        try await repository.git(["add", "-A"])
        try await repository.git(["commit", "-q", "-m", "Fixture graph"])
        try await repository.git(["checkout", "-q", "-b", "change"])
        let docs = repository.repositoryRoot.appending(path: "docs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        try "# Notes\n".write(to: docs.appending(path: "NOTES.md"), atomically: true, encoding: .utf8)
        try "// changed\n".write(
            to: repository.repositoryRoot.appending(path: "Sources/FabricSync/Engine/Engine.swift"), atomically: true, encoding: .utf8)
        var root = repository.repositoryRoot.resolvingSymlinksInPath().path(percentEncoded: false)
        if root.hasSuffix("/") { root.removeLast() }

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["affected"], environment: repository.environment)
        let order = try repository.lines(of: repository.environmentLog).map { String($0.split(separator: "\t").first ?? "") }
        let calls = try repository.lines(of: repository.swiftLog)

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(try repository.lines(of: repository.lintLog) == [
            "unset\t--skip-rules L6",
            "unset\t--rules L6 --symbol-graphs \(root)/.build/symbolgraphs",
        ])
        #expect(Array(order.prefix(4)) == ["lint", "swift", "swift", "lint"])
        #expect(calls.filter { $0.hasPrefix("test ") }.count == 2)
    }
}

/// What `scripts/affected.py` printed (the parts the tests read).
struct AffectedResult: Decodable {
    /// One changed path's own mapping (`--per-path`).
    struct PathMapping: Decodable {
        /// The rule that mapped it: wide, docs, source, test, scripts, edge, none or unknown.
        let kind: String
        /// The test targets and `Target/Area` areas it selects.
        let tests: [String]
        /// What it reaches that only opt-in runs use.
        let notRun: [String]
        /// Whether it runs lint.
        let lint: Bool
        /// Whether an edge declares that nothing reads it.
        let none: Bool

        /// Whether a change of this path selects `referrer` (`Target` or `Target/Area`): the referrer itself, its
        /// whole target, or the opt-in target that is reported as not run.
        func reaches(_ referrer: String) -> Bool {
            let target = String(referrer.split(separator: "/").first ?? "")
            return tests.contains(referrer) || tests.contains(target) || notRun.contains(target)
        }
    }

    /// One selected test target.
    struct Target: Decodable {
        /// Its name.
        let target: String
        /// The scripts/test.sh suite that runs it.
        let suite: String
    }

    /// none, docs-only, normal, wide-only, mixed or everything.
    let tier: String
    /// Whether an unknown path turned the run into `all`.
    let everything: Bool
    /// Whether lint runs.
    let lint: Bool
    /// The wide paths.
    let wide: [String]
    /// The paths no rule maps.
    let unknown: [String]
    /// The selected test targets and areas, sorted.
    let selection: [String]
    /// Area-mapped targets the graph reached but no area of the change names.
    let narrowedOut: [String]
    /// The selected targets with their suites.
    let targets: [Target]
    /// Per suite, the pattern that narrows it.
    let suites: [String: String]
    /// Each path's own mapping, with `--per-path`.
    let paths: [String: PathMapping]?
}

/// The mapper run over this repository with the package graph SwiftPM evaluated (``EvaluatedManifest``).
enum AffectedRepository {
    /// Maps `paths` (one per line in a scratch file) and decodes the JSON.
    static func map(_ paths: [String], perPath: Bool = false) async throws -> AffectedResult {
        let scratch = try Tooling.makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let graph = scratch.appending(path: "graph.json")
        let list = scratch.appending(path: "paths.txt")
        try await EvaluatedManifest.checkedIn().dump.write(to: graph)
        try (paths.joined(separator: "\n") + "\n").write(to: list, atomically: true, encoding: .utf8)
        return try await AffectedScript.run(
            repository: Tooling.repositoryRoot,
            arguments: ["--graph", graph.path(percentEncoded: false), "--paths-from", list.path(percentEncoded: false)]
                + (perPath ? ["--per-path"] : []))
    }

    /// Every file of the work tree that git does not ignore, committed or not (`git ls-files --cached --others
    /// --exclude-standard`, less files deleted from the work tree), so the result depends on the files alone, as the
    /// runner's tree hash does.
    static func trackedFiles() async throws -> [String] {
        try await trackedOnce.value()
    }

    /// Every tracked path mapped at once with `--per-path`: the repository does not change while a test process runs,
    /// so the process maps it once, in the scratch scope of the first test that asks, and the tests read that result.
    static func everyTrackedPath() async throws -> AffectedResult {
        try await everyTrackedOnce.value()
    }

    /// The one listing of tracked files per process.
    private static let trackedOnce = ProcessOnce<[String]> {
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/git"),
            arguments: ["-C", Tooling.repositoryRoot.path(percentEncoded: false), "ls-files", "--cached", "--others", "--exclude-standard"])
        let root = Tooling.repositoryRoot
        return Set(result.standardOutput.split(separator: "\n").map(String.init))
            .filter { FileManager.default.fileExists(atPath: root.appending(path: $0).path(percentEncoded: false)) }.sorted()
    }

    /// The one mapping of every tracked path per process.
    private static let everyTrackedOnce = ProcessOnce<AffectedResult> { try await map(trackedFiles(), perPath: true) }
}

/// Runs `scripts/affected.py` under the system Python, isolated (`-I`), as scripts/test.sh runs it.
enum AffectedScript {
    /// Runs the script with `--repo repository` and `arguments`; a non-zero exit throws with its message.
    static func run(repository: URL, arguments: [String], script: URL = Tooling.script("affected.py")) async throws -> AffectedResult {
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/python3"),
            arguments: ["-I", script.path(percentEncoded: false), "--repo", repository.path(percentEncoded: false)] + arguments)
        guard result.status == 0 else {
            throw ToolingError.runnerCallsUnexpected("affected.py exited \(result.status): \(result.standardError)")
        }
        return try JSONDecoder().decode(AffectedResult.self, from: Data(result.standardOutput.utf8))
    }
}

/// An executable a test area or target launches.
struct ExecutableLaunch: Hashable, CustomStringConvertible {
    /// `Target` or `Target/Area` of the launching test file.
    let referrer: String
    /// The executable target's name.
    let executable: String

    /// The pair, for failure messages.
    var description: String { "\(referrer) -> \(executable)" }
}

/// A repository path a test area or target reads, runs or drives.
struct RuntimeRead: Hashable, CustomStringConvertible {
    /// `Target` or `Target/Area` of the reading test file.
    let referrer: String
    /// The tracked path read.
    let path: String

    /// The pair, for failure messages.
    var description: String { "\(referrer) reads \(path)" }
}

/// What the test sources do at run time, read from their code lines (comment lines skipped), independently of the
/// mapper: the oracle the mapping is checked against.
enum SourceReferences {
    /// Test folders whose tests no suite of `all` runs (opt-in platform checks, interface-driven XCUITests).
    static let optInFolders = ["Tests/Platform/", "Tests/XCUI/"]

    /// This file: its expectations name executables, repository files and peers as data, never to use them.
    static let oracleFile = "Tests/FabricToolingTests/AffectedSelectionTests.swift"

    /// Files whose docs/ literals are no reads, as scripts/affected.py's DOC_READ_EXEMPT has them (besides this file):
    /// the permission option test names docs/ only to leave it out of its scan of every tracked file.
    static let docReadExempt: Set<String> = ["Tests/FabricToolingTests/PermissionRequestOptionTests.swift"]

    /// The Swift test files the oracle reads, with their code, read once per process like ``AffectedRepository``.
    static func testFiles() async throws -> [TestSource] {
        try await testFilesOnce.value()
    }

    /// Comment lines (`//`, `///`, after any indentation), which the oracle leaves out: they name files and peers
    /// without using them.
    private static let commentLine = #"(?m)^[ \t]*//.*$"#

    /// The one reading of the test files per process.
    private static let testFilesOnce = ProcessOnce<[TestSource]> {
        let comments = try NSRegularExpression(pattern: commentLine)
        return try await AffectedRepository.trackedFiles().filter { path in
            path.hasPrefix("Tests/") && path.hasSuffix(".swift") && path != oracleFile && !optInFolders.contains { path.hasPrefix($0) }
        }.map { path in
            let text = try String(contentsOf: Tooling.repositoryRoot.appending(path: path), encoding: .utf8)
            let code = comments.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
            return TestSource(path: path, code: code)
        }
    }

    /// Every match of an ICU pattern in `text`, as the text of each capture group that took part (ICU's matcher, since
    /// the Swift regex engine of a debug build takes seconds over the test sources).
    static func captures(of pattern: NSRegularExpression, in text: String) -> [[String]] {
        pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { match in
            (1..<match.numberOfRanges).compactMap { Range(match.range(at: $0), in: text).map { String(text[$0]) } }
        }
    }

    /// `Target`, or `Target/Area` for a target of scripts/area-map.json, of a test file.
    static func referrer(of path: String, map: AreaMapFile) -> String {
        let parts = path.split(separator: "/").map(String.init)
        let target = parts[1]
        guard map.areas[target] != nil else { return target }
        return "\(target)/\(parts.count > 3 ? parts[2] : "(root)")"
    }

    /// Test files that read `FABRIC_HOST_BIN`, or find the build products folder and name an executable in it.
    static func executableLaunches(executables: Set<String>) async throws -> Set<ExecutableLaunch> {
        let map = try AreaMapFile.load()
        var launches: Set<ExecutableLaunch> = []
        for file in try await testFiles() {
            let code = file.code
            let referrer = referrer(of: file.path, map: map)
            if code.contains("FABRIC_HOST_BIN") {
                launches.insert(ExecutableLaunch(referrer: referrer, executable: "FabricHost"))
            }
            guard code.contains("bundleURL.deletingLastPathComponent()") || code.contains("HostExecutable.url(") else { continue }
            for executable in executables where code.contains("appending(path: \"\(executable)\"") {
                launches.insert(ExecutableLaunch(referrer: referrer, executable: executable))
            }
        }
        return launches
    }

    /// Repository paths named as string literals in test code: an exact tracked file, or (outside Sources/) a folder
    /// with every tracked file under it.
    static func repositoryReads(tracked: [String]) async throws -> Set<RuntimeRead> {
        let map = try AreaMapFile.load()
        let trackedSet = Set(tracked)
        var reads: Set<RuntimeRead> = []
        for file in try await testFiles() {
            let referrer = referrer(of: file.path, map: map)
            let named = try namedPaths(in: file.code, tracked: trackedSet)
                .filter { !(docReadExempt.contains(file.path) && $0.hasPrefix("docs/")) }
            reads.formUnion(named.map { RuntimeRead(referrer: referrer, path: $0) })
        }
        return reads
    }

    /// The tracked files one piece of test code names, in the order it names them. A path handed to a file or process
    /// API is a string literal of its own, so only a path that closes its literal, or that interpolation continues
    /// (`"Tests/Fixtures/spec/\(name)"`), counts: an exact tracked file as itself, a folder outside Sources/ as every
    /// tracked file under it. A path that more literal text follows is text, not a read: the location of an expected
    /// lint finding (`"Sources/FabricHost/Launch/HostProcess.swift:12: ..."`, relative to a fixture root), a line of an
    /// allow or debt list written into a fixture, or a message.
    static func namedPaths(in code: String, tracked: Set<String>) throws -> [String] {
        try captures(of: pathLiteral.get(), in: code).flatMap { $0 }.flatMap { named -> [String] in
            if tracked.contains(named) {
                return [named]
            }
            guard !named.hasPrefix("Sources/") else { return [] }
            let folder = named.hasSuffix("/") ? named : named + "/"
            return tracked.filter { $0.hasPrefix(folder) }.sorted()
        }
    }

    /// A repository path opening a string literal and followed by the closing quote or the start of an interpolation
    /// (a lookahead, so the capture is the path alone). Compiled once per process.
    private static let pathLiteral = Result<NSRegularExpression, any Error> {
        try NSRegularExpression(pattern: #""((?:Sources|Tests|scripts|Packaging|Localization|docs)/[A-Za-z0-9_./-]*)(?="|\\\()"#)
    }

    /// Python peers test code starts or drives: by file name (`call_peer.py`, or `"call_peer"` for a name with an
    /// underscore), by folder (`Peers/calls`), or by an `ext_<owner>_` command of an extension module. Each code line is
    /// scanned once for those token shapes, and each token found is looked up among the peers' names.
    static func peerUses(tracked: [String]) async throws -> Set<RuntimeRead> {
        let map = try AreaMapFile.load()
        var peersByName: [String: [String]] = [:]
        for peer in tracked where peer.hasPrefix("Tests/Peers/") && peer.hasSuffix(".py") {
            let parts = peer.split(separator: "/").map(String.init)
            let stem = String(parts[parts.count - 1].dropLast(3))
            var names = ["\(stem).py", "Peers/\(parts[2])"]
            if stem.contains("_") {
                names.append("\"\(stem)\"")
            }
            if let owner = stem.firstMatch(of: #/^ext_[a-z]+_/#) {
                names.append("\"\(owner.output)")
            }
            for name in names {
                peersByName[name, default: []].append(peer)
            }
        }
        let token = try NSRegularExpression(pattern: #"([A-Za-z0-9_]+\.py)\b|(Peers/[A-Za-z0-9_]+)|("ext_[a-z]+_)|("[a-z0-9]+_[a-z0-9_]+")"#)
        var uses: Set<RuntimeRead> = []
        for file in try await testFiles() {
            let referrer = referrer(of: file.path, map: map)
            for name in captures(of: token, in: file.code).flatMap({ $0 }) {
                uses.formUnion((peersByName[name] ?? []).map { RuntimeRead(referrer: referrer, path: $0) })
            }
        }
        return uses
    }
}

/// One Swift test file and its code (comment lines left out).
struct TestSource {
    /// The file's repository path.
    let path: String
    /// Its text without comment lines.
    let code: String
}

/// scripts/area-map.json: each area-mapped target's area names.
struct AreaMapFile {
    /// Area names by target.
    let areas: [String: [String]]

    /// Reads the checked-in map.
    static func load() throws -> AreaMapFile {
        let data = try Data(contentsOf: Tooling.repositoryRoot.appending(path: "scripts/area-map.json"))
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let targets = object?["targets"] as? [String: [String: Any]] ?? [:]
        return AreaMapFile(areas: targets.mapValues { ($0["areas"] as? [String: Any])?.keys.sorted() ?? [] })
    }
}

/// The suites of scripts/test.sh's `run_suite` and the test targets each names with `--filter`.
enum RunnerSuites {
    /// Target -> suite for every `<suite>) swift_test <label> ... --filter <Target>Tests` line of `run_suite`.
    static func targetsNamedInRunSuite() throws -> [String: String] {
        let text = try String(contentsOf: Tooling.script("test.sh"), encoding: .utf8)
        let line = #/^\s*([a-z]+)\)\s*swift_test\s+\S+\s+(.*)$/#.anchorsMatchLineEndings()
        var named: [String: String] = [:]
        for match in text.matches(of: line) {
            for target in match.output.2.matches(of: #/--filter\s+(Fabric[A-Za-z]+Tests)\b/#) {
                named[String(target.output.1)] = String(match.output.1)
            }
        }
        return named
    }
}

/// A throwaway repository with a graph of its own, for the mapper's rules and the runner's `affected` suite:
/// FabricAccount and FabricSync (which depends on it), each with an area-mapped own test target; FabricIntegrationTests
/// with the areas SyncEngine, Login, Host and Fixtures (a folder the manifest excludes from it); FabricHost, which
/// FabricIntegrationTests launches; and FabricToolingTests, which a change under scripts/ or a wide file outside
/// Sources selects.
struct AffectedFixture {
    /// The repository root.
    let root: URL

    /// The fixture's Package.swift: not a manifest SwiftPM could evaluate, so only its cached dump can map it.
    static let manifest = "// The fixture's manifest; scripts/affected.py reads the cached dump of it.\n"

    /// The cached dump of `manifest`.
    static let dump = """
        {"targets": [
          {"name": "FabricAccount", "type": "regular", "dependencies": [], "path": null},
          {"name": "FabricSync", "type": "regular", "dependencies": [{"byName": ["FabricAccount", null]}], "path": null},
          {"name": "FabricHost", "type": "executable", "dependencies": [{"byName": ["FabricSync", null]}], "path": null},
          {"name": "FabricAccountTests", "type": "test", "dependencies": [{"target": ["FabricAccount", null]}], "path": null},
          {"name": "FabricSyncTests", "type": "test", "dependencies": [{"target": ["FabricSync", null]}], "path": null},
          {"name": "FabricIntegrationTests", "type": "test", "dependencies": [{"target": ["FabricSync", null]}], "path": null,
           "exclude": ["Fixtures"]},
          {"name": "FabricToolingTests", "type": "test", "dependencies": [], "path": null}
        ]}
        """

    /// The fixture's area map.
    static let areaMap = """
        {"targets": {
          "FabricSyncTests": {"areas": {"SyncEngine": ["FabricSync/Engine"], "Login": ["FabricAccount"], "(root)": []}},
          "FabricIntegrationTests": {
            "areas": {"SyncEngine": ["FabricSync/Engine"], "Login": ["FabricAccount"], "Host": ["FabricHost"], "Fixtures": []}
          }
        }}
        """

    /// The fixture's runtime edges.
    static let edges = "FabricHost -> FabricIntegrationTests  # the integration tests launch the host\n"

    /// Files of the fixture: sources and one test file per area.
    static let files = [
        "Sources/FabricAccount/Account.swift": "struct Account {}\n",
        "Sources/FabricSync/Engine/Engine.swift": "struct Engine {}\n",
        "Sources/FabricSync/Other/Other.swift": "struct Other {}\n",
        "Sources/FabricHost/main.swift": "print(1)\n",
        "Tests/FabricAccountTests/AccountTests.swift": "@Test func opens() {}\n",
        "Tests/FabricSyncTests/SyncEngine/EngineTests.swift": "@Test func runs() {}\n",
        "Tests/FabricSyncTests/Login/SyncLoginTests.swift": "@Test func signsIn() {}\n",
        "Tests/FabricIntegrationTests/SyncEngine/SyncEngineTests.swift": "@Test func syncs() {}\n",
        "Tests/FabricIntegrationTests/Login/LoginTests.swift": "@Test func logs() {}\n",
        "Tests/FabricIntegrationTests/Host/HostTests.swift": "@Test func launches() {}\n",
        "Tests/FabricToolingTests/ScriptTests.swift": "@Test func lints() {}\n",
    ]

    /// Two docs and the code around them: a helper of the Login area that opens docs/GUIDE.md, a SyncEngine test
    /// that reads it through the helper's type, and a FabricSyncTests test that only names the doc in a comment, in
    /// prose and inside a multi-line literal (none a read).
    static let docReaders = [
        "docs/GUIDE.md": "# Guide\n",
        "docs/NOTES.md": "# Notes\n",
        "Tests/FabricIntegrationTests/Login/GuideTable.swift": #"""
            import Foundation

            enum GuideTable {
                static let root = URL(filePath: #filePath).deletingLastPathComponent()
                static var text: String { (try? String(contentsOf: root.appending(path: "docs/GUIDE.md"), encoding: .utf8)) ?? "" }
            }

            """#,
        "Tests/FabricIntegrationTests/SyncEngine/GuideTests.swift": #"""
            struct GuideTests {
                @Test func readsTheGuide() { #expect(!GuideTable.text.isEmpty) }
            }

            """#,
        "Tests/FabricSyncTests/SyncEngine/ProseTests.swift": #"""
            // Opens "docs/GUIDE.md" in a comment only; GuideTable is named here too.
            struct ProseTests {
                @Test func notes() {
                    let message = "see docs/GUIDE.md for the steps"
                    let quoted = """
                        "docs/GUIDE.md"
                        """
                    _ = (message, quoted)
                }
            }

            """#,
    ]

    /// The docs edge of `docReaders`: the two areas that read docs/GUIDE.md.
    static let guideEdge = "docs/GUIDE.md -> FabricIntegrationTests/Login FabricIntegrationTests/SyncEngine  # GuideTable and GuideTests\n"

    /// A fixture in a new scratch folder.
    static func make() throws -> AffectedFixture {
        let root = try Tooling.makeScratchDirectory()
        try populate(root, scripts: false)
        return AffectedFixture(root: root)
    }

    /// Writes the fixture into `root`: the manifest and its cached dump, the area map, the edges and the files; with
    /// `scripts`, a copy of scripts/affected.py as well (for the runner, which runs the copy beside it).
    static func populate(_ root: URL, scripts: Bool) throws {
        let digest = sha256(Data(manifest.utf8))
        let entries = files.merging([
            "Package.swift": manifest, "scripts/area-map.json": areaMap, "scripts/test-runtime-edges.txt": edges,
            ".build/affected/dump-\(digest).json": dump,
        ]) { first, _ in first }
        for (path, text) in entries {
            let url = root.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        if scripts {
            try FileManager.default.copyItem(at: Tooling.script("affected.py"), to: root.appending(path: "scripts/affected.py"))
        }
    }

    /// Maps `paths` in the fixture, through the cached dump when `useCache` is set, else through the dump given
    /// with --graph.
    func map(_ paths: [String], useCache: Bool = false) async throws -> AffectedResult {
        var arguments = ["--paths"] + paths
        if !useCache {
            let graph = root.appending(path: "graph.json")
            try Self.dump.write(to: graph, atomically: true, encoding: .utf8)
            arguments += ["--graph", graph.path(percentEncoded: false)]
        }
        return try await AffectedScript.run(repository: root, arguments: arguments)
    }

    /// Writes `files` (path to text) into the fixture, replacing what is there.
    func write(_ files: [String: String]) throws {
        for (path, text) in files {
            let url = root.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    /// Runs git in the fixture with the fixed identity and configuration of ``Tooling/gitIsolation``, failing the
    /// test's setup when git fails.
    func git(_ arguments: [String]) async throws {
        let result = try await Tooling.run(URL(filePath: "/usr/bin/git"), arguments: ["-C", root.path(percentEncoded: false)] + arguments)
        guard result.status == 0 else {
            throw ToolingError.scratchSetupFailed("git \(arguments.joined(separator: " ")): \(result.standardError)")
        }
    }

    /// Maps `paths` in the fixture through the dump given with --graph, for a run that may fail: its exit status and
    /// standard error.
    func mapAllowingFailure(_ paths: [String]) async throws -> ProcessResult {
        let graph = root.appending(path: "graph.json")
        try Self.dump.write(to: graph, atomically: true, encoding: .utf8)
        return try await Tooling.run(
            URL(filePath: "/usr/bin/python3"),
            arguments: ["-I", Tooling.script("affected.py").path(percentEncoded: false), "--repo", root.path(percentEncoded: false),
                        "--graph", graph.path(percentEncoded: false), "--paths"] + paths)
    }

    /// The SHA-256 of `data` in hexadecimal, the name scripts/affected.py gives the cached dump of a manifest.
    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { byte in
            let digits = String(byte, radix: 16)
            return byte < 16 ? "0" + digits : digits
        }.joined()
    }
}
