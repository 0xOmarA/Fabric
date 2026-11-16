import AppKit
import FabricAccount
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
struct PrivacyPanePressTests {
    /// A recovery key "shown only now" in the encryption card's strip stays until Done (third audit SE2): pressing Back
    /// up message keys right under it starts nothing and leaves the key on screen; after Done the same press asks to
    /// turn backup off.
    @Test func aShownRecoveryKeySurvivesAPressOfTheCardUntilDone() async throws {
        // Arrange
        DrawnTextReader.enable()
        let gateway = KeyMakingGateway()
        let actions = SecurityActionModel(account: Self.account.key, gateway: gateway, stages: UIAStageModel(), time: ManualTimeSource().timeSource)
        let facts = PrivacyFacts(account: Self.account, server: "example.org", allowInvitations: nil, blocked: nil, sharingPolicy: nil)
        let overview = SecurityOverview(identity: .verified, recovery: .loaded(.configured), keyStorage: .consistent, flows: [], serverBackup: .present)
        let model = PrivacyPaneModel(facts: facts, security: nil, securityActions: actions, encryptionRead: .read(overview)) { _ in }
        let rows: (SettingsModel) -> AnyView = { settings in SettingsPaneViews.privacy(model, settings: settings, chooser: NoFiles()) }
        actions.begin(.setUpRecovery(.randomKey))
        await actions.settled()
        // Each window is built over the models as they stand, so what it shows is their state (hosted SwiftUI updates on a
        // run-loop turn the test never takes).
        let shown = SettingsPressWindow(account: Self.account, pane: .privacyAndSecurity, rows: rows)
        let keyBefore = shown.shows(KeyMakingGateway.key)

        // Act
        let pressedWithKey = shown.press(PrivacyCopy.backUpKeys)
        await actions.settled()
        shown.close()
        let stateAfterPress = actions.state
        let afterPress = SettingsPressWindow(account: Self.account, pane: .privacyAndSecurity, rows: rows)
        let keyAfterPress = afterPress.shows(KeyMakingGateway.key)
        let pressedDone = afterPress.press(SecurityCopy.done)
        afterPress.close()
        let afterDone = SettingsPressWindow(account: Self.account, pane: .privacyAndSecurity, rows: rows)
        let keyAfterDone = afterDone.shows(KeyMakingGateway.key)
        // A checkbox row's press reports false though its action ran; the model's state is the oracle.
        _ = afterDone.press(PrivacyCopy.backUpKeys)
        await actions.settled()
        let stateAfterDone = actions.state
        afterDone.close()

        // Assert
        #expect(keyBefore, "the window shows \(shown.labels())")
        #expect(keyAfterPress, "the key was wiped by the press (pressed: \(pressedWithKey))")
        guard case .finished(.setUpRecovery, .completed(.recoveryKeyCreated)) = stateAfterPress else {
            Issue.record("the press replaced the shown key: \(stateAfterPress)")
            return
        }
        #expect(gateway.actions == [.setUpRecovery(.randomKey)])
        #expect(pressedDone)
        #expect(!keyAfterDone)
        #expect(stateAfterDone == .confirming(.disableBackup))
    }

    /// The account.
    static let account = SettingsAccount(
        key: try! AccountKey("0123456789abcdef0123456789abcdef"), userId: try! UserId("@noor:example.org"), displayName: UserText("Noor"), access: .member)
}

/// The Settings window as the app lays it out, in a borderless window that is never shown, showing one pane.
@MainActor
final class SettingsPressWindow {
    /// The window.
    let window: NSWindow
    /// Its content.
    private let modal: SettingsModalController

    /// A window on `pane` of `account`, its rows from `rows`.
    init(account: SettingsAccount, pane: SettingsPane, rows: @escaping (SettingsModel) -> AnyView) {
        let settings = SettingsModel()
        settings.showAccounts([account])
        settings.select(pane)
        let content = SettingsColumnContent { _ in rows(settings) }
        let columns = SettingsColumnsController(model: settings, content: content, addAccount: {})
        modal = SettingsModalController(columns: columns) {}
        let size = NSSize(width: SettingsColumnMetrics.windowWidth, height: SettingsColumnMetrics.windowHeight)
        window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentViewController = modal
        window.setContentSize(size)
        layout()
    }

    /// Lays the window out again after a change of its models.
    func layout() {
        WindowRenderer.settle(window, modal.view)
    }

    /// The first element labelled `label`, in tree order.
    func element(labelled label: String) -> AnyObject? {
        AgentsPanePressTests.element(labelled: label, in: window)
    }

    /// The labels and values of every element VoiceOver reaches in the window, in tree order (a failure's evidence).
    func labels() -> [String] {
        guard let root = window.contentView else {
            return []
        }
        var pending: [AnyObject] = AgentsPanePressTests.hosts(under: root).flatMap { ($0.accessibilityChildren() ?? []).map { $0 as AnyObject } }
        var found: [String] = []
        var visited = 0
        while !pending.isEmpty, visited < AgentsPanePressTests.elementLimit {
            let node = pending.removeFirst()
            visited += 1
            if let label = node.accessibilityLabel?() ?? nil, !label.isEmpty {
                found.append(label)
            }
            if let value = (node as? any NSAccessibilityProtocol)?.accessibilityValue() as? String, !value.isEmpty {
                found.append("value: " + value)
            }
            pending.insert(contentsOf: ((node.accessibilityChildren?() ?? nil) ?? []).map { $0 as AnyObject }, at: 0)
        }
        return found
    }

    /// Whether an element of the window is labelled `text` or holds it as its value.
    func shows(_ text: String) -> Bool {
        let found = labels()
        return found.contains(text) || found.contains("value: " + text)
    }

    /// Presses the first element labelled `label` as VoiceOver does; whether it took the press.
    func press(_ label: String) -> Bool {
        AgentsPanePressTests.press(element(labelled: label))
    }

    /// Closes the window.
    func close() {
        window.close()
    }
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

/// A file chooser that chooses nothing.
struct NoFiles: FileChoosing {
    /// Nothing.
    func chooseExportDestination(suggestedName: String, on window: NSWindow?, chosen: @escaping @MainActor (URL?) -> Void) {
        chosen(nil)
    }

    /// Nothing.
    func chooseImportSource(on window: NSWindow?, chosen: @escaping @MainActor (URL?) -> Void) {
        chosen(nil)
    }

    /// Nothing.
    func choosePicture(on window: NSWindow?, chosen: @escaping @MainActor (URL?) -> Void) {
        chosen(nil)
    }
}
