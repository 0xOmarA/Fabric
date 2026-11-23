package import AppKit
internal import FabricAPI
package import FabricCore
internal import FabricE2EE
internal import FabricNotify
package import FabricPresentation
internal import FabricSync
package import FabricUI
internal import os

/// First run after a sign-in on this Mac (DESIGN 3.23; `end_to_end_encryption.md`: clients "SHOULD encourage users to
/// cross-sign their devices ... when logging in a new device" and "SHOULD encourage users to set up their Secret
/// Storage"): when the account's security overview is ready, the window shows the applicable steps in the existing
/// sign-in surface, or in a sheet after Add Account. An account with an identity gets Verify This Mac, using another
/// device or its recovery key. An account without recovery gets Keep Your Messages Safe to create and show its key.
/// Every account gets Get Notified and Done. Each button runs the account's own security action, the one Settings › Privacy & Security runs,
/// so a key entered here cross-signs this Mac, takes the backup key from secret storage and restores history exactly as
/// it does there. The recovery key passes through here only to the page, the pasteboard and the file the user chooses,
/// and never reaches a log.
///
/// When the first security read fails, the independent steps remain available and the notification page offers Retry.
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
    /// The same cover that held step one of an accountless sign-in.
    private weak var inline: SignInContainer?

    /// An overview bound to the same account by an offscreen composition, when supplied.
    private let securityModel: SecurityModel?
    /// The supplied action model, or the account's usual actions.
    private let actionModel: SecurityActionModel?

    /// The account's live overview.
    private var security: SecurityModel { securityModel ?? session.settings.security }
    /// The account's security action model, shared with Settings in the app.
    private var actions: SecurityActionModel { actionModel ?? session.settings.securityActions }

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
    /// The overview's completed-read count when this first run asked for a retry.
    private var securityRetryRead: Int?
    /// Whether a skeleton without security documents already prompted a fresh local read.
    private var recheckedAfterFirstSync = false
    /// Whether first run ended.
    package private(set) var ended = false
    /// The next turn's re-read.
    private let tasks = ModelTasks()

    /// First run of `session`'s account in `window`.
    package init(
        window: MainWindowController, session: AccountSession, inline: SignInContainer? = nil,
        securityModel: SecurityModel? = nil, actionModel: SecurityActionModel? = nil
    ) {
        self.window = window
        self.session = session
        self.inline = inline
        self.securityModel = securityModel
        self.actionModel = actionModel
    }

    /// Follows the account's security overview and presents the available pages.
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
        let (content, state, freshness) = withObservationTracking {
            (security.content, actions.state, session.listModel.freshness)
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.tasks.onNextTurn { [weak self] in
                    self?.follow()
                }
            }
        }
        let overview: SecurityOverview?
        let failed: Bool
        switch content {
        case .loaded(let current):
            overview = current
            failed = false
        case .failedKeeping(let current, _):
            overview = current
            failed = true
        case .loading:
            overview = nil
            failed = false
        case .failed:
            overview = nil
            failed = true
        }
        let guest = session.capabilities.current.tokenAccess != .member
        if !guest, !recheckedAfterFirstSync, freshness == .live, case .notLoaded? = overview?.recovery {
            recheckedAfterFirstSync = true
            security.reread()
        }
        let plan = overview.flatMap { self.plan(for: $0, guest: guest) }
        if controller == nil {
            if let plan {
                present(plan)
            } else if guest {
                present(independentPlan(guest: true))
            } else if failed {
                present(independentPlan(guest: false), securityReadFailed: true)
            }
        }
        guard let controller else {
            return
        }
        if let plan {
            securityRetryRead = nil
            controller.securityOverviewResolved(plan)
        } else if let retry = securityRetryRead, security.statistics.applications > retry {
            securityRetryRead = nil
            controller.securityOverviewFailed()
        }
        let identity = overview?.identity ?? .loading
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

    /// The steps the account can use when the overview cannot confirm its security capabilities.
    private func independentPlan(guest: Bool) -> FirstRunPlan {
        FirstRunPlan(
            user: session.surface.account.userId.rawValue, hasIdentityWithOtherDevices: false,
            hasRecovery: false, isGuest: guest, canSetUpRecovery: false)
    }

    /// Limits the plan to security choices confirmed by the account's current overview.
    private func plan(for overview: SecurityOverview, guest: Bool) -> FirstRunPlan? {
        guard case .loaded(let setup) = overview.recovery else {
            return nil
        }
        // Verify This Mac only where one of its ways can work: another device that can verify this one, or recovery to
        // enter. Without either (a new account while this Mac is still publishing its own identity, or an account whose
        // devices all signed out) the page could do nothing, and the foot's reminder leads to This Mac's row instead.
        let unverified: Bool
        let canAsk: Bool
        switch overview.identity {
        case .loading: return nil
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
        return FirstRunPlan(
            user: session.surface.account.userId.rawValue, hasIdentityWithOtherDevices: unverified, hasRecovery: setup == .configured, isGuest: guest,
            canAskAnotherDevice: canAsk, canSetUpRecovery: unverified || overview.recoveryReadiness != .identityNotHeld)
    }

    /// Shows the available steps in the account's first-run host.
    private func present(_ plan: FirstRunPlan, securityReadFailed: Bool = false) {
        guard let window else {
            return
        }
        let made = FirstRunController(plan: plan, appIcon: NSApplication.shared.applicationIconImage, options: window.parts.displayOptions)
        made.handler = self
        if securityReadFailed {
            made.securityOverviewFailed()
        }
        if let inline {
            guard window.signInPage === inline,
                let presentation = session.ui.own(.firstRun, close: { [weak self] in self?.close() })
            else {
                close()
                return
            }
            controller = made
            self.presentation = presentation
            inline.show(made, back: nil, advances: true, motion: window.parts.displayOptions.options.motion)
            return
        }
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
        case (.confirmRecoveryKeySaved, _):
            if result.succeeded {
                controller.recoveryKeyConfirmationSucceeded()
            } else {
                controller.recoveryKeyConfirmationRefused(SecurityCopy.result(result))
            }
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
        actions.begin(action)
    }

    // MARK: FirstRunHandling

    /// Asks the account's existing overview query to read again.
    package func retrySecurityOverview() {
        securityRetryRead = security.statistics.applications
        security.reread()
    }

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
        switch actions.state {
        case .confirming, .running:
            controller?.recoveryKeyConfirmationRefused(SetupCopy.securityActionInProgress)
        case .idle, .finished:
            begin(.confirmRecoveryKeySaved(RecoveryKeyText(key)))
        }
    }

    /// Asks for the notification permission.
    package func turnOnNotifications() {
        guard let actions = session.health.actions as? WindowBannerActions else {
            controller?.notificationPermissionAnswered(.unavailable)
            return
        }
        session.ui.spawn { [weak self] _ in
            let answer: FirstRunNotificationDecision = switch await actions.answerFirstRunNotificationPermission() {
            case .granted: .allowed
            case .notGranted: .declined
            case .failed, .abandoned: .unavailable
            }
            self?.controller?.notificationPermissionAnswered(answer)
        }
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
        if let inline {
            inline.removeForm()
            window?.finishFirstRun(in: inline)
        }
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
