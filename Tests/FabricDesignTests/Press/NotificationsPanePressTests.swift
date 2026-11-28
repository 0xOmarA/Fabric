import AppKit
import FabricComponents
import FabricAPI
import FabricCore
import FabricNotify
import FabricPresentation
import FabricRuntime
import FabricTestHarness
import FabricTestTime
import FabricUI
import Synchronization
import Testing

/// Settings › Notifications in the Settings window's own layout, pressed as VoiceOver presses it (third audit NO2): a
/// change that did not take effect is said under the row it was made on, as the inline error line with Try Again, not in
/// grey at the foot of the pane; Try Again applies the same change again, and once it is taken the line goes.
@MainActor
@Suite(.serialized)
struct NotificationsPanePressTests {
    /// Direct chats unchecked while the server refuses it: the refusal's sentence shows between the Direct chats row
    /// and the Calls row; Try Again sends the same change, which is taken, and the sentence goes.
    @Test func aRefusedChangeIsSaidUnderItsRowAndTryAgainAppliesItAgain() async throws {
        // Arrange
        DrawnTextReader.enable()
        let controller = AnsweringNotificationController([.failed(.connection(.refused(.forbidden))), .applied])
        let model = NotificationSettingsModel(snapshot: Self.snapshot, controller: controller, time: ManualTimeSource().timeSource)
        let window = Self.window(for: model)
        defer { window.close() }
        let directChats = try #require(window.window.contentView.flatMap { Self.checkbox(NotificationCopy.directChats, in: $0) })
        let sentence = NotificationCopy.notice(.failed(.rule(.directChats(.off)), .connection(.refused(.forbidden))))

        // Act
        _ = directChats.accessibilityPerformPress()
        await model.settled()
        let refused = Self.window(for: model)
        defer { refused.close() }
        let texts = DrawnTextReader.texts(of: refused.window)
        let line = texts.first { $0.text == sentence }?.frame
        let directChatsTop = Self.checkboxTop(NotificationCopy.directChats, in: refused.window)
        let callsTop = Self.checkboxTop(NotificationCopy.calls, in: refused.window)
        let retried = refused.press(AccountFormCopy.tryAgain)
        if retried {
            await SwiftUIElements.turns(until: { controller.changes.count == 2 })
        }
        await model.settled()
        let applied = Self.window(for: model)
        defer { applied.close() }
        let shownAfter = applied.shows(sentence)

        // Assert
        #expect(controller.changes == [.rule(.directChats(.off)), .rule(.directChats(.off))])
        let lineTop = try #require(line, "the window shows \(texts.map(\.text))").y
        #expect(lineTop > (try #require(directChatsTop)))
        #expect(lineTop < (try #require(callsTop)))
        #expect(retried)
        #expect(!shownAfter)
    }

    /// The previews heading belongs to its radio choices, with a longer gap from delivery.
    @Test func notificationPreviewChoicesHaveTheirOwnGroup() throws {
        // Arrange
        DrawnTextReader.enable()
        let model = NotificationSettingsModel(snapshot: Self.snapshot, controller: AnsweringNotificationController([]), time: ManualTimeSource().timeSource)
        let window = Self.window(for: model)
        defer { window.close() }

        // Act
        let text = DrawnTextReader.texts(of: window.window)
        let leading = Self.checkboxTop(NotificationCopy.onThisMac, in: window.window)
        let label = text.first { $0.text == NotificationCopy.privacy }?.frame
        let choice = Self.markTop(NotificationCopy.privacy(.full), role: .radioButton, in: window.window)

        // Assert
        let checkTop = try #require(leading)
        let heading = try #require(label)
        let first = try #require(choice)
        #expect(heading.y - checkTop > 35)
        #expect(first - (heading.y + heading.height) <= 14)
    }

    /// A held write marks exactly the changed row while System Settings can still be opened.
    @Test func pendingWriteKeepsTheSystemActionReachable() async throws {
        // Arrange
        DrawnTextReader.enable()
        let release = ClockFreeLatch()
        let controller = DelayedNotificationController(release: release)
        let actions = RecordedNotificationActions()
        let model = NotificationSettingsModel(snapshot: Self.snapshot, controller: controller, time: ManualTimeSource().timeSource)
        let window = SettingsPressWindow(account: StoragePanePressTests.ava, pane: .notifications) { settings in
            SettingsPaneViews.notifications(model, actions: actions, settings: settings)
        }
        window.window.setContentSize(NSSize(width: 780, height: 1280))
        window.layout()
        defer {
            release.open()
            window.close()
        }

        // Act
        model.apply(.rule(.directChats(.off)))
        window.layout()
        let lines = DrawnTextReader.texts(of: window.window).filter { $0.text == NotificationCopy.saving }
        let direct = Self.checkboxTop(NotificationCopy.directChats, in: window.window)
        let calls = Self.checkboxTop(NotificationCopy.calls, in: window.window)
        let previous = model.state.snapshot.directChats
        let opened = window.press(NotificationCopy.openNotificationSettings)
        release.open()
        await model.settled()

        // Assert
        #expect(lines.count == 1)
        let top = try #require(lines.first?.frame.y)
        let directTop = try #require(direct)
        let callsTop = try #require(calls)
        #expect(top > directTop && top < callsTop)
        #expect(previous == .on)
        #expect(opened && actions.presses == [.openNotificationPermissionSettings])
    }

