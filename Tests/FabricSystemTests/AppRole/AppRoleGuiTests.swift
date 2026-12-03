import AppKit
import CoreGraphics
import FabricAccount
import FabricCore
import FabricJSON
import FabricStore
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The app role of the real bundle that needs the owner at the Mac (ES 4.3 gui checks; ES-S1, C100): they run only in
/// `scripts/test.sh gui --opt-in` started by him outside the machine queue, and are listed in docs/ACCEPTANCE.md
/// ("Checks that need the owner") and scripts/expected-skips.txt. ES-S1 needs a person in the system browser sheet: it
/// prints what to do and waits for the account. The foreground check explicitly opens an isolated ordinary GUI
/// and reads WindowServer’s frontmost window after it draws. Automated duplicate launches only signal the running test copy.
@Suite(.scratchDirectory, .serialized, .timeLimit(.minutes(30)), .enabled(if: GuiSuite.isOptedIn), .skippedUnderTheScreenRequest)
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
        let signedIn = try await report.line("signedIn", from: app) { _ in true }
        let account = try signedIn.decode(String.self, at: "account")
        let device = try signedIn.decode(String.self, at: "deviceId")
        await AppBundleRig.quitAwaitingExit(app, root: root)
        let listed = try await HarnessHTTP(baseURL: instance.baseURL).send(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/devices"), bearer: owner.accessToken
        ).requiring(status: 200..<300, path: "devices").document()
        let devices = try listed.root.member("devices").elements().compactMap { try? $0.decode(String.self, at: "device_id") }
        await instance.stop()

        // Assert
        #expect(!account.isEmpty)
        #expect(devices.contains(device))
        #expect(device != owner.deviceID.rawValue)
        #expect(report.events.firstIndex(of: "firstFrame") ?? Int.max < report.events.firstIndex(of: "signedIn") ?? Int.min)
    }

    /// A cold user open keeps the foreground through the first window and runtime startup, including the
    /// interval where a delayed policy change used to return it to the previous app. The keychain suite packages
    /// the real executable with isolated account data and an ordinary application plist.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["FABRIC_TEST_FOREGROUND_LAUNCH"] == "1"))
    @MainActor func userOpenKeepsTheForegroundAfterTheFirstFrame() async throws {
        // Arrange
        let bundle = try AppBundleRig.assemble(suite: "keychain")
        defer { AppBundleRig.unregister(bundle) }
        let root = try TestScratch.newFolder(named: "foreground-root")
        let report = try AppReport.make(named: "foreground")
        let plist = try #require(Bundle(url: bundle.app))
        #expect(plist.object(forInfoDictionaryKey: "LSUIElement") == nil)

        // Act
        let app = try await AppBundleRig.open(bundle, root: root, keychainRun: "user-open", report: report.file, foreground: true)
        defer { if !app.isTerminated { app.forceTerminate() } }
        _ = try await report.line("firstFrame", from: app) { _ in true }

        // Assert
        for _ in 0..<10 {
            #expect(app.activationPolicy == .regular)
            #expect(NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier)
            let windows = try #require(CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]])
            let front = windows.first { ($0[kCGWindowLayer as String] as? Int) == 0 && ($0[kCGWindowAlpha as String] as? Double ?? 0) > 0 }
            #expect(front?[kCGWindowOwnerPID as String] as? Int32 == app.processIdentifier)
            try await Task.sleep(for: .milliseconds(100))
        }
        let secondReport = try AppReport.make(named: "foreground-duplicate")
        let duplicate = try await AppBundleRig.open(bundle, root: root, keychainRun: "user-open", report: secondReport.file, foreground: true)
        _ = try await secondReport.line("activator", from: duplicate) { _ in true }
        await AppBundleRig.awaitExit(duplicate)
        #expect(app.isActive)
        #expect(NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier)
        await AppBundleRig.quitAwaitingExit(app, root: root)
    }
}

/// What ES-S5 observed.
struct CallObservation: Sendable {
    /// The room of the call.
    let room: String
    /// Fabric's audio frames the peer had heard when it reported hearing them (`MatrixCallPeer.heardAudio()`).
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
        try StoreToolRead.integer(query, in: store)
    }
}
