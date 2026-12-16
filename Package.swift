// swift-tools-version: 6.2
import Foundation
import PackageDescription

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

/// Linker settings of an executable that links the WebRTC binary framework (BB F9).
let webRTCRpaths: [LinkerSetting] = [
    .unsafeFlags([
        "-Xlinker", "-rpath", "-Xlinker", "@executable_path",
        "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
    ])
]

/// L49 checks the debug build's types, including private members. Keep these flags on the manifest so
/// the runner and standalone builds can share their outputs. Omit test targets, where skipping function
/// bodies can crash the compiler as it emits symbols for local functions.
let symbolGraphSettings: [SwiftSetting] = [
    .unsafeFlags(
        [
            "-emit-symbol-graph", "-emit-symbol-graph-dir", Context.packageDirectory + "/.build/symbolgraphs",
            "-symbol-graph-minimum-access-level", "private", "-symbol-graph-skip-synthesized-members",
            "-emit-extension-block-symbols",
        ],
        .when(configuration: .debug))
]

// Only FabricCore reads the build identity. An unset or unknown channel always builds the test copy.
let buildIdentityDefines: [SwiftSetting] = {
    let channel: [SwiftSetting] = switch Context.environment["FABRIC_BUILD_CHANNEL"] {
    case "release": [.define("FABRIC_CHANNEL_RELEASE")]
    case "development": [.define("FABRIC_CHANNEL_DEVELOPMENT")]
    default: []
    }
    let benchmarks: [SwiftSetting] = Context.environment["FABRIC_BUILD_BENCHMARKS"] == "included" ? [.define("FABRIC_BENCHMARKS_INCLUDED")] : []
    return channel + benchmarks
}()

let swift = strict + debugBuildSettings
let mainActor: [SwiftSetting] = [.defaultIsolation(MainActor.self)]

func dependencies(_ names: [String]) -> [Target.Dependency] {
    names.map { .target(name: $0) }
}

func library(_ name: String, _ imports: [String] = [], resources: [Resource]? = nil, settings: [SwiftSetting] = []) -> Target {
    .target(name: name, dependencies: dependencies(imports), resources: resources, swiftSettings: swift + symbolGraphSettings + settings)
}

func executable(_ name: String, _ imports: [String], settings: [SwiftSetting] = [], linker: [LinkerSetting] = []) -> Target {
    .executableTarget(name: name, dependencies: dependencies(imports), swiftSettings: swift + symbolGraphSettings + settings, linkerSettings: linker)
}

