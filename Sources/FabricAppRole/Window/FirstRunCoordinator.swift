internal import AppKit
internal import FabricAPI
internal import FabricCore
internal import FabricE2EE
internal import FabricPresentation
package import FabricUI
internal import Observation
internal import os

/// First run after a sign-in on this Mac (DESIGN 3.23; `end_to_end_encryption.md`: clients "SHOULD encourage users to
/// cross-sign their devices ... when logging in a new device" and "SHOULD encourage users to set up their Secret
/// Storage"): once the account's security overview says where it stands, the window shows the pages that apply as a
/// sheet. An account that has an identity gets Verify This Mac (another device, or its recovery key); one without
/// recovery gets Keep Your Messages Safe, whose Set Up Recovery makes the recovery key and shows it; every account gets Get
/// Notified and Done. Each button runs the account's own security action, the one Settings › Privacy & Security runs,
/// so a key entered here cross-signs this Mac, takes the backup key from secret storage and restores history exactly as
/// it does there. The recovery key passes through here only to the page, the pasteboard and the file the user chooses,
/// and never reaches a log.
///
/// ```swift
/// window.firstRun = FirstRunCoordinator(window: window, session: session)
/// window.firstRun?.start()
/// ```
@MainActor
package final class FirstRunCoordinator: FirstRunHandling {
    /// The window that shows the pages.
    private weak var window: MainWindowController?
    /// The account just signed in.
    private let session: AccountSession
    /// The pages, once shown.
    package private(set) var controller: FirstRunController?
    /// The window's controller the pages are a sheet of.
    private weak var host: NSViewController?
    /// The security action this first run started and waits for.
    private var waiting: SecurityAction?
    /// Whether `start` ran.
    private var started = false
    /// Whether first run ended.
    package private(set) var ended = false
    /// The next turn's re-read.
    private let tasks = ModelTasks()

    /// First run of `session`'s account in `window`.
    package init(window: MainWindowController, session: AccountSession) {
        self.window = window
        self.session = session
    }

    /// Waits for the account's security overview, then shows the pages.
    package func start() {
        guard !started else {
            return
        }
        started = true
        follow()
    }

    /// Follows the overview and the running action until first run ends.
    private func follow() {
        guard !ended else {
            return
        }
        let security = session.settings.security
        let actions = session.settings.securityActions
        let (identity, recovery, state) = withObservationTracking {
            () -> (OwnIdentityState, SecretStorageState, SecurityActionState) in
            switch security.content {
            case .loaded(let overview), .failedKeeping(let overview, _): (overview.identity, overview.recovery, actions.state)
            case .loading, .failed: (.loading, .notLoaded, actions.state)
            }
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.tasks.onNextTurn { [weak self] in
                    self?.follow()
                }
            }
        }
        if controller == nil {
            present(identity: identity, recovery: recovery)
        }
        guard let controller else {
            return
        }
        if identity == .verified {
            controller.thisMacVerified()
        }
        finish(state, on: controller)
    }

    /// Shows the pages once the overview says whether this Mac is verified and whether recovery exists.
    private func present(identity: OwnIdentityState, recovery: SecretStorageState) {
        guard case .loaded(let setup) = recovery, let window, let host = window.window?.contentViewController else {
            return
        }
        let guest = session.capabilities.current.tokenAccess != .member
        let unverified: Bool
        switch identity {
        case .loading: return
        case .thisDeviceUnverified, .identityChanged: unverified = true
        case .verified, .noIdentity: unverified = false
        }
        let plan = FirstRunPlan(
            user: session.surface.account.userId.rawValue, hasIdentityWithOtherDevices: unverified, hasRecovery: setup == .configured, isGuest: guest)
        let made = FirstRunController(plan: plan, appIcon: NSApplication.shared.applicationIconImage, options: window.parts.displayOptions)
        made.handler = self
        controller = made
        self.host = host
        host.presentAsSheet(made)
    }

    /// Hands the end of the action this first run waits for to its page.
    private func finish(_ state: SecurityActionState, on controller: FirstRunController) {
        guard let waiting, case .finished(let action, let result) = state, action == waiting else {
            return
        }
        self.waiting = nil
        let actions = session.settings.securityActions
        switch (action, result) {
        case (.setUpRecovery, .completed(.recoveryKeyCreated(let key?))):
            controller.recoveryKeyMade(key.revealForRecovery())
        case (.setUpRecovery, _):
            Log.ui.notice("first run could not make the recovery key")
            controller.recoveryKeyFailed()
        case (.enterRecovery, _) where !result.succeeded:
            controller.recoveryRefused(SecurityCopy.result(result))
        case (.startVerification, _) where !result.succeeded:
            controller.verificationRefused(SecurityCopy.result(result))
        default:
            break
        }
        actions.dismiss()
    }

    /// Starts `action` and waits for its end.
    private func begin(_ action: SecurityAction) {
        waiting = action
        session.settings.securityActions.begin(action)
    }

    // MARK: FirstRunHandling

    /// Asks the account's other devices; the Verify window opens with the flow.
    package func verifyWithAnotherDevice() {
        begin(.startVerification(.ownDevices))
    }

    /// Verifies this Mac with the typed recovery key or passphrase.
    package func enterRecovery(_ typed: String) {
        begin(.enterRecovery(Self.entry(typed)))
    }

    /// Makes the account's recovery key.
    package func makeRecoveryKey() {
        begin(.setUpRecovery(.randomKey))
    }

    /// Puts the key on the pasteboard.
    package func copy(_ key: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(key, forType: .string)
    }

    /// Writes the key to a file the user chooses.
    package func save(_ key: String) {
        guard let window else {
            return
        }
        window.parts.chooser.chooseExportDestination(suggestedName: "Fabric Recovery Key.txt", on: window.window) { url in
            guard let url else {
                return
            }
            do {
                try Data((key + "\n").utf8).write(to: url, options: [.atomic, .completeFileProtection])
            } catch {
                Log.ui.error("the recovery key file could not be written: \(String(describing: type(of: error)), privacy: .public)")
            }
        }
    }

    /// Asks for the notification permission.
    package func turnOnNotifications() {
        session.health.actions.perform(.requestNotificationPermission)
    }

    /// Opens Login Items.
    package func allowBackgroundItem() {
        session.health.actions.perform(.openLoginItems)
    }

    /// Closes the pages.
    package func finished() {
        ended = true
        if let controller {
            host?.dismiss(controller)
        }
    }

    /// What was typed, read as Settings reads it: a recovery key when it looks like one, otherwise a passphrase.
    private static func entry(_ text: String) -> RecoveryEntry {
        let compact = text.filter { !$0.isWhitespace }
        let looksLikeKey = compact.count >= 48 && compact.allSatisfy { $0.isLetter || $0.isNumber }
        return looksLikeKey ? .recoveryKey(RecoveryKeyText(text)) : .passphrase(Passphrase(text))
    }
}
