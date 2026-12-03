import AppKit
import FabricAPI
import FabricComponents
import FabricCore
import FabricNotify
import FabricPresentation
import FabricRuntime
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import SwiftUI
import Testing

/// Settings › Notifications in the states a person meets before or while the pane settles (C-80): the first read of the
/// account's settings, the line that replaces it when they cannot be read, a change the server holds (Calls unchecked,
/// alone locked with "Saving…" under it, and Invitations waiting its turn, C-74), and notifications the system has not
/// yet been asked to allow (A144), light and dark, in the Settings window's own layout.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct NotificationPaneStateRenders {
    /// The account's settings as last read: everything notifies.
    static let snapshot = NotificationSettingsSnapshot(
        effective: .on, deviceDelivery: .on, privacy: .full, receipts: .publicReceipt, background: .on, agent: .running,
        groupRooms: .everyMessage, directChats: .on, calls: .on, invites: .on, keywords: [], everythingOff: false)

    /// Each state, light and dark: the reading and unreadable panes, the held change with one waiting, and notifications
    /// not yet allowed.
    @Test func everyStateBeforeThePaneSettlesRenders() async throws {
        // Arrange
        DrawnTextReader.enable()
        let folder = try DesignRenders.folder(named: "settings-notifications")
        let release = ClockFreeLatch()
        defer { release.open() }
        let held = NotificationSettingsModel(snapshot: Self.snapshot, controller: HeldWrites(release: release), time: ManualTimeSource().timeSource)
        let notAllowed = NotificationSettingsModel(
            snapshot: NotificationSettingsSnapshot(
                effective: .degraded(.notificationsNotAuthorized(.notDetermined)), deviceDelivery: .on, privacy: .full, receipts: .publicReceipt,
                background: .on, agent: .running, groupRooms: .everyMessage, directChats: .on, calls: .on, invites: .on, keywords: [], everythingOff: false),
            controller: HeldWrites(release: release), time: ManualTimeSource().timeSource)
        held.apply(.rule(.calls(.off)))
        held.apply(.rule(.invites(.off)))
        let states: [(name: String, size: DesignSize, pane: (SettingsModel) -> SettingsPaneBody)] = [
            ("notifications-reading", SettingsRenders.size, { SettingsPaneBody.notificationReadState(.loading, settings: $0) }),
            ("notifications-unreadable", SettingsRenders.size, { SettingsPaneBody.notificationReadState(.unavailable, settings: $0, retry: {}) }),
            ("notifications-saving", SettingsRenders.wholeForm, { SettingsPaneBody.notifications(held, actions: NoActions(), settings: $0) }),
            ("notifications-not-allowed", SettingsRenders.size, { SettingsPaneBody.notifications(notAllowed, actions: NoActions(), settings: $0) }),
        ]

        // Act
        var outputs: [RenderOutput] = []
        var savingLines = 0
        for state in states {
            let window = SettingsPressWindow(account: StoragePanePressTests.ava, pane: .notifications, rows: state.pane)
            window.window.setContentSize(NSSize(width: state.size.width, height: state.size.height))
            window.layout()
            if state.name == "notifications-saving" {
                savingLines = DrawnTextReader.texts(of: window.window).filter { $0.text == NotificationCopy.saving }.count
            }
            for appearance in RenderSet.a.appearances {
                let key = try RenderKey(surface: "s24", state: state.name, appearance: appearance, size: state.size)
                outputs.append(try WindowRenderer.render(window.window, RenderRequest(key: key), into: folder))
            }
            window.close()
        }

        // Assert
        #expect(savingLines == 2)
        #expect(outputs.count == states.count * RenderSet.a.appearances.count)
        #expect(outputs.allSatisfy { FileManager.default.fileExists(atPath: $0.png.path(percentEncoded: false)) })
    }
}

/// Writes the server holds until the render is done.
private struct HeldWrites: NotificationSettingsControlling {
    /// Completes every write when opened.
    let release: ClockFreeLatch

    /// Holds the write.
    func apply(_ change: NotificationSettingsChange) async -> NotificationSettingsOutcome {
        await release.pass()
        return .applied
    }
}

/// Banner buttons that do nothing.
private struct NoActions: BannerActions {
    /// Nothing.
    func perform(_ button: BannerButton) {}
}
