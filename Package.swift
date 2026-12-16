// swift-tools-version: 6.2
import Foundation
import PackageDescription

/// Settings applied to every target so the conventions of BB 0.2 are compiler-enforced (BB F12).
let strict: [SwiftSetting] = [
    .swiftLanguageMode(.v6),
    .enableUpcomingFeature("ExistentialAny"),
    .enableUpcomingFeature("InternalImportsByDefault"),
    .enableUpcomingFeature("MemberImportVisibility"),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
    .strictMemorySafety(),
    .treatAllWarnings(as: .error),
]

/// Compiler settings of debug builds of every Swift target, sources and tests; release builds are unchanged.
///
/// - No debug information. Nothing here attaches a debugger or reads DWARF: crashes are named from the symbol table,
///   and test failures carry their file and line from the testing macros. Generating it cost about 6% of compiling
///   (line tables alone still cost most of that). The build system passes `-g` after the package's own flags, so
///   `-gnone` goes to the frontend, where the last debug option wins.
/// - Six batches per module. The build system hands every module's driver `-j16`, so a module with sixteen or more
///   files to recompile is split into sixteen frontend jobs, and every job loads the module's imports and checks the
///   declarations its files use again, about 1 to 15 billion instructions each in this package.
let debugBuildSettings: [SwiftSetting] = [
    .unsafeFlags(["-Xfrontend", "-gnone", "-driver-batch-count", "6"], .when(configuration: .debug))
]

/// What a node becomes in the package.
enum NodeKind {
    /// A library target with `strict` settings.
    case library
    /// A library target whose declarations default to the main actor.
    case mainActorLibrary
    /// A library linked only by tests, the host and the benchmark.
    case testSupport
    /// An executable target with its default isolation, linker settings and the modules the compiler imports
    /// implicitly into every file (the role dispatch names `LaunchRole` of FabricCore without importing it, G8).
    case executable(TargetIsolation, linker: [LinkerSetting], implicitImports: [String])
    /// A prebuilt XCFramework at a path inside the package.
    case binary(path: String)
    /// A C-family target that only declares an Objective-C interface for Swift, with no Swift sources and no tests.
    case headers
    /// A C library the app links, with no Swift sources and no tests of its own: code that must run inside a signal
    /// handler, which Swift cannot write safely (`FabricCrashFile`, the test copy's crash file of BB 1.6.1).
    case cLibrary
    /// A C-family test-support target, linked only by test targets: code that must run as a test bundle loads, before
    /// any test, which Swift cannot (the AppKit beep guard of docs/TESTING.md section 2 "Devices").
    case cTestSupport
}

/// Default actor isolation of a target's declarations.
enum TargetIsolation {
    /// No default isolation (`strict` settings).
    case none
    /// `.defaultIsolation(MainActor.self)` added to `strict`.
    case mainActor
}

/// One target of the graph with its level and direct dependencies.
struct Node {
    /// Target name.
    let name: String
    /// Layer; dependencies must have a strictly lower level (G1).
    let level: Int
    /// Target kind.
    let kind: NodeKind
    /// Direct dependencies by name, without the implicit ones.
    let deps: [String]
}

/// Linker settings of an executable that links the WebRTC binary framework (BB F9).
let webRTCRpaths: [LinkerSetting] = [
    .unsafeFlags([
        "-Xlinker", "-rpath", "-Xlinker", "@executable_path",
        "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
    ])
]

