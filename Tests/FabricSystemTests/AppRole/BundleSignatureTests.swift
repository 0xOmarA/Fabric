import AppKit
import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The signed bundle without a window (ES 4.3 gui checks; ES-S2, ES-S3, ES-S8): the run's assembled gui-suite bundle
/// (`GuiAgentBundle.assemble`, `scripts/lib/gui-bundle.sh`) read on disk with `plutil`, `codesign` and `assetutil`, and
/// its executable started directly for its self-tests, which open no window, no audio or capture device and no
/// keychain (`SelfTest`). The system step of every check runs them.
@Suite(.scratchDirectory, .serialized)
struct BundleSignatureTests {
    /// ES-S2: `Fabric --self-test webrtc` in the bundle creates an `RTCPeerConnectionFactory` and a peer connection,
    /// which proves the rpath and the signature of `Contents/Frameworks/WebRTC.framework`.
    @Test func webrtcSelfTestCreatesAPeerConnectionInTheBundle() throws {
        // Arrange
        let bundle = try AppBundleRig.assemble(suite: "gui")
        defer { AppBundleRig.unregister(bundle) }
        let report = try AppReport.make(named: "selftest")
        let executable = bundle.app.appending(path: "Contents/MacOS/Fabric").path(percentEncoded: false)

        // Act
        let outcome = try ToolRun.run(executable, ["--self-test", "webrtc"], environment: try AppBundleRig.selfTestEnvironment(report: report.file))
        let line = report.lines().first

        // Assert
        #expect(outcome.status == 0)
        #expect((try? line?.decode(String.self, at: "event")) == "selfTest")
        #expect((try? line?.decode(String.self, at: "outcome")) == "passed")
    }

    /// ES-S3: the bundle's `Info.plist` carries the keys of ES 1.12, no `OSLogPreferences` and, being a test copy, no URL
    /// scheme, document type or Service (`app_strip_suite_claims`); the icon is there (the
    /// compiled asset catalog with the default and dark appearances, and the static `AppIcon.icns`, CR-W14-32),
    /// `codesign --verify --deep --strict` passes, the designated requirement names the identifier and `anchor apple
    /// generic` and no `cdhash`, and no nested bundle exists.
    @Test func bundleCarriesItsKeysIconAndSignatureAndNoNestedBundle() throws {
        // Arrange
        let bundle = try AppBundleRig.assemble(suite: "gui")
        defer { AppBundleRig.unregister(bundle) }
        let plist = bundle.app.appending(path: "Contents/Info.plist").path(percentEncoded: false)
        let identifier = try ToolRun.require("/usr/bin/plutil", ["-extract", "CFBundleIdentifier", "raw", "-o", "-", plist]).standardOutput
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // Act
        let keys = try ["CFBundleExecutable", "CFBundleIconFile", "CFBundleIconName", "NSPrincipalClass", "FabricBuildID", "LSMinimumSystemVersion"].map {
            try ToolRun.run("/usr/bin/plutil", ["-extract", $0, "raw", "-o", "-", plist]).status
        }
        let claims = try ["CFBundleURLTypes", "CFBundleDocumentTypes", "NSServices"].map { try ToolRun.run("/usr/bin/plutil", ["-extract", $0, "xml1", "-o", "-", plist]).status }
        let logPreferences = try ToolRun.run("/usr/bin/plutil", ["-extract", "OSLogPreferences", "raw", "-o", "-", plist]).status
        let verify = try ToolRun.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", bundle.app.path(percentEncoded: false)])
        let requirement = try ToolRun.run("/usr/bin/codesign", ["-d", "-r-", bundle.app.path(percentEncoded: false)])
        let designated = requirement.standardOutput + requirement.standardError
        let nested = try FileManager.default.subpathsOfDirectory(atPath: bundle.app.appending(path: "Contents").path(percentEncoded: false))
            .filter { $0.hasSuffix(".app") }
        let icon = ["Assets.car", "AppIcon.icns"].allSatisfy {
            FileManager.default.fileExists(atPath: bundle.app.appending(path: "Contents/Resources/\($0)").path(percentEncoded: false))
        }
        let catalog = try ToolRun.run("/usr/bin/xcrun", ["assetutil", "--info", bundle.app.appending(path: "Contents/Resources/Assets.car").path(percentEncoded: false)])
        let darkAndLight = ["NSAppearanceNameAqua", "NSAppearanceNameDarkAqua"].allSatisfy { catalog.standardOutput.contains("\"\($0)\"") }

        // Assert
        #expect(keys.allSatisfy { $0 == 0 })
        #expect(logPreferences != 0)
        #expect(claims.allSatisfy { $0 != 0 }, "a test copy claims a URL scheme, a document type or a Service")
        #expect(verify.status == 0)
        #expect(designated.contains("identifier \"\(identifier)\""))
        #expect(designated.contains("anchor apple generic"))
        #expect(!designated.contains("cdhash"))
        #expect(nested.isEmpty)
        #expect(icon)
        #expect(catalog.status == 0 && darkAndLight)
    }

