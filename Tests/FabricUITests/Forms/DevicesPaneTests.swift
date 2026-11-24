import AppKit
import FabricAPI
import FabricAccount
import FabricCore
import FabricPlatform
import FabricPresentation
import FabricTestTime
import Foundation
import SwiftUI
import Testing

@testable import FabricUI

/// Settings › Devices as a person meets it (DESIGN 3.24.3): where each device's sign-out leads and why there is none, the
/// old sessions of this Mac in their own section, a list read again on return to Fabric, and a row that never prints a
/// device's ID twice (C-328, C-329, C-330, C-333, C-336).
@MainActor
struct DevicesPaneTests {
    /// This Mac and another device.
    nonisolated private static let sessions = [
        DeviceSession(id: try! DeviceId("THISDEVICE"), name: UserText("This Mac"), lastSeen: nil, isCurrent: true),
        DeviceSession(id: try! DeviceId("OTHERPHONE"), name: UserText("Phone"), lastSeen: nil, isCurrent: false),
    ]

    /// The same account once the other device was signed out on the account page.
    nonisolated private static let afterSignOut = [sessions[0]]

    /// This Mac, another device and an old session of this Mac the server no longer lists.
    nonisolated private static let withOldSession = sessions + [
        DeviceSession(id: try! DeviceId("OLDLAPTOP"), name: nil, lastSeen: nil, isCurrent: false, origin: .oldSessionOfThisMac(serverListsIt: false))
    ]

    /// An OAuth server's account page listing `actions` at `https://auth.example.org/account`, or none (`page` false).
    nonisolated private static func oauth(_ actions: [AccountManagementAction], page: Bool = true) throws -> AccountManagementPolicy {
        let metadata = AuthServerMetadata(
            issuer: "https://auth.example.org/", authorizationEndpoint: try EndpointURL("https://auth.example.org/authorize"),
            tokenEndpoint: try EndpointURL("https://auth.example.org/token"), accountManagementURI: page ? "https://auth.example.org/account" : nil,
            accountManagementActionsSupported: actions)
        return AccountManagementPolicy(versions: .known(SupportedVersions(versions: ["v1.16"])), capabilities: .known(ServerCapabilities()), authMetadata: .known(metadata))
    }

    /// A pane over `manager`.
    private static func model(_ manager: ScriptedDeviceManager) -> SessionsModel {
        let time = ManualTimeSource().timeSource
        return SessionsModel(manager: manager, stages: UIAStageModel(time: time), time: time)
    }

    /// A quiet read keeps the rows shown until the server's new list replaces them, with no loading state in between, and
    /// one that fails keeps them (C-330).
    @Test func aQuietReadKeepsTheRowsUntilTheNewListReplacesThem() async {
        // Arrange
        let changed = Self.model(ScriptedDeviceManager(listings: [.listed(Self.sessions), .listed(Self.afterSignOut)]))
        let failing = Self.model(ScriptedDeviceManager(listings: [.listed(Self.sessions), .failed(.offline)]))
        changed.load()
        failing.load()
        await changed.settled()
        await failing.settled()

        // Act
        changed.refresh()
        failing.refresh()
        let during = changed.state.listing
        await changed.settled()
        await failing.settled()

        // Assert
        #expect(during == .listed(Self.sessions))
        #expect(changed.state.listing == .listed(Self.afterSignOut))
        #expect(failing.state.listing == .listed(Self.sessions))
        #expect(failing.state.notice == nil)
    }

    /// Fabric becoming active again, as it does when the person comes back from the account page in the browser, reads
    /// the list again, and a device signed out there leaves the pane (DESIGN 3.24.3, C-330).
    @Test func becomingActiveReadsTheListAgain() async {
        // Arrange
        let manager = ScriptedDeviceManager(listings: [.listed(Self.sessions), .listed(Self.sessions), .listed(Self.afterSignOut)])
        let model = Self.model(manager)
        model.load()
        await model.settled()
        let pane = await Pane(model)
        await model.settled()
        let readsBefore = manager.asked.filter { $0 == "list" }.count

        // Act
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApplication.shared)
        await model.settled()
        let reads = manager.asked.filter { $0 == "list" }.count - readsBefore
        let labels = await pane.labels(missing: "Phone")
        pane.close()

