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

/// The app role of the real bundle (ES 4.3 gui checks; PN-S40, C100, ES-S1 to ES-S5, ES-B1): launched through LaunchServices as Finder,
/// the Dock and notification clicks launch it, observed through its suite report and the fault proxy.
///
/// The `gui` suite runs them (`scripts/test.sh gui --opt-in`, the owner at the Mac: windows come on screen, the bundle
/// is signed with the owner's identity and sealing items are placed in the login keychain); everywhere else they are
/// skipped. ES-S1 needs the owner in the system browser sheet: it prints what to do and waits for the account.
@Suite(.scratchDirectory, .serialized, .timeLimit(.minutes(30)), .enabled(if: GuiSuite.isOptedIn))
struct AppRoleGuiTests {
    /// ES-S1: on a Mac with no account, the bundled app started with `FABRIC_SIGN_IN_SERVER` (a suite setting) looks up
    /// tuwunel with native OAuth and opens its authorisation page in `ASWebAuthenticationSession`; the owner continues
    /// and signs in with the printed user. The app reports the account it created, and tuwunel lists the device ID of
    /// that account for the user, which is the ID Fabric put in the OAuth scope (the server takes it from the scope).
    @Test @MainActor func oauthSignInThroughTheSystemBrowserSheetCreatesTheAccount() async throws {
        // Arrange
        let bundle = try AppBundleRig.assemble(suite: "gui")
        defer { AppBundleRig.unregister(bundle) }
        let instance = try await TuwunelInstance.start(InstanceVariant(suite: "es-s1", listening: .reserved, oauth: .native))
        let owner = try await instance.registerUser(prefix: "owner")
        let root = try TestScratch.newFolder(named: "app-root")
        let run = "w121-signin-\(UUID().uuidString.prefix(8).lowercased())"
        let report = try AppReport.make(named: "signin")
        print("ES-S1: in the sign-in sheet, choose Continue, then sign in as \(owner.userID.rawValue) with password \(owner.password)")

        // Act
        let app = try await AppBundleRig.open(
            bundle, root: root, keychainRun: run, report: report.file, environment: ["FABRIC_SIGN_IN_SERVER": instance.baseURL.absoluteString])
        defer { app.forceTerminate() }
        let signedIn = try await report.waitFor("signedIn", timeout: .seconds(900))
        let account = try signedIn.decode(String.self, at: "account")
        let device = try signedIn.decode(String.self, at: "deviceId")
        await AppBundleRig.quit(app)
        KeychainCopy(service: KeychainNamespace.testRun(run).sealingKeyItem(try AccountKey(account)).service, account: account, hex: "").remove()
        let listed = try await HarnessHTTP(baseURL: instance.baseURL).send(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/devices"), bearer: owner.accessToken
        ).requiring(status: 200..<300, path: "devices").document()
        let devices = try listed.root.member("devices").elements().compactMap { try? $0.decode(String.self, at: "device_id") }
        await instance.stop()

        // Assert
        #expect(devices.contains(device))
        #expect(device != owner.deviceID.rawValue)
        #expect(report.events.firstIndex(of: "firstFrame") ?? Int.max < report.events.firstIndex(of: "signedIn") ?? Int.min)
    }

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
            let shown = try await report.waitFor("eventShown") { (try? $0.decode(String.self, at: "eventId")) == clicked.rawValue }
            let navigated = try await report.waitFor("navigated")
            let requests = try await scenario.proxy.counters().requests.values.reduce(0, +)
            await AppBundleRig.quit(app)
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

    /// C100 `secondAppLaunchYieldsActivationToFirstAndExitsWithoutWindow`: with the bundled app running on a root, a
    /// second instance launched through LaunchServices reports itself an activator that created no window and exits,
    /// while the first keeps running and draws no second first frame.
    @Test @MainActor func secondAppLaunchYieldsActivationToFirstAndExitsWithoutWindow() async throws {
        // Arrange
        let bundle = try AppBundleRig.assemble(suite: "gui")
        defer { AppBundleRig.unregister(bundle) }
        let root = try TestScratch.newFolder(named: "app-root")
        let firstReport = try AppReport.make(named: "first")
        let secondReport = try AppReport.make(named: "second")
        let first = try await AppBundleRig.open(bundle, root: root, keychainRun: "w121-second", report: firstReport.file)
        defer { first.forceTerminate() }
        _ = try await firstReport.waitFor("firstFrame")

        // Act
        let second = try await AppBundleRig.open(bundle, root: root, keychainRun: "w121-second", report: secondReport.file)
        let activator = try await secondReport.waitFor("activator")
        try await eventually("the second instance exits", timeout: .seconds(30), interval: .milliseconds(100)) { second.isTerminated }
        let firstRunning = !first.isTerminated
        await AppBundleRig.quit(first)

        // Assert
        #expect(try activator.decode(Int64.self, at: "windows") == 0)
        #expect(try activator.decode(String.self, at: "outcome") != "noInterface")
        #expect(secondReport.events == ["activator"])
        #expect(firstRunning)
        #expect(firstReport.events.filter { $0 == "firstFrame" }.count == 1)
    }