/// The graph of BB 1.1, one row per target.
let nodes: [Node] = [
    Node(name: "FabricJSON", level: 0, kind: .library, deps: []),
    Node(name: "FabricSQLite", level: 0, kind: .library, deps: []),
    Node(name: "FabricOrdering", level: 0, kind: .library, deps: []),
    Node(name: "WebRTC", level: 0, kind: .binary(path: ".tools/vendor/WebRTC.xcframework"), deps: []),
    Node(name: "FabricTestChannel", level: 0, kind: .testSupport, deps: []),
    Node(name: "FabricTestScratch", level: 0, kind: .testSupport, deps: []),
    Node(name: "FabricTestBeeps", level: 0, kind: .cTestSupport, deps: []),
    Node(name: "FabricTestSearchQuality", level: 0, kind: .testSupport, deps: []),
    Node(name: "FabricTestViews", level: 0, kind: .testSupport, deps: []),
    Node(name: "FabricCrashFile", level: 0, kind: .cLibrary, deps: []),
    Node(name: "FabricTestScratchTesting", level: 1, kind: .testSupport, deps: ["FabricTestScratch", "FabricTestBeeps"]),
    Node(name: "FabricWebRTCAudio", level: 1, kind: .headers, deps: ["WebRTC"]),
    Node(name: "FabricCore", level: 1, kind: .library, deps: ["FabricJSON", "FabricCrashFile"]),
    Node(name: "FabricMCPRelay", level: 1, kind: .library, deps: []),
    Node(name: "FabricProtocol", level: 2, kind: .library, deps: []),
    Node(name: "FabricComponents", level: 2, kind: .mainActorLibrary, deps: []),
    Node(name: "FabricMCP", level: 2, kind: .library, deps: ["FabricMCPRelay"]),
    Node(name: "FabricMCPTesting", level: 3, kind: .testSupport, deps: ["FabricMCP"]),
    Node(name: "FabricMCPBridge", level: 3, kind: .executable(.none, linker: [], implicitImports: []), deps: ["FabricMCPRelay"]),
    Node(name: "FabricCrypto", level: 2, kind: .library, deps: []),
    Node(name: "FabricStore", level: 2, kind: .library, deps: ["FabricSQLite"]),
    Node(name: "FabricTestHarness", level: 2, kind: .testSupport, deps: ["FabricTestScratch"]),
    Node(name: "FabricTestTime", level: 2, kind: .testSupport, deps: []),
    Node(name: "FabricAPI", level: 3, kind: .library, deps: ["FabricProtocol", "FabricCrypto"]),
    Node(name: "FabricWork", level: 3, kind: .library, deps: ["FabricStore"]),
    Node(name: "FabricPush", level: 3, kind: .library, deps: ["FabricProtocol"]),
    Node(name: "FabricRichText", level: 3, kind: .library, deps: ["FabricProtocol"]),
    Node(name: "FabricStringsBase", level: 3, kind: .library, deps: []),
    Node(name: "FabricStrings", level: 4, kind: .library, deps: ["FabricStringsBase"]),
    Node(name: "FabricTestStore", level: 3, kind: .testSupport, deps: ["FabricStore", "FabricSQLite", "FabricTestScratch", "FabricTestTime"]),
    Node(name: "FabricNet", level: 4, kind: .library, deps: ["FabricAPI", "FabricProtocol"]),
    Node(name: "FabricE2EE", level: 4, kind: .library, deps: ["FabricCrypto", "FabricProtocol", "FabricStore", "FabricWork", "FabricAPI"]),
    Node(name: "FabricAccount", level: 4, kind: .library, deps: ["FabricAPI", "FabricStore", "FabricWork", "FabricCrypto", "FabricProtocol"]),
    Node(name: "FabricVoIP", level: 4, kind: .library, deps: ["FabricProtocol", "FabricStore", "FabricWork", "FabricAPI"]),
    Node(name: "FabricMedia", level: 4, kind: .library, deps: ["FabricAPI", "FabricCrypto", "FabricProtocol", "FabricSQLite"]),
    Node(name: "FabricTextLayout", level: 4, kind: .library, deps: ["FabricRichText", "FabricProtocol"]),
    Node(name: "FabricTestServer", level: 4, kind: .testSupport, deps: ["FabricAPI", "FabricCrypto", "FabricProtocol", "FabricTestTime"]),
    Node(name: "FabricSync", level: 5, kind: .library, deps: ["FabricE2EE", "FabricCrypto", "FabricWork", "FabricStore", "FabricAPI", "FabricProtocol", "FabricPush", "FabricRichText"]),
    Node(name: "FabricSearch", level: 5, kind: .library, deps: ["FabricStore", "FabricWork", "FabricRichText", "FabricProtocol", "FabricSQLite"]),
    Node(name: "FabricCallMedia", level: 5, kind: .library, deps: ["FabricVoIP", "FabricProtocol", "WebRTC", "FabricWebRTCAudio"]),
    Node(name: "FabricSearchEngine", level: 6, kind: .library, deps: ["FabricSearch", "FabricStore", "FabricRichText"]),
    Node(name: "FabricSearchWiring", level: 7, kind: .library, deps: ["FabricSearchEngine", "FabricSearch", "FabricNotify", "FabricSync", "FabricStore"]),
    Node(name: "FabricNotify", level: 6, kind: .library, deps: ["FabricSync", "FabricE2EE", "FabricVoIP", "FabricPush", "FabricRichText", "FabricStringsBase", "FabricWork", "FabricStore", "FabricProtocol"]),
    Node(name: "FabricRuntime", level: 7, kind: .library, deps: ["FabricNotify", "FabricSync", "FabricSearch", "FabricE2EE", "FabricAccount", "FabricNet", "FabricVoIP", "FabricWork", "FabricStore", "FabricAPI", "FabricPush", "FabricProtocol", "FabricRichText"]),
    Node(name: "FabricPlatform", level: 8, kind: .library, deps: ["FabricRuntime", "FabricNotify", "FabricStore", "FabricNet", "FabricAPI", "FabricAccount", "FabricMCP", "FabricMCPRelay"]),
    Node(name: "FabricPresentation", level: 8, kind: .mainActorLibrary, deps: ["FabricOrdering", "FabricRuntime", "FabricNotify", "FabricSync", "FabricSearch", "FabricE2EE", "FabricAccount", "FabricWork", "FabricStore", "FabricProtocol", "FabricAPI", "FabricVoIP", "FabricMedia", "FabricRichText", "FabricTextLayout"]),
    Node(name: "FabricAgentAccess", level: 8, kind: .library, deps: ["FabricMCP", "FabricRuntime", "FabricNotify", "FabricSync", "FabricSearch", "FabricE2EE", "FabricAccount", "FabricNet", "FabricVoIP", "FabricWork", "FabricPush", "FabricStore", "FabricAPI", "FabricProtocol", "FabricRichText", "FabricCrypto"]),
    Node(name: "FabricTestDoubles", level: 8, kind: .testSupport, deps: ["FabricRuntime", "FabricAPI", "FabricNet", "FabricAccount", "FabricNotify", "FabricStore", "FabricVoIP", "FabricE2EE", "FabricPush", "FabricTestScratch", "FabricTestTime", "FabricTestStore", "FabricTestServer"]),
    Node(name: "FabricUI", level: 9, kind: .mainActorLibrary, deps: ["FabricComponents", "FabricPresentation", "FabricPlatform", "FabricAccount", "FabricRichText", "FabricTextLayout", "FabricMedia", "FabricCallMedia", "FabricVoIP", "FabricProtocol", "FabricStore", "FabricWork", "FabricSync", "FabricStrings", "FabricAPI", "FabricRuntime", "FabricSearch", "FabricE2EE", "FabricCrypto", "FabricNotify", "FabricSQLite"]),
    Node(name: "FabricAgentAccessFixtures", level: 9, kind: .testSupport, deps: ["FabricAccount", "FabricAgentAccess", "FabricMCP", "FabricRuntime", "FabricTestDoubles", "FabricAPI", "FabricStore", "FabricSync", "FabricWork", "FabricProtocol", "FabricCrypto"]),
    Node(name: "FabricAgentRole", level: 9, kind: .library, deps: ["FabricAccount", "FabricAgentAccess", "FabricMCP", "FabricNet", "FabricNotify", "FabricPlatform", "FabricRichText", "FabricRuntime", "FabricSearch", "FabricSearchWiring", "FabricStore", "FabricStringsBase", "FabricSync", "FabricWork"]),
    Node(name: "FabricAppRole", level: 10, kind: .mainActorLibrary, deps: ["FabricComponents", "FabricUI", "FabricPresentation", "FabricPlatform", "FabricRuntime", "FabricAccount", "FabricAPI", "FabricCallMedia", "FabricE2EE", "FabricNet", "FabricNotify", "FabricRichText", "FabricStore", "FabricStrings", "FabricSync", "FabricTextLayout", "FabricVoIP", "FabricWork", "FabricSearch", "FabricSearchWiring", "FabricProtocol", "FabricMedia"]),
    Node(name: "FabricHostKit", level: 10, kind: .testSupport, deps: ["FabricAgentAccess", "FabricAgentAccessFixtures", "FabricRuntime", "FabricPlatform", "FabricTestDoubles", "FabricAccount", "FabricNet", "FabricNotify", "FabricStore", "FabricSync", "FabricE2EE", "FabricWork", "FabricCrypto", "FabricStringsBase", "FabricRichText", "FabricAPI", "FabricPresentation", "FabricSearch", "FabricMCP", "FabricMCPRelay", "FabricMCPTesting", "FabricTestTime"]),
    Node(name: "FabricHost", level: 11, kind: .executable(.none, linker: webRTCRpaths, implicitImports: []), deps: ["FabricHostKit"]),
    Node(name: "FabricBench", level: 10, kind: .executable(.none, linker: [], implicitImports: []), deps: ["FabricRuntime", "FabricTestDoubles", "FabricTextLayout", "FabricMedia", "FabricRichText", "FabricNet", "FabricAPI", "FabricSync", "FabricStore", "FabricProtocol", "FabricE2EE", "FabricCrypto", "FabricAccount", "FabricWork", "FabricTestScratch"]),
    Node(name: "FabricPlatformProbe", level: 10, kind: .executable(.none, linker: webRTCRpaths, implicitImports: []), deps: ["FabricPlatform", "FabricAccount", "FabricRuntime", "FabricNotify", "FabricStore", "FabricMCP", "FabricMCPTesting", "FabricUI", "FabricComponents"]),
    Node(name: "FabricTestDriver", level: 10, kind: .executable(.mainActor, linker: [.linkedFramework("ScreenCaptureKit")], implicitImports: []), deps: ["FabricTestChannel"]),
    Node(name: "Fabric", level: 11, kind: .executable(.none, linker: webRTCRpaths, implicitImports: ["FabricCore"]), deps: ["FabricAppRole", "FabricAgentRole"]),
]