    /// Calls unchecked while the server holds the write: Calls shows unchecked at once, alone locked with Saving… under
    /// it, and every other row stays usable; Invitations unchecked meanwhile waits its turn instead of being dropped, and
    /// both changes reach the account in the order they were made (C-74: every checkbox went grey, Calls stayed checked).
    @Test func aHeldWriteShowsItsNewValueAndLeavesTheOtherRowsUsable() async throws {
        // Arrange
        let release = ClockFreeLatch()
        let controller = HeldNotificationController(release: release)
        let model = NotificationSettingsModel(snapshot: Self.snapshot, controller: controller, time: ManualTimeSource().timeSource)
        let window = Self.window(for: model)
        defer {
            release.open()
            window.close()
        }

        // Act
        model.apply(.rule(.calls(.off)))
        window.layout()
        let root = try #require(window.window.contentView)
        let calls = try #require(Self.checkbox(NotificationCopy.calls, in: root))
        let callsWhileHeld = (calls.state, calls.isEnabled)
        let others = [NotificationCopy.onThisMac, NotificationCopy.background, NotificationCopy.directChats, NotificationCopy.invites]
            .compactMap { Self.checkbox($0, in: root) }.map(\.isEnabled)
        let invites = try #require(Self.checkbox(NotificationCopy.invites, in: root))
        _ = invites.accessibilityPerformPress()
        window.layout()
        let invitesWhileWaiting = Self.checkbox(NotificationCopy.invites, in: root)?.state
        release.open()
        await SwiftUIElements.turns(until: { controller.changes.count == 2 })
        await model.settled()

        // Assert
        #expect(callsWhileHeld == (.off, false))
        #expect(others == [true, true, true, true])
        #expect(invitesWhileWaiting == .off)
        #expect(controller.changes == [.rule(.calls(.off)), .rule(.invites(.off))])
    }

    /// The system has not yet been asked to let Fabric show notifications: How to notify you says so with Allow
    /// Notifications… beside it, which asks (A144: the sentence stood over a ticked "Notifications on this Mac" with no
    /// way to allow them).
    @Test func notificationsNotYetAllowedOfferToAllowThemBesideTheLine() {
        // Arrange
        DrawnTextReader.enable()
        let actions = RecordedNotificationActions()
        let snapshot = NotificationSettingsSnapshot(
            effective: .degraded(.notificationsNotAuthorized(.notDetermined)), deviceDelivery: .on, privacy: .full, receipts: .publicReceipt,
            background: .on, agent: .running, groupRooms: .everyMessage, directChats: .on, calls: .on, invites: .on, keywords: [], everythingOff: false)
        let model = NotificationSettingsModel(snapshot: snapshot, controller: AnsweringNotificationController([]), time: ManualTimeSource().timeSource)
        let window = SettingsPressWindow(account: StoragePanePressTests.ava, pane: .notifications) { settings in
            SettingsPaneViews.notifications(model, actions: actions, settings: settings)
        }
        window.window.setContentSize(NSSize(width: SettingsColumnMetrics.windowWidth, height: SettingsColumnMetrics.windowHeight * 2))
        window.layout()
        defer { window.close() }

        // Act
        let pressed = window.press(BannerCopy.label(of: .requestNotificationPermission))

        // Assert
        #expect(pressed)
        #expect(actions.presses == [.requestNotificationPermission])
    }

    /// An unreadable first read offers one retry when it can recover.
    @Test func unavailableNotificationsCanRetryTheRead() {
        // Arrange
        DrawnTextReader.enable()
        var presses = 0
        let window = SettingsPressWindow(account: StoragePanePressTests.ava, pane: .notifications) { settings in
            SettingsPaneViews.notificationReadState(.unavailable, settings: settings, retry: { presses += 1 })
        }

        // Act
        let words = window.shows(NotificationCopy.unreadable)
        let accepted = window.press(AccountFormCopy.tryAgain)
        window.close()

        // Assert
        #expect(words && accepted && presses == 1)
    }

