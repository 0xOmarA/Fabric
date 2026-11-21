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
        if let button = view as? NSButton, button.accessibilityRole() == .checkBox, button.accessibilityLabel() == label {
            return button
        }
        return view.subviews.lazy.compactMap { checkbox(label, in: $0) }.first
    }

    /// The checkbox mark's top in the same window coordinates as `DrawnTextReader`.
    private static func checkboxTop(_ label: String, in window: NSWindow) -> Double? {
        guard let root = FrameView.of(window), let mark = checkbox(label, in: root) else {
            return nil
        }
        return Double(root.bounds.height - mark.convert(mark.bounds, to: nil).maxY)
    }

    /// An account whose rules notify for everything.
    static let snapshot = NotificationSettingsSnapshot(
        effective: .on, deviceDelivery: .on, privacy: .full, receipts: .publicReceipt, background: .on, agent: .running,
        groupRooms: .everyMessage, directChats: .on, calls: .on, invites: .on, keywords: [], everythingOff: false)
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