/// Dependencies every target at level 2 or above gets without listing them (G1).
let implicitDeps = ["FabricCore", "FabricJSON"]

/// Direct dependencies of a node, implicit ones included; a headers target has none but its own.
func directDeps(_ node: Node) -> [String] {
    switch node.kind {
    case .headers, .cLibrary, .cTestSupport: node.deps
    case .library, .mainActorLibrary, .testSupport, .executable, .binary: node.level >= 2 ? node.deps + implicitDeps : node.deps
    }
}

/// Lookup by name.
let byName = Dictionary(uniqueKeysWithValues: nodes.map { ($0.name, $0) })

/// Every target reachable from `root`, `root` included.
func closure(of root: String) -> Set<String> {
    var seen: Set<String> = []
    var stack = [root]
    while let next = stack.popLast() {
        guard seen.insert(next).inserted, let node = byName[next] else { continue }
        stack.append(contentsOf: directDeps(node))
    }
    return seen
}

/// Ends the evaluation with `message` unless `condition` holds: the manifest writes the message and exits with status
/// 1, and SwiftPM refuses the package showing it. It exits rather than trapping as `precondition` does, because a trap
/// is a crash the system reports: each refused edit of `ManifestGraphTests` (several per tooling run) left a
/// `<folder>-manifest` crash report in `~/Library/Logs/DiagnosticReports` (282 on 2026-11-15).
func require(_ condition: Bool, _ message: String) {
    guard !condition else {
        return
    }
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(1)
}