    /// Hosts the pane at its usual width with room for the push-rule rows and their inline error.
    private static func window(for model: NotificationSettingsModel) -> SettingsPressWindow {
        let window = SettingsPressWindow(account: StoragePanePressTests.ava, pane: .notifications) { settings in
            SettingsPaneViews.notifications(model, actions: NoBannerActions(), settings: settings)
        }
        window.window.setContentSize(
            NSSize(width: SettingsColumnMetrics.windowWidth, height: SettingsColumnMetrics.windowHeight * 2))
        window.layout()
        return window
    }

    /// Finds the native checkbox mark by its VoiceOver label. The visible title is hidden from the accessibility tree.
    private static func checkbox(_ label: String, in view: NSView) -> NSButton? {
        mark(label, role: .checkBox, in: view)
    }

    /// Finds the native choice mark of `role` by its VoiceOver label.
    private static func mark(_ label: String, role: NSAccessibility.Role, in view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.accessibilityRole() == role, button.accessibilityLabel() == label {
            return button
        }
        return view.subviews.lazy.compactMap { mark(label, role: role, in: $0) }.first
    }

    /// The checkbox mark's top in the same window coordinates as `DrawnTextReader`.
    private static func checkboxTop(_ label: String, in window: NSWindow) -> Double? {
        markTop(label, role: .checkBox, in: window)
    }

    /// The top of the choice mark of `role` labelled `label`, in the same window coordinates as `DrawnTextReader`.
    private static func markTop(_ label: String, role: NSAccessibility.Role, in window: NSWindow) -> Double? {
        guard let root = FrameView.of(window), let mark = mark(label, role: role, in: root) else {
            return nil
        }
        return Double(root.bounds.height - mark.convert(mark.bounds, to: nil).maxY)
    }

    /// An account whose rules notify for everything.
    static let snapshot = NotificationSettingsSnapshot(
        effective: .on, deviceDelivery: .on, privacy: .full, receipts: .publicReceipt, background: .on, agent: .running,
        groupRooms: .everyMessage, directChats: .on, calls: .on, invites: .on, keywords: [], everythingOff: false)
}

/// A preference write held while the gallery visits other controls.
private struct DelayedNotificationController: NotificationSettingsControlling {
    /// Completes the write when opened.
    let release: ClockFreeLatch

    /// Keeps the old value visible until the fixture opens the gate.
    func apply(_ change: NotificationSettingsChange) async -> NotificationSettingsOutcome {
        await release.pass()
        return .applied
    }
}

/// A preference write held until the fixture opens the gate, recording each change as it arrives.
private final class HeldNotificationController: NotificationSettingsControlling, Sendable {
    /// Completes every write when opened.
    let release: ClockFreeLatch
    /// The changes so far.
    private let log = Mutex<[NotificationSettingsChange]>([])

    /// A controller holding its writes at `release`.
    init(release: ClockFreeLatch) {
        self.release = release
    }

    /// The changes applied so far.
    var changes: [NotificationSettingsChange] {
        log.withLock { $0 }
    }

    /// Records the change and answers once the gate opens.
    func apply(_ change: NotificationSettingsChange) async -> NotificationSettingsOutcome {
        log.withLock { $0.append(change) }
        await release.pass()
        return .applied
    }
}

/// Records the system notification link independently of the preference backend.
@MainActor
private final class RecordedNotificationActions: BannerActions {
    /// The actions that reached the window.
    private(set) var presses: [BannerButton] = []

    /// Records the requested navigation.
    func perform(_ button: BannerButton) { presses.append(button) }
}

/// A notification controller that gives its answers in order, the last one to every later change, and records the
/// changes.
private final class AnsweringNotificationController: NotificationSettingsControlling, Sendable {
    /// The answers left.
    private let answers: Mutex<[NotificationSettingsOutcome]>
    /// The changes so far.
    private let log = Mutex<[NotificationSettingsChange]>([])

    /// A controller answering `answers` in order.
    init(_ answers: [NotificationSettingsOutcome]) {
        self.answers = Mutex(answers)
    }

    /// The changes applied so far.
    var changes: [NotificationSettingsChange] {
        log.withLock { $0 }
    }

    /// Records the change and gives the next answer.
    func apply(_ change: NotificationSettingsChange) async -> NotificationSettingsOutcome {
        log.withLock { $0.append(change) }
        return answers.withLock { $0.count > 1 ? $0.removeFirst() : $0.first ?? .applied }
    }
}

/// Banner buttons that do nothing.
private struct NoBannerActions: BannerActions {
    /// Nothing.
    func perform(_ button: BannerButton) {}
}
