import AppKit
import FabricAccount
import FabricComponents
import FabricCore
import FabricE2EE
import FabricPresentation
import FabricTestTime
import FabricUI
import Synchronization
import SwiftUI
import Testing

/// Settings › Privacy & Security pressed the way VoiceOver presses it, in the Settings window's own layout
/// (`SettingsModalController` over `SettingsColumnsController`, whose content column hosts the pane in the
/// `NSHostingController` the app uses). The pane's SwiftUI elements exist only while an assistive client asks for the
/// enhanced interface, which this process turns on as its renders do (`DrawnTextReader.enable`).
@MainActor
@Suite(.serialized)
struct PrivacyPanePressTests {
    /// A recovery key "shown only now" in the encryption card's strip stays until the person leaves it (third audit SE2):
    /// pressing Back up message keys right under it starts nothing and leaves the key on screen; after Later (the strip's
    /// way out short of confirming the key, which this Mac keeps) the same press asks to turn backup off. Each window is built over the models as they stand, so what it shows is their state (hosted
    /// SwiftUI updates on a run-loop turn the test never takes); a checkbox row's press reports false though its action
    /// ran, so the model's state is the oracle of that press.
    @Test func aShownRecoveryKeySurvivesAPressOfTheCardUntilLater() async throws {
        // Arrange
        DrawnTextReader.enable()
        let gateway = KeyMakingGateway()
        let actions = SecurityActionModel(account: Self.account.key, gateway: gateway, stages: UIAStageModel(time: ManualTimeSource().timeSource), time: ManualTimeSource().timeSource)
        let facts = PrivacyFacts(account: Self.account, server: "example.org", allowInvitations: nil, blocked: nil, sharingPolicy: nil)
        let overview = SecurityOverview(identity: .verified, recovery: .loaded(.configured), keyStorage: .consistent, flows: [], serverBackup: .present)
        let model = PrivacyPaneModel(facts: facts, security: nil, securityActions: actions, encryptionRead: .read(overview)) { _ in }
        let rows: (SettingsModel) -> SettingsPaneBody = { settings in SettingsPaneBody.privacy(model, settings: settings, chooser: NoFiles()) }
        actions.begin(.setUpRecovery(.randomKey))
        await actions.settled()
        let shown = SettingsPressWindow(account: Self.account, pane: .privacyAndSecurity, rows: rows)
        let keyBefore = Self.showsRecoveryKey(in: shown.window)

        // Act
        let pressedWithKey = shown.press(PrivacyCopy.backUpKeys)
        await actions.settled()
        shown.close()
        let stateAfterPress = actions.state
        let afterPress = SettingsPressWindow(account: Self.account, pane: .privacyAndSecurity, rows: rows)
        let keyAfterPress = Self.showsRecoveryKey(in: afterPress.window)
        let pressedLater = afterPress.press(SecurityCopy.later)
        afterPress.close()
        let afterLater = SettingsPressWindow(account: Self.account, pane: .privacyAndSecurity, rows: rows)
        let keyAfterLater = Self.showsRecoveryKey(in: afterLater.window)
        _ = afterLater.press(PrivacyCopy.backUpKeys)
        await actions.settled()
        let stateAfterLater = actions.state
        afterLater.close()

        // Assert
        #expect(keyBefore, "the window shows \(shown.labels())")
        #expect(keyAfterPress, "the key was wiped by the press (pressed: \(pressedWithKey))")
        guard case .finished(.setUpRecovery, .completed(.recoveryKeyCreated)) = stateAfterPress else {
            Issue.record("the press replaced the shown key: \(stateAfterPress)")
            return
        }
        #expect(gateway.actions == [.setUpRecovery(.randomKey)])
        #expect(pressedLater, "the window shows \(afterPress.labels())")
        #expect(!keyAfterLater)
        #expect(stateAfterLater == .confirming(.disableBackup))
    }

    /// Checks the key text drawn on the native card inside the hosted pane.
    private static func showsRecoveryKey(in window: NSWindow) -> Bool {
        guard let root = window.contentView else { return false }
        let expected = RecoveryKeyCardMetrics.display(KeyMakingGateway.key)
        var pending = [root]
        while let view = pending.popLast() {
            guard !view.isHiddenOrHasHiddenAncestor else { continue }
            if let card = view as? RecoveryKeyCardView, card.label.stringValue == expected {
                return true
            }
            pending.append(contentsOf: view.subviews)
        }
        return false
    }

    /// The account.
    static let account = SettingsAccount(
        key: try! AccountKey("0123456789abcdef0123456789abcdef"), userId: try! UserId("@noor:example.org"), displayName: UserText("Noor"), access: .member)
}

/// A gateway whose Set Up Recovery makes a recovery key and whose other actions succeed, recording each action.
final class KeyMakingGateway: SecurityOperating, Sendable {
    /// The key it makes, as the strip shows it.
    static let key = "EsTc aaaa bbbb cccc dddd eeee ffff gggg hhhh iiii jjjj kkkk llll"
    /// The actions asked for, in order.
    private let log = Mutex<[SecurityAction]>([])

    /// The actions asked for so far.
    var actions: [SecurityAction] {
        log.withLock { $0 }
    }

    /// Records and answers.
    func perform(_ action: SecurityAction, consent: DestructiveConsent?, responder: any UIAResponder) async -> SecurityResult {
        log.withLock { $0.append(action) }
        if case .setUpRecovery = action {
            return .completed(.recoveryKeyCreated(RecoveryKeyText(Self.key)))
        }
        return .completed(.done)
    }
}