    /// `bundledAppIsHardenedAndItsMediaLoads` (ES-S8 without its call, which `AppWindowGuiTests/voiceCallFromTheBundleConnectsToTheAiortcPeer`
    /// places from the same assembly and checks hardened): the bundle's executable carries the `runtime` flag and exactly
    /// the entitlements file's three entitlements; `--self-test webrtc` (the WebRTC loopback of ES-S2: a peer connection
    /// and an offer through the call engine) passes with `DYLD_INSERT_LIBRARIES` set and the library never loads (AA-P5
    /// on the release bundle); `--self-test media` decodes the bundled ring sound and plays it through the offline
    /// render path, which reaches no speaker.
    @Test func bundledAppIsHardenedAndItsMediaLoads() throws {
        // Arrange
        let bundle = try AppBundleRig.assemble(suite: "gui")
        defer { AppBundleRig.unregister(bundle) }
        let executable = bundle.app.appending(path: "Contents/MacOS/Fabric").path(percentEncoded: false)
        let folder = try TestScratch.newFolder(named: "hardening")
        let marker = folder.appending(path: "loaded")
        let library = try HardeningProbe.insertLibrary(in: folder, marking: marker)
        let webrtcReport = try AppReport.make(named: "selftest-webrtc")
        let mediaReport = try AppReport.make(named: "selftest-media")

        // Act
        let signature = try ToolRun.require("/usr/bin/codesign", ["-dv", executable])
        let entitlements = try HardeningProbe.entitlements(of: bundle.app)
        let webrtc = try ToolRun.run(
            executable, ["--self-test", "webrtc"],
            environment: try AppBundleRig.selfTestEnvironment(report: webrtcReport.file, adding: ["DYLD_INSERT_LIBRARIES": library.path(percentEncoded: false)]))
        let inserted = FileManager.default.fileExists(atPath: marker.path(percentEncoded: false))
        let media = try ToolRun.run(executable, ["--self-test", "media"], environment: try AppBundleRig.selfTestEnvironment(report: mediaReport.file))

        // Assert
        #expect((signature.standardOutput + signature.standardError).contains("(runtime)"))
        #expect(entitlements == HardeningProbe.expectedEntitlements)
        #expect(webrtc.status == 0)
        #expect((try? webrtcReport.lines().first?.decode(String.self, at: "outcome")) == "passed")
        #expect(!inserted, "the hardened executable loaded an inserted library")
        #expect(media.status == 0)
        #expect((try? mediaReport.lines().first?.decode(String.self, at: "outcome")) == "passed")
    }
}

/// The pieces of `bundledAppIsHardenedAndItsMediaLoads`.
enum HardeningProbe {
    /// The entitlement keys of `Packaging/Fabric.entitlements`, each `true`.
    static let expectedEntitlements: Set<String> = [
        "com.apple.security.device.audio-input", "com.apple.security.device.camera", "com.apple.security.personal-information.location",
    ]

    /// A library whose constructor creates `marker`.
    static func insertLibrary(in folder: URL, marking marker: URL) throws -> URL {
        let source = folder.appending(path: "insert.c")
        let library = folder.appending(path: "insert.dylib")
        try "#include <stdio.h>\n__attribute__((constructor)) static void hit(void) { FILE *f = fopen(\"\(marker.path(percentEncoded: false))\", \"w\"); if (f) fclose(f); }\n"
            .write(to: source, atomically: true, encoding: .utf8)
        _ = try ToolRun.require("/usr/bin/clang", ["-dynamiclib", source.path(percentEncoded: false), "-o", library.path(percentEncoded: false)])
        return library
    }

    /// The keys of the entitlements `app`'s signature carries whose value is `true`.
    static func entitlements(of app: URL) throws -> Set<String> {
        let shown = try ToolRun.require("/usr/bin/codesign", ["-d", "--entitlements", "-", "--xml", app.path(percentEncoded: false)])
        let flags = try PropertyListDecoder().decode([String: Bool].self, from: Data(shown.standardOutput.utf8))
        return Set(flags.filter(\.value).keys)
    }
}