let headless: [Target] = [
    library("FabricJSON"),
    library("FabricSQLite"),
    .target(name: "FabricCrashFile"),
    library("FabricCore", ["FabricJSON", "FabricCrashFile"], settings: buildIdentityDefines),
    library("FabricMCPRelay"),
    library("FabricProtocol", ["FabricCore", "FabricJSON"]),
    library("FabricMCP", ["FabricMCPRelay", "FabricCore", "FabricJSON"]),
    executable("FabricMCPBridge", ["FabricMCPRelay", "FabricCore"]),
    library("FabricCrypto", ["FabricCore", "FabricJSON"]),
    library("FabricStore", ["FabricSQLite", "FabricCore"]),
    library("FabricAPI", ["FabricProtocol", "FabricCrypto", "FabricCore", "FabricJSON"]),
    library("FabricWork", ["FabricStore", "FabricCore", "FabricJSON"]),
    library("FabricPush", ["FabricProtocol", "FabricCore", "FabricJSON"]),
    library("FabricRichText", ["FabricProtocol", "FabricCore"]),
    library("FabricStringsBase", ["FabricCore"]),
    library("FabricNet", ["FabricAPI", "FabricCore", "FabricJSON"]),
    library("FabricE2EE", ["FabricCrypto", "FabricProtocol", "FabricStore", "FabricWork", "FabricAPI", "FabricCore", "FabricJSON"]),
    library("FabricAccount", ["FabricAPI", "FabricStore", "FabricWork", "FabricCrypto", "FabricProtocol", "FabricCore", "FabricJSON"]),
    library("FabricVoIP", ["FabricProtocol", "FabricStore", "FabricWork", "FabricAPI", "FabricCore", "FabricJSON"]),
    library("FabricSync", [
        "FabricE2EE", "FabricCrypto", "FabricWork", "FabricStore", "FabricAPI", "FabricProtocol", "FabricPush",
        "FabricRichText", "FabricCore", "FabricJSON",
    ]),
    library("FabricSearch", ["FabricStore", "FabricWork", "FabricRichText", "FabricProtocol", "FabricSQLite", "FabricCore", "FabricJSON"]),
    library("FabricNotify", [
        "FabricSearch", "FabricSync", "FabricE2EE", "FabricVoIP", "FabricPush", "FabricRichText", "FabricStringsBase",
        "FabricWork", "FabricStore", "FabricProtocol", "FabricCore", "FabricJSON",
    ]),
    library("FabricRuntime", [
        "FabricNotify", "FabricSync", "FabricSearch", "FabricE2EE", "FabricAccount", "FabricNet", "FabricVoIP", "FabricWork",
        "FabricStore", "FabricAPI", "FabricProtocol", "FabricRichText", "FabricCore", "FabricJSON",
    ]),
    library("FabricPlatform", [
        "FabricRuntime", "FabricNotify", "FabricStore", "FabricNet", "FabricAPI", "FabricAccount", "FabricMCP",
        "FabricMCPRelay", "FabricCore",
    ]),
    library("FabricAgentAccess", [
        "FabricMCP", "FabricRuntime", "FabricNotify", "FabricSync", "FabricSearch", "FabricE2EE", "FabricAccount",
        "FabricWork", "FabricStore", "FabricAPI", "FabricProtocol", "FabricRichText", "FabricCrypto", "FabricCore",
        "FabricJSON",
    ]),
    library("FabricAgentRole", [
        "FabricAccount", "FabricAgentAccess", "FabricMCP", "FabricNet", "FabricNotify", "FabricPlatform", "FabricRichText",
        "FabricRuntime", "FabricSearch", "FabricStore", "FabricStringsBase", "FabricSync", "FabricWork", "FabricCore",
    ]),
]

let app: [Target] = [
    .binaryTarget(name: "WebRTC", path: ".tools/vendor/WebRTC.xcframework"),
    .target(
        name: "FabricWebRTCAudio", dependencies: dependencies(["WebRTC"]), cSettings: [.unsafeFlags(["-fobjc-arc"])],
        linkerSettings: [.linkedFramework("AudioToolbox"), .linkedFramework("CoreAudio")]),
    library("FabricComponents", ["FabricCore"], settings: mainActor),
    library("FabricStrings", ["FabricStringsBase", "FabricCore"]),
    library("FabricMedia", ["FabricAPI", "FabricCrypto", "FabricProtocol", "FabricSQLite", "FabricCore", "FabricJSON"]),
    library("FabricTextLayout", ["FabricRichText", "FabricProtocol", "FabricCore"], resources: [.copy("Resources/Fonts")]),
    library("FabricCallMedia", ["FabricVoIP", "FabricProtocol", "WebRTC", "FabricWebRTCAudio", "FabricCore"]),
    library("FabricPresentation", [
        "FabricRuntime", "FabricNotify", "FabricSync", "FabricSearch", "FabricE2EE", "FabricAccount", "FabricWork",
        "FabricStore", "FabricProtocol", "FabricAPI", "FabricMedia", "FabricRichText", "FabricTextLayout", "FabricCore",
        "FabricJSON",
    ], settings: mainActor),
    library("FabricUI", [
        "FabricComponents", "FabricPresentation", "FabricPlatform", "FabricAccount", "FabricRichText", "FabricTextLayout",
        "FabricMedia", "FabricCallMedia", "FabricVoIP", "FabricProtocol", "FabricStore", "FabricWork", "FabricSync",
        "FabricStrings", "FabricAPI", "FabricRuntime", "FabricSearch", "FabricE2EE", "FabricCrypto", "FabricNotify",
        "FabricSQLite", "FabricCore", "FabricJSON",
    ], resources: [.process("Design/Symbols.xcassets")], settings: mainActor),
    library("FabricAppRole", [
        "FabricComponents", "FabricUI", "FabricPresentation", "FabricPlatform", "FabricRuntime", "FabricAccount", "FabricAPI",
        "FabricCallMedia", "FabricE2EE", "FabricNet", "FabricNotify", "FabricRichText", "FabricStore", "FabricStrings",
        "FabricSync", "FabricTextLayout", "FabricVoIP", "FabricWork", "FabricSearch", "FabricProtocol", "FabricMedia",
        "FabricCore", "FabricJSON",
    ], settings: mainActor),
    executable("Fabric", ["FabricAppRole", "FabricAgentRole", "FabricCore"], linker: webRTCRpaths),
]