        // Assert
        #expect(reads == 1)
        #expect(model.state.listing == .listed(Self.afterSignOut))
        #expect(!labels.contains { $0.hasPrefix("Phone") }, "\(labels)")
    }

    /// The account page's link carries the website it opens, spoken and in a line under it, so it never reads as
    /// Fabric's own sign-out (DESIGN 3.24.3, C-328).
    @Test func theAccountPagesLinkSaysWhichWebsiteItOpens() async throws {
        // Arrange
        let model = Self.model(ScriptedDeviceManager(listing: .listed(Self.sessions), management: try Self.oauth([.deviceDelete])))
        model.load()
        await model.settled()
        model.chosenDevice.value = Self.sessions[1].id

        // Act
        let pane = await Pane(model)
        let labels = await pane.labels(showing: SessionsCopy.pageLinkSpoken(.signOut, host: "auth.example.org"))
        pane.close()

        // Assert
        #expect(labels.contains(SessionsCopy.pageLinkSpoken(.signOut, host: "auth.example.org")), "\(labels)")
        #expect(labels.contains(SessionsCopy.pageLinkHelp(host: "auth.example.org")), "\(labels)")
        #expect(!labels.contains(SessionsCopy.signOut), "\(labels)")
    }

    /// A device whose sign-out the server does not offer says why under the buttons, before anyone asks: Manage Account…
    /// when the account page lists no device action, and that the server lets no app do it when it has no page (C-329).
    @Test(arguments: [false, true])
    func aSignOutTheServerDoesNotOfferSaysWhy(page: Bool) async throws {
        // Arrange
        let model = Self.model(ScriptedDeviceManager(listing: .listed(Self.sessions), management: try Self.oauth([], page: page)))
        model.load()
        await model.settled()
        model.chosenDevice.value = Self.sessions[1].id
        let expected = page ? SessionsCopy.useManageAccount : SessionsCopy.serverSignsOutNoDevices

        // Act
        let pane = await Pane(model)
        let labels = await pane.labels(showing: expected)
        pane.close()

        // Assert
        #expect(labels.contains(expected), "\(labels)")
        #expect(labels.contains(SessionsCopy.rename), "\(labels)")
    }

    /// An old session of this Mac is drawn in its own section with Remove… and Not Now, never with Rename…, which a device
    /// the server may no longer list cannot take (C-333).
    @Test func oldSessionsOfThisMacHaveTheirOwnSectionWithRemoveAndNotNow() async {
        // Arrange
        let model = Self.model(ScriptedDeviceManager(listing: .listed(Self.withOldSession)))
        model.load()
        await model.settled()
        model.chosenDevice.value = Self.withOldSession[2].id

        // Act
        let pane = await Pane(model)
        let labels = await pane.labels(showing: SessionsCopy.oldSessionsTitle)
        pane.close()

        // Assert
        #expect(labels.contains(SessionsCopy.oldSessionsTitle), "\(labels)")
        #expect(labels.contains(SessionsCopy.remove), "\(labels)")
        #expect(labels.contains(SessionsCopy.notNow), "\(labels)")
        #expect(!labels.contains(SessionsCopy.rename), "\(labels)")
    }

    /// A device without a name the server never saw shows its ID once, as its name, says that no activity was recorded,
    /// and is read as unnamed (C-336).
    @Test func anUnnamedDeviceNeverSeenShowsItsIDOnce() throws {
        // Arrange
        let session = DeviceSession(id: try DeviceId("QWERTYUIOP"), name: nil, lastSeen: nil, isCurrent: false)

        // Act
        let row = DeviceRowContent(session, verified: false, now: Date(timeIntervalSince1970: 1_700_000_000), locale: Locale(identifier: "en_US"))

        // Assert
        #expect(row.name == "QWERTYUIOP")
        #expect(row.detail == DeviceRowCopy.noActivity)
        #expect(row.spokenName == "\(SessionsCopy.unnamed), QWERTYUIOP")
    }
}

/// A Devices pane hosted in a window of its own that is never shown, read as VoiceOver reads it.
@MainActor
private struct Pane {
    /// The window.
    let window: NSWindow
    /// The pane's host.
    let host: NSView
    /// The most main-queue turns a read waits for SwiftUI to draw the state it expects.
    static let turns = 200

    /// The pane of `model`, its accessibility tree built.
    init(_ model: SessionsModel) async {
        let host = NSHostingView(rootView: SessionsView(model: model, open: { _ in }))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 560, height: 700), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        SuiteDriverCommands.announced = false
        _ = await withCheckedContinuation { (done: CheckedContinuation<Int, Never>) in
            SuiteDriverCommands.prepare(NSApplication.shared) { done.resume(returning: $0) }
        }
        self.window = window
        self.host = host
    }

    /// The labels once one equals `expected`, waiting main-queue turns for SwiftUI to apply the model's state.
    func labels(showing expected: String) async -> [String] {
        await labels { $0.contains(expected) }
    }

    /// The labels once none starts with `prefix`.
    func labels(missing prefix: String) async -> [String] {
        await labels { labels in !labels.contains { $0.hasPrefix(prefix) } }
    }

    /// The labels once `done` holds for them, or after `turns` turns.
    private func labels(until done: ([String]) -> Bool) async -> [String] {
        host.layoutSubtreeIfNeeded()
        var labels = SessionsEmptyListTests.labels(under: host)
        for _ in 0..<Self.turns where !done(labels) {
            await withCheckedContinuation { (turn: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async { turn.resume() }
            }
            host.layoutSubtreeIfNeeded()
            labels = SessionsEmptyListTests.labels(under: host)
        }
        return labels
    }

    /// Closes the window.
    func close() {
        window.close()
    }
}
