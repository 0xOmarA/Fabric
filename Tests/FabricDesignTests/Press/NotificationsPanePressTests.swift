import AppKit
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
        let window = SettingsPressWindow(account: StoragePanePressTests.ava, pane: .notifications) { settings in
            SettingsPaneViews.notifications(model, actions: NoBannerActions(), settings: settings)
        }
        let sentence = NotificationCopy.notice(.failed(.rule(.directChats(.off)), .connection(.refused(.forbidden))))

        // Act
        let pressed = window.press(NotificationCopy.directChats)
        await model.settled()
        window.layout()
        let texts = DrawnTextReader.texts(of: window.window)
        let line = texts.first { $0.text == sentence }?.frame
        let directChats = texts.first { $0.text == NotificationCopy.directChats }?.frame
        let calls = texts.first { $0.text == NotificationCopy.calls }?.frame
        let retried = window.press(AccountFormCopy.tryAgain)
        await model.settled()
        window.layout()
        let shownAfter = window.shows(sentence)
        window.close()

        // Assert
        #expect(pressed)
        #expect(controller.changes == [.rule(.directChats(.off)), .rule(.directChats(.off))])
        let lineTop = try #require(line, "the window shows \(texts.map(\.text))").y
        #expect(lineTop > (try #require(directChats).y))
        #expect(lineTop < (try #require(calls).y))
        #expect(retried)
        #expect(!shownAfter)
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