// Check the actual SwiftPM targets. Both shipped executables must stay independent of
// test support. The background role and MCP helper must also stay independent of the UI.
func checkDependencies(_ targets: [Target], within available: [Target]) {
    let allowed = Set(available.map(\.name))
    for target in targets {
        for dependency in target.dependencies {
            guard case .targetItem(let name, _) = dependency, allowed.contains(name) else {
                FileHandle.standardError.write(Data("error: unexpected dependency of \(target.name): \(dependency)\n".utf8))
                exit(1)
            }
        }
    }
}

checkDependencies(headless, within: headless)
checkDependencies(app, within: headless + app)

let tools: [Target] = [
    library("FabricTestChannel"),
    library("FabricTestScratch"),
    .target(name: "FabricTestBeeps"),
    library("FabricTestSearch", ["FabricPresentation", "FabricCore", "FabricSync", "FabricSearch"]),
    library("FabricTestScratchTesting", ["FabricTestScratch", "FabricTestBeeps"]),
    library("FabricMCPTesting", ["FabricMCP", "FabricCore", "FabricJSON"]),
    library("FabricTestHarness", ["FabricTestScratch", "FabricCore", "FabricJSON"]),
    library("FabricTestTime", ["FabricCore"]),
    library("FabricTestViews", ["FabricComponents"]),
    library("FabricTestStore", ["FabricStore", "FabricSQLite", "FabricTestScratch", "FabricCore"]),
    library("FabricTestServer", ["FabricAPI", "FabricCrypto", "FabricTestTime", "FabricCore", "FabricJSON"]),
    library("FabricTestDoubles", [
        "FabricAPI", "FabricNet", "FabricAccount", "FabricNotify", "FabricStore", "FabricE2EE", "FabricTestScratch",
        "FabricTestTime", "FabricTestStore", "FabricTestServer", "FabricCore", "FabricJSON",
    ]),
    library("FabricAgentAccessFixtures", [
        "FabricAccount", "FabricAgentAccess", "FabricMCP", "FabricRuntime", "FabricAPI", "FabricStore", "FabricSync",
        "FabricWork", "FabricProtocol", "FabricCrypto", "FabricCore", "FabricJSON",
    ]),
    library("FabricHostKit", [
        "FabricAgentAccess", "FabricAgentAccessFixtures", "FabricRuntime", "FabricPlatform", "FabricTestDoubles",
        "FabricAccount", "FabricNet", "FabricNotify", "FabricStore", "FabricSync", "FabricE2EE", "FabricWork", "FabricCrypto",
        "FabricStringsBase", "FabricRichText", "FabricAPI", "FabricPresentation", "FabricSearch", "FabricMCP",
        "FabricMCPRelay", "FabricMCPTesting", "FabricTestTime", "FabricCore", "FabricJSON",
    ]),
    executable("FabricHost", ["FabricHostKit"], linker: webRTCRpaths),
    executable("FabricBench", [
        "FabricTestDoubles", "FabricTextLayout", "FabricMedia", "FabricRichText", "FabricNet", "FabricAPI", "FabricSync",
        "FabricStore", "FabricProtocol", "FabricE2EE", "FabricCrypto", "FabricAccount", "FabricWork", "FabricTestScratch",
        "FabricCore", "FabricJSON",
    ]),
    executable("FabricPlatformProbe", [
        "FabricPlatform", "FabricAccount", "FabricRuntime", "FabricNotify", "FabricStore", "FabricMCP", "FabricMCPTesting",
        "FabricUI", "FabricComponents", "FabricCore", "FabricJSON",
    ], linker: webRTCRpaths),
    executable("FabricTestDriver", ["FabricTestChannel", "FabricCore"], settings: mainActor, linker: [.linkedFramework("ScreenCaptureKit")]),
]

