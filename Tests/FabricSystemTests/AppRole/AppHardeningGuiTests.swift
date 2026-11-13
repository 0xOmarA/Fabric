import AppKit
import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The hardened `Fabric` executable of the real bundle (PLAN W12.9; backbone 1.4; CR-W12-58, CR-W12-88): the `gui`
/// suite's bundle, signed by `scripts/bundle.sh` with the hardened runtime, the entitlements of
/// `Packaging/Fabric.entitlements` and no `disable-library-validation`, still loads its re-signed WebRTC framework, plays
/// media and places a call.
///
/// The `gui` suite runs it (`scripts/test.sh gui --opt-in`, the owner at the Mac: the bundle is signed with the owner's
/// identity and the call's window comes on screen; the suite bundle's call plays and records through the silent audio
/// device, so it makes no sound and asks for no access); everywhere else it is skipped.
@Suite(.scratchDirectory, .serialized, .enabled(if: GuiSuite.isOptedIn), .skippedUnderTheScreenRequest)
struct AppHardeningGuiTests {
    /// `bundledAppIsHardenedAndCallsStillWork` (ES-S8): the bundle's executable carries the `runtime` flag and exactly the
    /// entitlements file's three entitlements; `--self-test webrtc` (the WebRTC loopback of ES-S2: a peer connection and
    /// an offer through the call engine) passes with `DYLD_INSERT_LIBRARIES` set and the library never loads (AA-P5 on
    /// the release bundle); `--self-test media` decodes the bundled ring sound and plays it through the offline render path; and a voice call
    /// from the bundle to the aiortc peer over tuwunel, as ES-S5 places it, connects and the peer hears Fabric's audio.
    /// Every wait is on an event (`HardeningProbe.placeCall`); none has a deadline.
    @Test @MainActor func bundledAppIsHardenedAndCallsStillWork() async throws {
        // Arrange
        let bundle = try AppBundleRig.assemble(suite: "gui")
        defer { AppBundleRig.unregister(bundle) }
        let executable = bundle.app.appending(path: "Contents/MacOS/Fabric").path(percentEncoded: false)
        let folder = try TestScratch.newFolder(named: "hardening")
        let marker = folder.appending(path: "loaded")
        let library = try HardeningProbe.insertLibrary(in: folder, marking: marker)
        let webrtcReport = try AppReport.make(named: "selftest-webrtc")
        let mediaReport = try AppReport.make(named: "selftest-media")
        let callReport = try AppReport.make(named: "hardened-call")

        // Act
        let signature = try ToolRun.require("/usr/bin/codesign", ["-dv", executable])
        let entitlements = try HardeningProbe.entitlements(of: bundle.app)
        let webrtc = try ToolRun.run(
            executable, ["--self-test", "webrtc"],
            environment: try AppBundleRig.selfTestEnvironment(report: webrtcReport.file, adding: ["DYLD_INSERT_LIBRARIES": library.path(percentEncoded: false)]))
        let inserted = FileManager.default.fileExists(atPath: marker.path(percentEncoded: false))
        let media = try ToolRun.run(executable, ["--self-test", "media"], environment: try AppBundleRig.selfTestEnvironment(report: mediaReport.file))
        let call = try await HardeningProbe.placeCall(from: bundle, report: callReport)

        // Assert
        #expect((signature.standardOutput + signature.standardError).contains("(runtime)"))
        #expect(entitlements == HardeningProbe.expectedEntitlements)
        #expect(webrtc.status == 0)
        #expect((try? webrtcReport.lines().first?.decode(String.self, at: "outcome")) == "passed")
        #expect(!inserted, "the hardened executable loaded an inserted library")
        #expect(media.status == 0)
        #expect((try? mediaReport.lines().first?.decode(String.self, at: "outcome")) == "passed")
        #expect(call.phases.contains("connected"))
        #expect(call.audioFrames >= 50)
    }
}

/// The pieces of `bundledAppIsHardenedAndCallsStillWork`.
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

    /// ES-S5's voice call from `bundle` to the aiortc peer, waiting on events only: the account is signed in through an
    /// app-role host; the peer creates an unencrypted room inviting the account, the account joins it at the server
    /// and the peer starts syncing; the host is then quit and its exit awaited (`quitAwaitingExit`); the bundle, started with `FABRIC_SUITE_CALL`, syncs the join itself and calls the peer once the room is one-to-one in its store (`AppComposition.placeSuiteCall`), and the peer
    /// answers by itself. The test waits for the app's report line of the connected call (the report file's writes wake
    /// it) and for the peer's `audio_heard` event, then quits the app and waits for its exit (KVO); none of them has a
    /// deadline, so a call that never connects is left to the runner's watchdog, and an app that ends first fails.
    @MainActor
    static func placeCall(from bundle: GuiAgentBundle, report: AppReport) async throws -> HardenedCall {
        try await SystemScenario.with { scenario in
            let host = try await scenario.launch(.app)
            let account = try await scenario.signIn("hardened-caller", through: host)
            let callee = try await MatrixCallPeer.start(account: try await scenario.instance.registerUser(prefix: "callee"), homeserver: scenario.instance.baseURL)
            let room = try await callee.createRoom(inviting: account.user.userID)
            try await scenario.join(room, as: account)
            try await callee.startSync()
            try await quitAwaitingExit(host)
            let root = try await AgentRoot.prepare(scenario.root, for: bundle)
            defer { root.cleanUp() }
            let app = try await AppBundleRig.open(
                bundle, root: scenario.root, keychainRun: AgentRoot.keychainRun, report: report.file, environment: ["FABRIC_SUITE_CALL": room.rawValue])
            defer { app.forceTerminate() }
            _ = try await report.line("callPhase", from: app) { (try? $0.decode(String.self, at: "phase")) == "connected" }
            let frames = try await callee.heardAudio()
            await AppBundleRig.quitAwaitingExit(app)
            await callee.stop()
            return HardenedCall(audioFrames: frames, phases: report.lines().compactMap { try? $0.decode(String.self, at: "phase") })
        }
    }

    /// Asks `host` to quit and waits for its process to end, on the exit itself (ProcessController's termination
    /// handler) with no deadline, as `AppBundleRig.quitAwaitingExit` waits for the app; `SystemHost.quit` bounds the
    /// same wait with a deadline, which this test may not have. The host may end before it writes the answer to
    /// `quit`, so an answer cut off by the exit is no failure; any other failure of the command is.
    static func quitAwaitingExit(_ host: SystemHost) async throws {
        do throws(HarnessFailure) {
            _ = try await host.channel.send("quit")
        } catch .processExited {
            // The host ended before it answered; its exit is awaited below either way.
        }
        _ = try await host.controller.process.waitForExit()
    }
}

/// What the hardened bundle's call observed.
struct HardenedCall: Sendable {
    /// Fabric's audio frames the peer had heard when it reported hearing them.
    let audioFrames: Int64
    /// The call phases the app reported, in order.
    let phases: [String]
}