for node in nodes {
    for dep in directDeps(node) {
        require(byName[dep] != nil, "unknown dependency \(node.name) -> \(dep)")
        require(byName[dep].map { $0.level < node.level } ?? false, "layering violation: \(node.name) -> \(dep)")  // G1
    }
}
// FabricSearch reads plaintext through its own SearchPlaintextSource; the adapter over EI's stored decryption
// results (DecryptedPayloadSearchSource) lives in FabricRuntime. Every module a target reaches is an input of all of
// its files, so a FabricSearch that reached FabricE2EE recompiled with its tests on every FabricE2EE change (2026-11-17).
require(!closure(of: "FabricSearch").contains("FabricE2EE"), "FabricSearch must not reach FabricE2EE")
// Derive both role boundaries from the graph so new test helpers stay out of every shipped process.
let testSupport: Set<String> = Set(nodes.compactMap { node in
    switch node.kind {
    case .testSupport, .cTestSupport: node.name
    default: nil
    }
})
let agentForbidden = testSupport.union([
    "FabricPresentation", "FabricUI", "FabricComponents", "FabricTextLayout", "FabricMedia", "FabricCallMedia", "WebRTC", "FabricWebRTCAudio", "FabricAppRole",
])
require(
    closure(of: "FabricAgentRole").isDisjoint(with: agentForbidden),
    "agent role reaches app-only code")  // G3