// Link the isolated scratch directory and the beep guard into every test process.
func tests(_ name: String, _ imports: [String] = [], path: String? = nil, exclude: [String] = []) -> Target {
    let needsComponents = ["FabricUITests", "FabricAppRoleTests", "FabricDesignTests"].contains(name)
    let settings: [SwiftSetting] = needsComponents ? [.unsafeFlags(["-Xfrontend", "-import-module", "-Xfrontend", "FabricComponents"])] : []
    return .testTarget(
        name: name, dependencies: dependencies(imports + ["FabricTestScratch", "FabricTestScratchTesting"]),
        path: path, exclude: exclude, swiftSettings: swift + settings)
}

let testTargets: [Target] = [
    tests("FabricJSONTests", ["FabricJSON", "FabricTestTime"]),
    tests("FabricSQLiteTests", ["FabricSQLite"]),
    tests("FabricCoreTests", ["FabricCore", "FabricTestTime"]),
    tests("FabricMCPRelayTests", ["FabricMCPRelay", "FabricTestTime"]),
    tests("FabricProtocolTests", ["FabricProtocol"]),
    tests("FabricComponentsTests", ["FabricComponents", "FabricTestViews", "FabricRichText", "FabricTextLayout", "FabricTestTime"]),
    tests("FabricMCPTests", ["FabricMCP", "FabricTestTime"]),
    tests("FabricCryptoTests", ["FabricCrypto", "FabricTestTime"]),
    tests("FabricStoreTests", ["FabricStore", "FabricTestStore", "FabricTestTime"], exclude: ["Fixtures"]),
    tests("FabricAPITests", ["FabricAPI", "FabricTestServer", "FabricTestTime"]),
    tests("FabricWorkTests", ["FabricWork", "FabricTestStore", "FabricTestTime"]),
    tests("FabricPushTests", ["FabricPush"]),
    tests("FabricRichTextTests", ["FabricRichText", "FabricTestTime"], exclude: ["Fixtures"]),
    tests("FabricStringsTests", ["FabricStrings"]),
    tests("FabricNetTests", ["FabricNet", "FabricTestServer", "FabricTestTime"]),
    tests("FabricE2EETests", ["FabricE2EE", "FabricTestStore", "FabricTestTime"]),
    tests("FabricAccountTests", ["FabricAccount", "FabricTestServer", "FabricTestStore", "FabricTestTime"]),
    tests("FabricVoIPTests", ["FabricVoIP", "FabricTestServer", "FabricTestTime"]),
    tests("FabricMediaTests", ["FabricMedia", "FabricTestTime"]),
    tests("FabricTextLayoutTests", ["FabricTextLayout", "FabricTestTime"]),
    tests("FabricSyncTests", ["FabricSync", "FabricTestServer", "FabricTestStore", "FabricTestTime"]),
    tests("FabricSearchTests", [
        "FabricSearch", "FabricTestStore", "FabricAccount", "FabricCrypto", "FabricNotify",
        "FabricE2EE", "FabricTestTime",
    ]),
    tests("FabricCallMediaTests", ["FabricCallMedia", "FabricTestHarness", "FabricTestTime"]),
    tests("FabricNotifyTests", ["FabricNotify", "FabricTestStore", "FabricTestTime"]),
    tests("FabricRuntimeTests", ["FabricRuntime", "FabricTestServer", "FabricTestStore", "FabricTestTime"]),
    tests("FabricPlatformTests", ["FabricPlatform", "FabricTestStore", "FabricNet", "FabricTestTime"]),
    tests("FabricPresentationTests", ["FabricPresentation", "FabricTestSearch", "FabricTestServer", "FabricTestStore", "FabricTestTime"]),
    tests("FabricAgentAccessTests", ["FabricAgentAccess", "FabricTestServer", "FabricTestStore", "FabricTestTime"]),
    tests("FabricUITests", ["FabricUI", "FabricTestSearch", "FabricTestServer", "FabricTestStore", "FabricTestViews", "FabricComponents", "FabricTestTime"]),
    tests("FabricAgentRoleTests", ["FabricAgentRole", "FabricTestTime"]),
    tests("FabricAppRoleTests", [
        "FabricAppRole", "FabricTestSearch", "FabricTestServer", "FabricTestStore", "FabricTestViews", "FabricComponents", "FabricTestDoubles",
        "FabricTestTime",
    ]),
    tests("FabricBenchTests", ["FabricBench"]),
    tests("FabricTestDriverTests", ["FabricTestDriver", "FabricTestChannel", "FabricTestTime"]),
    tests("FabricHostTests", ["FabricHostKit", "FabricTestTime"]),
    tests("FabricIntegrationTests", [
        "FabricRuntime", "FabricTestHarness", "FabricTestDoubles", "FabricTestStore", "FabricMedia", "FabricPresentation",
        "FabricUI", "FabricAppRole", "FabricTestTime",
    ]),
    tests("FabricInteropTests", ["FabricRuntime", "FabricCrypto", "FabricRichText", "FabricTestHarness", "FabricTestDoubles", "FabricTestTime"]),
    tests("FabricCapabilityTests", [
        "FabricAppRole", "FabricUI", "FabricComponents", "FabricPresentation", "FabricPlatform", "FabricRuntime",
        "FabricAccount", "FabricNet", "FabricAPI", "FabricStore", "FabricSync", "FabricNotify", "FabricCallMedia",
        "FabricVoIP", "FabricRichText", "FabricProtocol", "FabricTestHarness", "FabricTestDoubles", "FabricTestStore",
        "FabricAgentRole", "FabricHostKit", "FabricMCP", "FabricTestViews", "FabricTestTime",
    ]),
    tests("FabricSystemTests", [
        "FabricRuntime", "FabricTestHarness", "FabricTestDoubles", "FabricMedia", "FabricPresentation", "FabricHostKit",
        "FabricTestTime",
    ]),
    tests("FabricDesignTests", [
        "FabricAppRole", "FabricUI", "FabricComponents", "FabricPresentation", "FabricRuntime", "FabricAccount",
        "FabricStore", "FabricNet", "FabricTestHarness", "FabricTestServer", "FabricTestStore", "FabricStrings",
        "FabricMedia", "FabricTestSearch", "FabricTestViews", "FabricTestDoubles", "FabricTestTime",
    ], exclude: ["Fixtures"]),
    tests("FabricToolingTests", exclude: ["Fixtures"]),
    tests("FabricTestScratchTests"),
    tests("FabricPlatformChecks", ["FabricCore", "FabricPlatform", "FabricTestChannel"], path: "Tests/Platform", exclude: ["Fixtures", "Tools", "ManualChecks.md"]),
]

let package = Package(
    name: "Fabric",
    platforms: [.macOS(.v26)],
    targets: headless + app + tools + testTargets
)
