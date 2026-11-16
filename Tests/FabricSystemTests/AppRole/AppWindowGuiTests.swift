import AppKit
import FabricAccount
import FabricCore
import FabricJSON
import FabricStore
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The app role of the real bundle with its window (ES 4.3 gui checks; PN-S40, ES-S5, ES-S8's call): the run's assembled
/// gui-suite bundle (`GuiAgentBundle.assemble`) launched as the acceptance runner launches a copy
/// (`AppBundleRig.open`: never activated, never in Recent Items, its window on the built-in display with the suite
/// bundle's timer frames, a stand-in person who is not there, its Library folders in a scratch home), observed through
/// its suite report and the fault proxy, and quit through its own quit path (`AppBundleRig.quitAwaitingExit`). Nothing
/// is posted to the screen (the copy's identifier holds no notification permission), nothing plays (the suite bundle's
/// silent audio device), nothing asks for access and nothing reaches the login keychain.
///
/// Not yet run in a check (`.skippedUnderTheScreenRequest`, scripts/expected-skips.txt): on 2026-11-16 neither reached
/// its checks under the machine queue (the host's wait for the 30 decrypted messages of PN-S40 never ended on a Mac at
/// load 187, and ES-S5 was cut off with it), so they run only in `scripts/test.sh gui --opt-in` outside the queue until
/// a run under it passes. The rows that check the same on the real copy are E4 and G1.
@Suite(.scratchDirectory, .serialized, .timeLimit(.minutes(30)), .enabled(if: GuiSuite.isOptedIn), .skippedUnderTheScreenRequest)
struct AppWindowGuiTests {
    /// PN-S40 `notificationClickOpensTheEventOfflineOnColdLaunch`: an account signed in and filled through an app-role
    /// host that then quits; with the proxy refusing every connection, the bundled app launched by `NSWorkspace` with the
    /// clicked event's `ActivationURL` reports navigation to that event and shows its row, rendered from the store, and
    /// the proxy sees no request.
    @Test @MainActor func notificationClickOpensTheEventOfflineOnColdLaunch() async throws {
        // Arrange
        let bundle = try AppBundleRig.assemble(suite: "gui")
        defer { AppBundleRig.unregister(bundle) }
        let report = try AppReport.make(named: "click")

        // Act
        let observed = try await SystemScenario.with { scenario in
            let host = try await scenario.launch(.app)
            let account = try await scenario.signIn("click", through: host)
            let peer = try await scenario.peer("clicker")
            let room = try await scenario.sharedRoom(account, with: peer, encryption: .plain)
            var events: [EventId] = []
            for index in 0..<30 {
                events.append(try await peer.sendText("message \(index)", to: room))
            }
            try await scenario.waitForDecrypted(events, account: account, through: host)
            try await host.quit()
            let root = try await AgentRoot.prepare(scenario.root, for: bundle)
            defer { root.cleanUp() }
            try await scenario.proxy.refuse()
            try await scenario.proxy.resetCounters()
            let clicked = events[5]
            let url = try ClickURL.make(root: scenario.root, account: account.key, room: room, event: clicked)
            let app = try await AppBundleRig.open(bundle, root: scenario.root, keychainRun: AgentRoot.keychainRun, report: report.file, urls: [url])
            defer { app.forceTerminate() }
            let shown = try await report.line("eventShown", from: app) { (try? $0.decode(String.self, at: "eventId")) == clicked.rawValue }
            let navigated = try await report.line("navigated", from: app) { _ in true }
            let requests = try await scenario.proxy.counters().requests.values.reduce(0, +)
            await AppBundleRig.quitAwaitingExit(app, root: scenario.root)
            return ClickObservation(
                shownRoom: try shown.decode(String.self, at: "room"), destination: try navigated.member("destination").decode(String.self, at: "eventId"),
                requests: requests, room: room.rawValue, event: clicked.rawValue)
        }

        // Assert
        #expect(observed.shownRoom == observed.room)
        #expect(observed.destination == observed.event)
        #expect(observed.requests == 0)
        #expect(report.events.firstIndex(of: "firstFrame") ?? Int.max < report.events.firstIndex(of: "navigated") ?? Int.min)
    }

    /// ES-S5 (calls-mic): a voice call from the bundled app to the aiortc peer over tuwunel. The account is signed in and
    /// shares a room with the peer through an app-role host that then quits; the bundle, started with `FABRIC_SUITE_CALL`
    /// naming the room, places a voice call with the microphone, which in a suite bundle is the silent audio device's
    /// tone (no device opens, nothing plays on the Mac's speakers and nothing asks for access), the peer answers by
    /// itself, the app reports the call connected, and the peer hears Fabric's audio. The copy that called carries the
    /// hardened runtime and the production entitlements (`BundleSignatureTests/bundledAppIsHardenedAndItsMediaLoads` checks
    /// them on the same assembly), so this is also ES-S8's call from the hardened bundle.
    @Test @MainActor func voiceCallFromTheBundleConnectsToTheAiortcPeer() async throws {
        // Arrange
        let bundle = try AppBundleRig.assemble(suite: "gui")
        defer { AppBundleRig.unregister(bundle) }
        let report = try AppReport.make(named: "call")

        // Act
        let observed = try await SystemScenario.with { scenario in
            let host = try await scenario.launch(.app)
            let account = try await scenario.signIn("caller", through: host)
            let callee = try await MatrixCallPeer.start(account: try await scenario.instance.registerUser(prefix: "callee"), homeserver: scenario.instance.baseURL)
            try await scenario.waitForDeviceKeys(of: account)
            let room = try await callee.createRoom(inviting: account.user.userID)
            try await scenario.join(room, as: account)
            let marker = try await callee.sendText("call me", to: room)
            try await scenario.waitForDecrypted([marker], account: account, through: host)
            try await callee.startSync()
            try await host.quit()
            let root = try await AgentRoot.prepare(scenario.root, for: bundle)
            defer { root.cleanUp() }
            let app = try await AppBundleRig.open(
                bundle, root: scenario.root, keychainRun: AgentRoot.keychainRun, report: report.file, environment: ["FABRIC_SUITE_CALL": room.rawValue])
            defer { app.forceTerminate() }
            _ = try await report.line("callPhase", from: app) { (try? $0.decode(String.self, at: "phase")) == "connected" }
            let heard = try await callee.heardAudio()
            await AppBundleRig.quitAwaitingExit(app, root: scenario.root)
            await callee.stop()
            return CallObservation(room: room.rawValue, audioFrames: heard, phases: report.lines().compactMap { try? $0.decode(String.self, at: "phase") })
        }

        let signature = try ToolRun.require("/usr/bin/codesign", ["-dv", bundle.app.appending(path: "Contents/MacOS/Fabric").path(percentEncoded: false)])

        // Assert
        #expect((signature.standardOutput + signature.standardError).contains("(runtime)"), "the copy that called is not hardened")
        #expect(observed.audioFrames >= 50)
        #expect(observed.phases.starts(with: ["preparing", "inviting"]))
        #expect(observed.phases.contains("connected"))
    }
}