require(closure(of: "Fabric").isDisjoint(with: testSupport), "bundled executable links test support")  // G4
require(
    byName["Fabric"]?.deps.sorted() == ["FabricAgentRole", "FabricAppRole"],
    "the executable only dispatches roles")  // G8

/// Component tests deliberately build without the app, window and account machinery.
require(
    closure(of: "FabricComponents").isDisjoint(with: ["FabricUI", "FabricAppRole", "FabricPresentation", "FabricMedia", "FabricRuntime", "WebRTC"]),
    "FabricComponents must stay independent of the application and its data services")

/// The modules a new string for the window must not rebuild (G9). FabricStrings holds every key and changes with each
/// new string; these take the resolver from FabricStringsBase and, the two that show strings, only the keys listed for
/// them (`Localization/module-keys`, generated into their own folder). FabricHostKit reaches FabricStrings through
/// FabricUI, which the test host composes, so only a direct dependency is refused for it.
let offTheWindowStrings = ["FabricNotify", "FabricAgentRole", "FabricPresentation", "FabricAgentAccess", "FabricRuntime", "FabricPlatform"]
for name in offTheWindowStrings {
    require(
        !closure(of: name).contains("FabricStrings"),
        "\(name) reaches FabricStrings, which every new string changes; it takes its strings from FabricStringsBase and Localization/module-keys")  // G9
}
require(
    byName["FabricHostKit"].map { !$0.deps.contains("FabricStrings") } ?? false,
    "FabricHostKit depends on FabricStrings, which every new string changes; it takes the resolver from FabricStringsBase")  // G9

/// The search engine under construction changes its interface many times a day (G10): nothing above FabricSearch
/// rebuilds with it. No target of the graph depends on FabricSearchEngine, directly or through another module; only
/// its tests do, in FabricSearchTests. How the runtime comes to use it is the search seam's to decide, in FabricSearch.
/// FabricSearchQualityTests also links the real writer to move its synthetic events into a sealed search file.
/// The search file's engine comes to the processes through one wiring module above the engine (`FabricSearchWiring`,
/// the seam's `SearchFileEngineMaking`); it is the one node that depends on the engine, and only the two roles that
/// compose a process depend on it, so an engine change rebuilds the wiring, the roles and the executable, never the
/// runtime, the presentation, the window or the agent's access.
let searchEngineReach: Set<String> = ["FabricSearchEngine", "FabricSearchWiring", "FabricAppRole", "FabricAgentRole", "Fabric"]
for node in nodes where !searchEngineReach.contains(node.name) {
    require(
        !closure(of: node.name).contains("FabricSearchEngine"),
        "\(node.name) reaches FabricSearchEngine, whose interface changes daily; only the wiring and the roles reach it")  // G10
}
for node in nodes where node.deps.contains("FabricSearchEngine") || node.deps.contains("FabricSearchWiring") {
    require(
        node.deps.contains("FabricSearchEngine") ? node.name == "FabricSearchWiring" : ["FabricAppRole", "FabricAgentRole"].contains(node.name),
        "\(node.name) depends on the search engine or its wiring; only the wiring depends on the engine, only the roles on the wiring")  // G10
}