    /// ES-S5 (calls-mic): a voice call from the bundled app to the aiortc peer over tuwunel. The account is signed in and
    /// shares a room with the peer through an app-role host that then quits; the bundle, started with `FABRIC_SUITE_CALL`
    /// naming the room, places a voice call with the microphone (the owner grants it once), the peer answers by itself,
    /// the app reports the call connected, and the peer hears Fabric's audio.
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
            _ = try await report.waitFor("callPhase", timeout: .seconds(120)) { (try? $0.decode(String.self, at: "phase")) == "connected" }
            let heard = try await eventuallyFinds("the peer hears Fabric's audio", timeout: .seconds(30), interval: .milliseconds(250)) {
                let frames = try? await callee.stats().decode(Int64.self, at: "audio_frames")
                return frames.flatMap { $0 > 50 ? $0 : nil }
            }
            await AppBundleRig.quit(app)
            await callee.stop()
            return CallObservation(room: room.rawValue, audioFrames: heard, phases: report.lines().compactMap { try? $0.decode(String.self, at: "phase") })
        }

        // Assert
        #expect(observed.audioFrames > 50)
        #expect(observed.phases.starts(with: ["preparing", "inviting"]))
        #expect(observed.phases.contains("connected"))
    }

    /// ES-S2: `Fabric --self-test webrtc` in the bundle creates an `RTCPeerConnectionFactory` and a peer connection,
    /// which proves the rpath and the signature of `Contents/Frameworks/WebRTC.framework`.
    @Test func webrtcSelfTestCreatesAPeerConnectionInTheBundle() throws {
        // Arrange
        let bundle = try AppBundleRig.assemble(suite: "gui")
        defer { AppBundleRig.unregister(bundle) }
        let report = try AppReport.make(named: "selftest")
        let executable = bundle.app.appending(path: "Contents/MacOS/Fabric").path(percentEncoded: false)

        // Act
        let outcome = try ToolRun.run(executable, ["--self-test", "webrtc"], environment: ["FABRIC_APP_REPORT": report.file.path(percentEncoded: false)])
        let line = report.lines().first

        // Assert
        #expect(outcome.status == 0)
        #expect((try? line?.decode(String.self, at: "event")) == "selfTest")
        #expect((try? line?.decode(String.self, at: "outcome")) == "passed")
    }

    /// ES-S3: the bundle's `Info.plist` carries the keys of ES 1.12 and no `OSLogPreferences`, the icon is there,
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
        let keys = try ["CFBundleExecutable", "CFBundleIconFile", "CFBundleURLTypes", "NSPrincipalClass", "FabricBuildID", "LSMinimumSystemVersion"].map {
            try ToolRun.run("/usr/bin/plutil", ["-extract", $0, "raw", "-o", "-", plist]).status
        }
        let logPreferences = try ToolRun.run("/usr/bin/plutil", ["-extract", "OSLogPreferences", "raw", "-o", "-", plist]).status
        let verify = try ToolRun.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", bundle.app.path(percentEncoded: false)])
        let requirement = try ToolRun.run("/usr/bin/codesign", ["-d", "-r-", bundle.app.path(percentEncoded: false)])
        let designated = requirement.standardOutput + requirement.standardError
        let nested = try FileManager.default.subpathsOfDirectory(atPath: bundle.app.appending(path: "Contents").path(percentEncoded: false))
            .filter { $0.hasSuffix(".app") }
        let icon = FileManager.default.fileExists(atPath: bundle.app.appending(path: "Contents/Resources/AppIcon.icns").path(percentEncoded: false))

        // Assert
        #expect(keys.allSatisfy { $0 == 0 })
        #expect(logPreferences != 0)
        #expect(verify.status == 0)
        #expect(designated.contains("identifier \"\(identifier)\""))
        #expect(designated.contains("anchor apple generic"))
        #expect(!designated.contains("cdhash"))
        #expect(nested.isEmpty)
        #expect(icon)
    }

    /// ES-S4, ES-B1 `app.coldLaunch` on the bench bundle: launched by LaunchServices with `--perf-scenario app.coldLaunch`
    /// over a root seeded with 2,000 rooms, the first frame comes p50 under 250 ms and p95 under 350 ms after the
    /// launcher's `CLOCK_UPTIME_RAW` reading, with the first page of rooms shown. The other `app.*` rows of ES-S4 run in
    /// their owners' Budget suites in process; their bundle scenarios are not built yet.
    @Test @MainActor func appColdLaunchOnTheBenchBundleIsWithinBudget() async throws {
        // Arrange
        let bundle = try AppBundleRig.assemble(suite: "bench")
        defer { AppBundleRig.unregister(bundle) }
        let seeded = try await SeededAppRoot.make(rooms: 2_000)
        defer { seeded.cleanUp() }
        let result = seeded.root.appending(path: "app.coldLaunch.json")
        var samples: [UInt64] = []
        var rooms: [Int64] = []

        // Act
        for _ in 0..<5 {
            try? FileManager.default.removeItem(at: result)
            let report = try AppReport.make(named: "cold")
            let before = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            let app = try await AppBundleRig.open(
                bundle, root: seeded.root, keychainRun: seeded.keychainRun, report: report.file,
                arguments: ["--perf-scenario", "app.coldLaunch", "--perf-root", seeded.root.path(percentEncoded: false)])
            let line = try await eventuallyFinds("the scenario writes its result", timeout: .seconds(60), interval: .milliseconds(50)) {
                try? JSONDocument.parse(Array(try Data(contentsOf: result))).root
            }
            try await eventually("the app quits after the scenario", timeout: .seconds(60), interval: .milliseconds(100)) { app.isTerminated }
            let firstFrame = UInt64(try line.decode(String.self, at: "firstFrameUptimeNanoseconds")) ?? 0
            samples.append(firstFrame &- before)
            rooms.append(try line.decode(Int64.self, at: "rooms"))
        }
        let sorted = samples.sorted()

        // Assert
        #expect(sorted[2] < 250_000_000, "\(sorted)")
        #expect(sorted[4] < 350_000_000, "\(sorted)")
        #expect(rooms.allSatisfy { $0 == 60 })
    }
}

