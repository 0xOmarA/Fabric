package import AppKit
internal import FabricAPI
package import FabricCore
internal import FabricE2EE
internal import FabricPresentation
package import FabricUI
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

    /// The account the pages are for.
    package var account: AccountKey {
        session.surface.key
    }
    /// The pages, once shown.
    package private(set) var controller: FirstRunController?
    /// The sheet window that holds the pages.
    private var sheet: NSWindow?
    /// The sheet the pages show in, while they show (tests: it and the pages are let go once first run ends, with any
    /// text field's undo stack and accessibility value in them).
    package var shownSheet: NSWindow? {
        sheet
    }
    /// The window the sheet is on.
    private weak var parent: NSWindow?
    /// The pages' registration with the account's scope, which closes them when the account leaves.
    private var presentation: AccountPresentation?
    /// The security action this first run started and waits for.
    private var waiting: SecurityAction?
    /// Whether `start` ran.
    private var started = false
    /// Whether the user skipped Verify This Mac while its request was being sent: the request is withdrawn once it exists.
    private var skippedAsking = false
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
        let (identity, recovery, readiness, state) = withObservationTracking {
            () -> (OwnIdentityState, SecretStorageState, SecretStorageReadiness, SecurityActionState) in
            switch security.content {
            case .loaded(let overview), .failedKeeping(let overview, _): (overview.identity, overview.recovery, overview.recoveryReadiness, actions.state)
            case .loading, .failed: (.loading, .notLoaded, .waitingForIdentity, actions.state)
            }
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.tasks.onNextTurn { [weak self] in
                    self?.follow()
                }
            }
        }
        if controller == nil {
            present(identity: identity, recovery: recovery, readiness: readiness)
        }
        guard let controller else {
            return
        }
        if identity == .verified {
            controller.thisMacVerified()
        }
        // Set Up Recovery waits until this Mac's identity is published (`SecurityGateway`); while there is none yet, the
        // page names that wait.
        if case .running(.setUpRecovery) = state {
            controller.setUpWaitsForKeys(identity == .noIdentity || identity == .loading)
        } else {
            controller.setUpWaitsForKeys(false)
        }
        finish(state, on: controller)
    }

    /// Shows the pages once the overview says whether this Mac is verified and whether recovery exists.
    private func present(identity: OwnIdentityState, recovery: SecretStorageState, readiness: SecretStorageReadiness) {
        guard case .loaded(let setup) = recovery, let window else {
            return
        }
        let guest = session.capabilities.current.tokenAccess != .member
        // Verify This Mac only where one of its ways can work: another device that can verify this one, or recovery to
        // enter. Without either (a new account while this Mac is still publishing its own identity, or an account whose
        // devices all signed out) the page could do nothing, and the foot's reminder leads to This Mac's row instead.
        let unverified: Bool
        let canAsk: Bool
        switch identity {
        case .loading: return
        case .thisDeviceUnverified(let options):
            unverified = !options.verifiers.isEmpty || setup == .configured
            canAsk = !options.verifiers.isEmpty
        case .identityChanged:
            unverified = setup == .configured
            canAsk = true
        case .verified, .noIdentity:
            unverified = false
            canAsk = false
        }
        // Set Up Recovery writes with the identity's keys. Where another device published the identity and this Mac does
        // not hold it, it can only fail until this Mac is verified: Keep Your Messages Safe then comes only after Verify
        // This Mac, which the plan already skips with it.
        let plan = FirstRunPlan(
            user: session.surface.account.userId.rawValue, hasIdentityWithOtherDevices: unverified, hasRecovery: setup == .configured, isGuest: guest,
            canAskAnotherDevice: canAsk, canSetUpRecovery: unverified || readiness != .identityNotHeld)
        let made = FirstRunController(plan: plan, appIcon: NSApplication.shared.applicationIconImage, options: window.parts.displayOptions)
        made.handler = self
        let holder = SheetWindow(contentViewController: made)
        // A sheet on the account's window, registered with its scope: it ends with the account (a sign-out, a removal)
        // as the account's other sheets do, and is laid out off screen where the window is.
        guard let presentation = session.ui.attach(holder, to: window.window, as: .firstRun, ended: { [weak self] in self?.close() }) else {
            ended = true
            return
        }
        controller = made
        sheet = holder
        parent = window.window
        self.presentation = presentation
    }

    /// Hands the end of the action this first run waits for to its page.
    private func finish(_ state: SecurityActionState, on controller: FirstRunController) {
        guard let waiting, case .finished(let action, let result) = state, action == waiting else {
            return
        }
        self.waiting = nil
        let actions = session.settings.securityActions
        switch (action, result) {
        case (.setUpRecovery, .completed(.recoveryKeyCreated(.some))):
            // The key in words as the encryption card's strip shows it, read once from the finished action.
            if case .finished(_, _, let key?, _) = EncryptionStatus(state) {
                controller.recoveryKeyMade(key)
            } else {
                controller.recoveryKeyFailed(SecurityCopy.result(.failed(.internalFault)))
            }
        case (.setUpRecovery, _):
            Log.ui.notice("first run could not make the recovery key")
            controller.recoveryKeyFailed(SecurityCopy.result(result))
        case (.enterRecovery, .completed(.backupKeyAccepted)):
            controller.backupKeyAccepted(SecurityCopy.result(result))
        case (.confirmRecoveryKeySaved, _) where !result.succeeded:
            // The key stays kept, so the reminders go on and offer it again.
            Log.ui.notice("first run could not record that the recovery key was saved: \(cases: result)")
        case (.enterRecovery, _) where !result.succeeded:
            controller.recoveryRefused(SecurityCopy.result(result))
        case (.startVerification, _) where !result.succeeded:
            controller.verificationRefused(SecurityCopy.result(result))
        case (.startVerification, .completed(.verificationStarted(let flow))) where skippedAsking:
            skippedAsking = false
            session.verifications.withdraw(flow)
        case (.startVerification, _):
            controller.verificationHandedOver()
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

    /// Puts the key on the window's pasteboard as a secret (`SecretCopies`): marked so clipboard managers neither show
    /// nor keep it, and taken off after its time or when Fabric quits, unless something else was copied.
    package func copy(_ key: String) {
        window?.copySecret(key)
    }

    /// Writes the key to a file the user chooses, in a save panel on first run's own sheet (on the window the sheet is
    /// on, it would wait behind first run and show only once it ended). The page says it was saved only once the file
    /// holds the key on disk (`RecoveryKeyFile`), and says a failure; the key stays on the page either way.
    package func save(_ key: String) {
        guard let window else {
            return
        }
        window.parts.chooser.chooseExportDestination(suggestedName: "Fabric Recovery Key.txt", on: sheet ?? window.window) { [weak self] url in
            guard let url else {
                self?.controller?.recoveryKeySaveEnded(.cancelled)
                return
            }
            do throws(RecoveryKeyFileFailure) {
                try RecoveryKeyFile.write(key, to: url)
                self?.controller?.recoveryKeySaveEnded(.saved(url.lastPathComponent))
            } catch {
                Log.ui.error("the recovery key file could not be saved: \(cases: error)")
                self?.controller?.recoveryKeySaveEnded(.failed(url.lastPathComponent))
            }
        }
    }

    /// The person typed the key's last group and pressed Continue: this Mac forgets the key it kept.
    package func recoveryKeySaved(_ key: String) {
        begin(.confirmRecoveryKeySaved(RecoveryKeyText(key)))
    }

    /// Asks for the notification permission.
    package func turnOnNotifications() {
        session.health.actions.perform(.requestNotificationPermission)
    }

    /// Skip while the request was being sent: it is withdrawn once the start ends with its flow.
    package func skippedWhileAsking() {
        skippedAsking = true
    }

    /// Opens Login Items.
    package func allowBackgroundItem() {
        session.health.actions.perform(.openLoginItems)
    }

    /// Done: the pages close.
    package func finished() {
        close()
    }

    /// Closes the pages, once: Done, or the account left.
    private func close() {
        guard !ended else {
            return
        }
        ended = true
        let shown = presentation
        presentation = nil
        shown?.end()
        // The scope only forgets a presentation that ends by itself; the sheet shown on the window ends here.
        if let sheet, let parent, parent.attachedSheet === sheet || parent.sheets.contains(where: { $0 === sheet }) {
            parent.endSheet(sheet, returnCode: .cancel)
        }
        sheet = nil
        // The pages and whatever secret they held go with the sheet, and the window lets first run go.
        controller?.forgetSecrets()
        controller = nil
        if let window, window.firstRun === self {
            window.firstRun = nil
        }
    }

    /// What was typed, read as Settings reads it: a recovery key when it looks like one, otherwise a passphrase.
    private static func entry(_ text: String) -> RecoveryEntry {
        let compact = text.filter { !$0.isWhitespace }
        let looksLikeKey = compact.count >= 48 && compact.allSatisfy { $0.isLetter || $0.isNumber }
        return looksLikeKey ? .recoveryKey(RecoveryKeyText(text)) : .passphrase(Passphrase(text))
    }
}