/// The test host drives the production sign-in and session models, which live in FabricPresentation, and never reaches
/// FabricUI (G11): a change to the window's views rebuilds neither the host nor the host's and the system's tests.
require(
    !closure(of: "FabricHostKit").contains("FabricUI"),
    "FabricHostKit reaches FabricUI; the test host drives the sign-in and session models of FabricPresentation")  // G11

/// Every debug build of a Sources target writes the target's symbol graph (private symbols and extension blocks
/// included, synthesised members left out) into `.build/symbolgraphs` of the package, where lint's L6 reads them
/// right after the build instead of building again (BB 1.7; `scripts/lib/swift-flags.sh` names the folder). The
/// flags live here rather than on the command line so that every debug build, the runner's and a bare `swift build`
/// alike, compiles with the same flags and never invalidates the other's work, and so that test targets stay
/// without them: their module emission skips function bodies, and the compiler then crashes emitting the symbol of a
/// local function.
let symbolGraphSettings: [SwiftSetting] = [
    .unsafeFlags(
        [
            "-emit-symbol-graph", "-emit-symbol-graph-dir", Context.packageDirectory + "/.build/symbolgraphs",
            "-symbol-graph-minimum-access-level", "private", "-symbol-graph-skip-synthesized-members",
            "-emit-extension-block-symbols",
        ],
        .when(configuration: .debug))
]

/// The identity compiled into FabricCore's `BuildIdentity` (backbone 1.4): the tests channel with the benchmarks
/// excluded, unless the build's environment names another. Only `scripts/bundle.sh` sets these, for its own
/// `swift build` commands: `FABRIC_BUILD_CHANNEL` is `release` or `development` for a real bundle of that channel and
/// `tests` for every suite bundle, and `FABRIC_BUILD_BENCHMARKS` is `included` for the bench suite. The checked-in
/// source is never rewritten, so a build that is stopped leaves the next one on the tests channel; SwiftPM evaluates
/// the manifest again whenever the environment changes, so a build without them is compiled as the tests channel
/// again. Any other value is taken as the tests channel; `bundle.sh` refuses it before it builds.
let buildIdentityDefines: [SwiftSetting] = {
    let channel: [SwiftSetting] = switch Context.environment["FABRIC_BUILD_CHANNEL"] {
    case "release": [.define("FABRIC_CHANNEL_RELEASE")]
    case "development": [.define("FABRIC_CHANNEL_DEVELOPMENT")]
    default: []
    }
    let benchmarks: [SwiftSetting] = Context.environment["FABRIC_BUILD_BENCHMARKS"] == "included" ? [.define("FABRIC_BENCHMARKS_INCLUDED")] : []
    return channel + benchmarks
}()

/// Libraries whose tests live in another library's test target, which then depends on both: FabricSearchEngine's
/// tests stay in FabricSearchTests beside the search fixtures they use (`Tests/FabricSearchTests/Support`).
let testedWith: [String: String] = ["FabricSearchEngine": "FabricSearch", "FabricSearchWiring": "FabricSearch"]

/// Modules every file of a target sees without importing them. The search targets share types across the former
/// FabricSearch boundary (G10). UI tests see the kit that supplies the members of the app's views.
let implicitImportsByTarget: [String: [String]] = [
    "FabricSearchEngine": ["FabricSearch"],
    "FabricSearchTests": ["FabricSearchEngine"],
    "FabricUITests": ["FabricComponents"],
    "FabricAppRoleTests": ["FabricComponents"],
    "FabricDesignTests": ["FabricComponents"],
]

/// Swift settings of a node: the strict set, the debug build and symbol graph flags, plus main-actor default isolation
/// and implicit imports where the node asks for them.
func settings(of node: Node) -> [SwiftSetting] {
    let common = strict + debugBuildSettings + symbolGraphSettings + (node.name == "FabricCore" ? buildIdentityDefines : [])
        + implicitImportSettings(implicitImportsByTarget[node.name] ?? [])
    return switch node.kind {
    case .mainActorLibrary:
        common + [.defaultIsolation(MainActor.self)]
    case .executable(.mainActor, _, let implicitImports):
        common + [.defaultIsolation(MainActor.self)] + implicitImportSettings(implicitImports)
    case .executable(.none, _, let implicitImports):
        common + implicitImportSettings(implicitImports)
    case .library, .testSupport, .binary, .headers, .cLibrary, .cTestSupport:
        common
    }
}