/// What ES-S5 observed.
struct CallObservation: Sendable {
    /// The room of the call.
    let room: String
    /// The audio frames the peer heard.
    let audioFrames: Int64
    /// The call phases the app reported, in order.
    let phases: [String]
}

/// What PN-S40 observed.
struct ClickObservation: Sendable {
    /// The room the app reported showing the event in.
    let shownRoom: String
    /// The event the app navigated to.
    let destination: String
    /// Requests the proxy saw after it started refusing.
    let requests: Int
    /// The room clicked.
    let room: String
    /// The event clicked.
    let event: String
}

/// The `x-fabric-open:` URL of a clicked event, with the store's nids as the poster writes them (PN 1.8.6), read from the
/// store's identifier tables, which hold no sealed column.
enum ClickURL {
    /// The URL of `event` in `room` of `account` under `root`.
    static func make(root: URL, account: AccountKey, room: RoomId, event: EventId) throws -> URL {
        let store = FabricPaths(root: root).account(account).store.path(percentEncoded: false)
        let roomNid = try nid("SELECT room_nid FROM room_ref WHERE room_id = '\(room.rawValue)'", store: store)
        let eventNid = try nid("SELECT event_nid FROM event_ref WHERE event_id = '\(event.rawValue)'", store: store)
        guard let url = URL(string: "x-fabric-open://n?v=1&k=event&a=\(account.rawValue)&r=\(roomNid)&e=\(eventNid)") else {
            throw AgentRigError.tool("the activation URL did not form")
        }
        return url
    }

    /// The one integer `query` reads.
    private static func nid(_ query: String, store: String) throws -> Int64 {
        let outcome = try ToolRun.require("/usr/bin/sqlite3", ["-readonly", store, query])
        guard let value = Int64(outcome.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw AgentRigError.tool("no nid for \(query)")
        }
        return value
    }
}
