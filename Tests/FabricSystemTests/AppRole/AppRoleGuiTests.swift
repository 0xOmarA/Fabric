import AppKit
import FabricCore
import FabricJSON
import FabricStore
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The app role of the real bundle (ES 4.3 gui checks; PN-S40, C100, ES-B1): launched through LaunchServices as Finder,
/// the Dock and notification clicks launch it, observed through its suite report and the fault proxy.
///
/// The `gui` suite runs them (`scripts/test.sh gui --opt-in`, the owner at the Mac: windows come on screen, the bundle
/// is signed with the owner's identity and sealing items are placed in the login keychain); everywhere else they are
/// skipped. ES-S1 (OAuth sign-in in the bundle, the owner clicking Continue) and ES-S5 (`calls-mic`) are not here: the
/// app role does not offer sign-in completion or calls yet (see the package report).
@Suite(.scratchDirectory, .serialized, .timeLimit(.minutes(30)), .enabled(if: GuiSuite.isOptedIn))
struct AppRoleGuiTests {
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