/// Compiler flags that import the given modules into every file of a target.
func implicitImportSettings(_ modules: [String]) -> [SwiftSetting] {
    modules.map { .unsafeFlags(["-Xfrontend", "-import-module", "-Xfrontend", $0]) }
}

/// Resources a library processes: FabricUI's asset catalogue of DESIGN.md 2.8's custom symbols (W14.16), and
/// FabricTextLayout's Lato faces with their licence (DESIGN.md principle 19), copied as they are.
let resourcesByTarget: [String: [Resource]] = [
    "FabricUI": [.process("Design/Symbols.xcassets")], "FabricTextLayout": [.copy("Resources/Fonts")],
]

/// The package target a node becomes.
func target(of node: Node) -> Target {
    let dependencies = directDeps(node).map { Target.Dependency.target(name: $0) }
    return switch node.kind {
    case .library, .mainActorLibrary, .testSupport:
        .target(name: node.name, dependencies: dependencies, resources: resourcesByTarget[node.name], swiftSettings: settings(of: node))
    case .executable(_, let linker, _):
        .executableTarget(
            name: node.name, dependencies: dependencies, swiftSettings: settings(of: node), linkerSettings: linker)
    case .binary(let path):
        .binaryTarget(name: node.name, path: path)
    case .headers where node.name == "FabricWebRTCAudio":
        .target(name: node.name, dependencies: dependencies, cSettings: [.unsafeFlags(["-fobjc-arc"])],
                linkerSettings: [.linkedFramework("AudioToolbox"), .linkedFramework("CoreAudio")])
    case .headers, .cLibrary, .cTestSupport:
        .target(name: node.name, dependencies: dependencies)
    }
}

/// Whether a node is a library that gets its own `<Library>Tests` target (BB 1.5).
func hasUnitTests(_ node: Node) -> Bool {
    switch node.kind {
    case .library, .mainActorLibrary: true
    case .testSupport, .executable, .binary, .headers, .cLibrary, .cTestSupport: false
    }
}

/// The scratch facility every test target links, so no test needs the per-user temporary folder (lint L16).
let scratchSupport = ["FabricTestScratch", "FabricTestScratchTesting"]

/// Test support every test target links: the scratch facility, and FabricTestTime, so every test drives an injected
/// manual clock instead of waiting on real time (docs/TESTING.md).
let everyTestSupport = scratchSupport + ["FabricTestTime"]

/// A test target over the given dependencies plus the support every test target links, with the strict settings
/// and the debug build settings.
func testTarget(_ name: String, depending dependencies: [String], path: String? = nil, exclude: [String] = []) -> Target {
    let dependencies = dependencies + testedWith.filter { "\($0.value)Tests" == name }.map(\.key).sorted()
    return .testTarget(
        name: name,
        dependencies: (dependencies + everyTestSupport.filter { !dependencies.contains($0) })
            .map { Target.Dependency.target(name: $0) },
        path: path,
        exclude: exclude,
        swiftSettings: strict + debugBuildSettings + implicitImportSettings(implicitImportsByTarget[name] ?? []))
}

/// Fixture folders of unit-test targets that SwiftPM must not treat as resources.
let unitTestExcludes: [String: [String]] = ["FabricStore": ["Fixtures"], "FabricRichText": ["Fixtures"]]

/// The test-support target a unit-test target links when its library's closure holds the key: unit tests build
/// stores and servers from these. Only UI tests need the AppKit fixtures. The window and design scenes
/// also use the full-process doubles for transports, notifications and account custody.
let unitTestSupportByReach: [String: String] = [
    "FabricStore": "FabricTestStore", "FabricAPI": "FabricTestServer", "FabricComponents": "FabricTestViews",
]

/// The library itself plus the store and server support its closure calls for.
func unitTestDependencies(of library: String) -> [String] {
    let reach = closure(of: library)
    return [library] + unitTestSupportByReach.filter { reach.contains($0.key) }.map(\.value).sorted() + (unitTestExtras[library] ?? [])
}

/// Test support a library's unit tests take beyond what its reach calls for: the search writer's tests drive the
/// generated corpus of the search yardstick (`FabricTestSearchQuality`).
let unitTestExtras: [String: [String]] = [
    "FabricAppRole": ["FabricComponents", "FabricTestDoubles"],
    "FabricCallMedia": ["FabricTestHarness"],
    "FabricComponents": ["FabricRichText", "FabricTextLayout"],
    "FabricPlatform": ["FabricNet"],
    "FabricUI": ["FabricComponents"],
    "FabricSearch": ["FabricTestSearchQuality", "FabricAccount", "FabricCrypto", "FabricNotify", "FabricE2EE"],
]

let unitTests: [Target] = nodes.filter(hasUnitTests).map {
    testTarget("\($0.name)Tests", depending: unitTestDependencies(of: $0.name), exclude: unitTestExcludes[$0.name] ?? [])
}
let suiteTests: [Target] = [
    testTarget("FabricBenchTests", depending: ["FabricBench"]),
    testTarget("FabricTestDriverTests", depending: ["FabricTestDriver", "FabricTestChannel"]),
    testTarget("FabricHostTests", depending: ["FabricHostKit"]),
    testTarget("FabricIntegrationTests", depending: ["FabricRuntime", "FabricTestHarness", "FabricTestDoubles", "FabricTestStore", "FabricMedia", "FabricPresentation", "FabricUI", "FabricAppRole"]),
    testTarget("FabricInteropTests", depending: ["FabricRuntime", "FabricCrypto", "FabricRichText", "FabricTestHarness", "FabricTestDoubles"]),
    testTarget(
        "FabricCapabilityTests",
        depending: [
            "FabricAppRole", "FabricUI", "FabricComponents", "FabricPresentation", "FabricPlatform", "FabricRuntime", "FabricAccount", "FabricNet", "FabricAPI",
            "FabricStore", "FabricSync", "FabricNotify", "FabricCallMedia", "FabricVoIP", "FabricRichText", "FabricProtocol", "FabricTestHarness",
            "FabricTestDoubles", "FabricTestStore", "FabricAgentRole", "FabricHostKit", "FabricMCP", "FabricTestViews",
        ]),
    testTarget("FabricSystemTests", depending: ["FabricRuntime", "FabricTestHarness", "FabricTestDoubles", "FabricMedia", "FabricPresentation", "FabricHostKit"]),
    testTarget(
        "FabricDesignTests",
        depending: [
            "FabricAppRole", "FabricUI", "FabricComponents", "FabricPresentation", "FabricRuntime", "FabricAccount", "FabricStore", "FabricNet", "FabricTestHarness",
            "FabricTestServer", "FabricTestScratch", "FabricTestScratchTesting", "FabricTestStore", "FabricStrings", "FabricMedia",
            "FabricTestSearchQuality", "FabricTestViews", "FabricTestDoubles",
        ],
        exclude: ["Fixtures"]),
    testTarget(
        "FabricSearchQualityTests",
        depending: [
            "FabricAccount", "FabricCore", "FabricE2EE", "FabricNotify", "FabricSearch", "FabricSearchEngine", "FabricSearchWiring",
            "FabricStore", "FabricTestSearchQuality", "FabricTestStore", "FabricWork",
        ]),
    testTarget("FabricToolingTests", depending: [], exclude: ["Fixtures"]),
    testTarget("FabricTestScratchTests", depending: scratchSupport),
    testTarget("FabricPlatformChecks", depending: ["FabricCore", "FabricPlatform", "FabricTestChannel"], path: "Tests/Platform", exclude: ["Fixtures", "Tools", "ManualChecks.md"]),
]

let package = Package(
    name: "Fabric",
    platforms: [.macOS(.v26)],
    targets: nodes.map(target(of:)) + unitTests.filter { !testedWith.keys.map { "\($0)Tests" }.contains($0.name) } + suiteTests
)
