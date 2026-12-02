package import AppKit
internal import FabricComponents
internal import FabricStrings

/// What first run asks of the app that shows it: the account's security actions, the notification permission and the
/// background item, and the end of first run.
@MainActor
package protocol FirstRunHandling: AnyObject {
    /// Use Another Device: ask the account's other devices to verify this Mac (the Verify window opens).
    func verifyWithAnotherDevice()
    /// Skip on Verify This Mac while Use Another Device's request is still being sent: the request is withdrawn at the
    /// other devices once it exists, and its sheet never stays.
    func skippedWhileAsking()
    /// Retries the account's initial security overview.
    func retrySecurityOverview()
    /// The recovery key page's Continue: verify this Mac with `typed`, a recovery key or a passphrase.
    func enterRecovery(_ typed: String)
    /// Keep Your Messages Safe opened: make the account's recovery key.
    func makeRecoveryKey()
    /// Copy: put `key` on the pasteboard.
    func copy(_ key: String)
    /// Save to File…: write `key` to a file the user chooses; the page hears how it ended (`recoveryKeySaveEnded`).
    func save(_ key: String)
    /// Keep Your Messages Safe's Continue, once the last group of `key` was typed: the person saved it, so this Mac
    /// forgets the key it kept and the reminders stop.
    func recoveryKeySaved(_ key: String)
    /// Get Notified's Turn On.
    func turnOnNotifications()
    /// The Login Items half's Continue.
    func allowBackgroundItem()
    /// Done.
    func finished()
}

/// First run after a sign-in (DESIGN 3.23): the pages `FirstRunPlan` gives the account, one after another, each button
/// doing what it says. Verify This Mac asks another device (the Verify window shows the emoji, and the QR code where
/// both sides offer it) or opens the recovery key page; the page moves on by itself once this Mac is verified, however
/// it was. Keep Your Messages Safe offers Set Up Recovery, which makes the recovery key and shows it once. Every page can be skipped;
/// the window's foot keeps reminding an unverified Mac or an account without recovery (`HealthBanner`).
///
/// The recovery key is held only while its page shows and is never logged. A key that arrives after the page was left,
/// or that the person leaves with Later, is not lost: the store keeps it sealed until the person confirms they saved it
/// (`IdentityOperations.keptRecoveryKey`), and the reminders offer it again until then.
@MainActor
package final class FirstRunController: NSViewController {
    /// Where a page stands within its step.
    package enum Stage: Equatable {
        /// The page as it first shows.
        case page
        /// Keep Your Messages Safe before the user asked for the key.
        case offeringKey
        /// Verify This Mac, waiting for the other device.
        case waitingForOtherDevice
        /// The recovery key page.
        case enteringKey
        /// The recovery key page while the key is checked.
        case checkingKey
        /// Keep Your Messages Safe while the key is made.
        case makingKey
        /// Keep Your Messages Safe when the key could not be made.
        case keyFailed
        /// macOS is waiting for the person's notification permission answer.
        case requestingNotifications
        /// The saved-key confirmation is being recorded.
        case confirmingSavedKey
    }

    /// The page view.
    package let pageView: SetupPageView
    /// The account's pages.
    package private(set) var plan: FirstRunPlan
    /// The page shown.
    package private(set) var step: FirstRunStep
    /// Where it stands.
    package private(set) var stage = Stage.page
    /// What the app carries out.
    package weak var handler: (any FirstRunHandling)?
    /// The progress kicker leaves out recovery when skipping verification bypasses it.
    private var bypassedRecovery = false
    /// The typed fields.
    private var values: [SetupFieldID: String] = [:]
    /// The recovery key Keep Your Messages Safe shows, once made.
    private var recoveryKey = ""
    /// The refusal under the recovery key field, after a key that did not verify this Mac.
    private var refusal: String?
    /// What Verify This Mac says after the key entered was the key backup's own key: accepted, history restoring, this
    /// Mac still not verified.
    private var accepted: String?
    /// Why Set Up Recovery failed, as the security action said it.
    private var failure: String?
    /// How the last Save to File… ended, said under the key until the next one: saved (written, flushed to disk and read
    /// back equal) or not.
    private var saveNotice: SetupNotice?
    /// The latest application-visible notification permission answer.
    private var notificationAnswer: FirstRunNotificationDecision?
    /// Why the last recording of the saved-key confirmation did not finish.
    private var confirmationRefusal: String?
    /// Security and notification permission each keep their own heading and status.
    private func securityReadParts(_ notice: SetupNotice) -> [SetupPart] {
        [.line(SetupLine("Security setup", alignment: .leading)), .notice(notice)]
    }

    /// The first security read's local notice, displayed on independent pages while the read has failed.
    private var securityReadNotice: SetupNotice?
    /// One explicit retry is waiting for the overview model's next answer.
    private var retriesSecurityRead = false
    /// Whether Set Up Recovery waits for this Mac's encryption keys, which the making-key page then names.
    package private(set) var waitsForKeys = false

    /// First run of `plan`, from its first page.
    package init(plan: FirstRunPlan, appIcon: NSImage?, options: DisplayOptionsSource) {
        self.plan = plan
        step = plan.steps.first ?? .done
        stage = step == .keepSafe ? .offeringKey : .page
        pageView = SetupPageView(page: plan.page(step), appIcon: appIcon, options: options)
        super.init(nibName: nil, bundle: nil)
        pageView.onAction = { [weak self] action in
            self?.perform(action)
        }
        pageView.onEdit = { [weak self] field, text in
            self?.values[field] = text
            self?.redraw()
        }
        pageView.onRefused = { [weak self] field, refused in
            guard field == .recoveryKey else {
                return
            }
            self?.refuseEntry(refused)
        }
        redraw()
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The page view is the controller's view.
    override package func loadView() {
        SetupPageHost.install(pageView, in: self, size: SetupPageView.contentSize)
    }

    /// The page shown now.
    package var page: SetupPage {
        pageView.page
    }

    /// Carries out a button of the page.
    package func perform(_ action: SetupAction) {
        switch (step, action) {
        case (.verify, .verifyWithAnotherDevice):
            // One request at a time: a second press while the first is being asked for sends nothing.
            guard stage != .waitingForOtherDevice else {
                return
            }
            stage = .waitingForOtherDevice
            refusal = nil
            handler?.verifyWithAnotherDevice()
        case (.verify, .verifyWithRecoveryKey):
            stage = .enteringKey
            refusal = nil
            accepted = nil
        case (.verify, .back):
            stage = .page
        case (.verify, .submitRecoveryKey):
            let typed = (values[.recoveryKey] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !typed.isEmpty else {
                return
            }
            if let keys = ExportedKeysText(typed) {
                refuseEntry(.exportedKeys(keys))
                return
            }
            stage = .checkingKey
            refusal = nil
            handler?.enterRecovery(typed)
        case (.keepSafe, .makeRecoveryKey):
            stage = .makingKey
            handler?.makeRecoveryKey()
        case (.keepSafe, .copyRecoveryKey):
            handler?.copy(recoveryKey)
        case (.keepSafe, .saveRecoveryKey):
            handler?.save(recoveryKey)
        case (.keepSafe, .keyWasSaved):
            guard stage == .page, page.footer.trailing?.isEnabled == true, let handler else {
                return
            }
            stage = .confirmingSavedKey
            confirmationRefusal = nil
            handler.recoveryKeySaved(recoveryKey)
        case (.notify, .tryAgain):
            guard stage == .page, securityReadNotice != nil, !retriesSecurityRead, let handler else {
                return
            }
            retriesSecurityRead = true
            handler.retrySecurityOverview()
        case (.notify, .turnOnNotifications):
            guard stage == .page else {
                return
            }
            stage = .requestingNotifications
            notificationAnswer = nil
            handler?.turnOnNotifications()
        case (.loginItems, .allowBackgroundItem):
            handler?.allowBackgroundItem()
            advance()
        case (.done, .finish):
            handler?.finished()
        case (_, .skipStep):
            guard stage != .requestingNotifications else {
                return
            }
            if step == .verify, stage == .waitingForOtherDevice {
                handler?.skippedWhileAsking()
            }
            advance(skipping: step)
        default:
            return
        }
        redraw()
    }

    /// Lets the user continue with the independent steps or retry the security discovery where they are.
    package func securityOverviewFailed() {
        retriesSecurityRead = false
        securityReadNotice = .weather(
            SetupCopy.firstRunSecurityReadFailed, [SetupLink(SetupCopy.tryAgain, action: .tryAgain)])
        redraw()
    }

    /// A read resolved; only a retry on the original welcome step can put a security page next.
    package func securityOverviewResolved(_ resolved: FirstRunPlan) {
        guard securityReadNotice != nil else {
            return
        }
        if retriesSecurityRead, step == .notify, stage == .page, let first = resolved.steps.first, first != .notify {
            plan = resolved
            step = first
            stage = first == .keepSafe ? .offeringKey : .page
        }
        retriesSecurityRead = false
        securityReadNotice = nil
        redraw()
    }

    /// Keeps the notification page visible until the system action ends, then shows the separate background step.
    package func notificationPermissionAnswered(_ answer: FirstRunNotificationDecision) {
        guard step == .notify, stage == .requestingNotifications else {
            return
        }
        notificationAnswer = answer
        if answer == .unavailable {
            stage = .page
        } else {
            advance()
        }
        redraw()
    }

    /// This Mac is verified (by another device, by the recovery key, or elsewhere): Verify This Mac moves on.
    package func thisMacVerified() {
        guard step == .verify else {
            return
        }
        advance()
        redraw()
    }

    /// The request went out and its flow shows as the verification sheet in front of the page, which carries it from
    /// here: the page drops its waiting line and offers its buttons again for when the sheet closes without this Mac
    /// verified (cancelled, declined, timed out).
    package func verificationHandedOver() {
        guard step == .verify, stage == .waitingForOtherDevice else {
            return
        }
        stage = .page
        redraw()
    }

    /// No other device was asked (none can verify this one, or the request could not start): Verify This Mac says why,
    /// and Use Recovery Key stays.
    package func verificationRefused(_ sentence: String) {
        guard step == .verify, stage == .waitingForOtherDevice else {
            return
        }
        stage = .page
        refusal = sentence
        redraw()
    }

    /// The recovery key field refused an entry, or an exported keys file was entered: the page stays and says what it
    /// got (an exported keys file and where it goes, or a paste far longer than a key). Nothing is sent and the file's
    /// text is not kept.
    private func refuseEntry(_ refused: RefusedEntry) {
        guard step == .verify, stage == .enteringKey else {
            return
        }
        refusal = RecoveryEntryWords.refusal(refused)
        redraw()
    }

    /// The recovery key did not verify this Mac: the page asks again and says why.
    package func recoveryRefused(_ sentence: String) {
        guard step == .verify, stage == .checkingKey else {
            return
        }
        stage = .enteringKey
        refusal = sentence
        redraw()
    }

    /// Whether Set Up Recovery waits for this Mac's encryption keys: while it does, Keep Your Messages Safe says so instead
    /// of only looking busy.
    package func setUpWaitsForKeys(_ waiting: Bool) {
        guard waitsForKeys != waiting else {
            return
        }
        waitsForKeys = waiting
        if stage == .makingKey {
            redraw()
        }
    }

    /// The recovery key was made: Keep Your Messages Safe shows it.
    package func recoveryKeyMade(_ key: String) {
        guard step == .keepSafe else {
            return
        }
        recoveryKey = key
        stage = .page
        redraw()
    }

    /// The account recorded the confirmation; only now leave the page and clear its secrets.
    package func recoveryKeyConfirmationSucceeded() {
        guard step == .keepSafe, stage == .confirmingSavedKey else {
            return
        }
        advance()
        redraw()
    }

    /// Keeps the key and the user's confirmation available for an explicit retry.
    package func recoveryKeyConfirmationRefused(_ reason: String) {
        guard step == .keepSafe, stage == .confirmingSavedKey else {
            return
        }
        stage = .page
        confirmationRefusal = reason
        redraw()
    }

    /// Whether the controller still holds the recovery key's words (only while Keep Your Messages Safe shows them).
    package var holdsRecoveryKey: Bool {
        !recoveryKey.isEmpty
    }

    /// Drops the recovery key and cached editor values when their page is left.
    package func forgetSecrets() {
        recoveryKey = ""
        values = [:]
        pageView.apply([.recoveryKey: "", .lastGroup: ""])
    }

    /// Save to File… ended: Keep Your Messages Safe says the key was saved to the file only once it was written, flushed
    /// to disk and read back equal; a failure says so, and the key stays on the page either way. A cancelled panel says
    /// nothing.
    package func recoveryKeySaveEnded(_ outcome: RecoveryKeySave) {
        guard step == .keepSafe, !recoveryKey.isEmpty else {
            return
        }
        switch outcome {
        case .saved(let name): saveNotice = .done(SetupCopy.recoveryKeySaved(to: name))
        case .failed(let name): saveNotice = .refusal(SetupCopy.recoveryKeyNotSaved(to: name))
        case .cancelled: return
        }
        redraw()
    }

    /// The key entered on the recovery key page was the key backup's own key: it opened the backup, which now restores
    /// history, but it verifies nothing, so Verify This Mac shows again with `sentence` and its ways, never a spinner.
    package func backupKeyAccepted(_ sentence: String) {
        guard step == .verify, stage == .checkingKey else {
            return
        }
        stage = .page
        refusal = nil
        accepted = sentence
        redraw()
    }

    /// The recovery key could not be made: Keep Your Messages Safe says why (`reason`, the security action's sentence)
    /// and offers Try Again and Later.
    package func recoveryKeyFailed(_ reason: String? = nil) {
        guard step == .keepSafe else {
            return
        }
        stage = .keyFailed
        failure = reason
        redraw()
    }

    /// The next page after `step`; skipping Verify This Mac also skips Keep Your Messages Safe, whose key only a
    /// verified Mac can write.
    private func advance(skipping skipped: FirstRunStep? = nil) {
        let steps = plan.steps
        guard var index = steps.firstIndex(of: step) else {
            return
        }
        index += 1
        if skipped == .verify, index < steps.count, steps[index] == .keepSafe {
            bypassedRecovery = true
            index += 1
        }
        step = index < steps.count ? steps[index] : .done
        stage = .page
        forgetSecrets()
        refusal = nil
        accepted = nil
        failure = nil
        saveNotice = nil
        confirmationRefusal = nil
        if step == .keepSafe {
            stage = .offeringKey
        }
    }

    /// Shows the page of the current step and stage.
    private func redraw() {
        let page = currentPage()
        pageView.show(page)
        // The sheet's window takes this title, which names it for VoiceOver (`SheetWindow`).
        title = page.title
    }

    /// The page of the current step and stage.
    private func currentPage() -> SetupPage {
        let base = plan.page(step, recoveryKey: recoveryKey, values: values, excludingFromProgress: bypassedRecovery ? .keepSafe : nil)
        switch (step, stage) {
        case (.verify, .waitingForOtherDevice):
            return base.adding(.notice(.status(L10n.firstRunVerifyWaiting())))
        case (.verify, .page) where accepted != nil:
            return base.adding(.notice(.done(accepted ?? "")))
        case (.verify, .page) where refusal != nil:
            return base.adding(.notice(.refusal(refusal ?? "")))
        case (.verify, .enteringKey), (.verify, .checkingKey):
            let typed = (values[.recoveryKey] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            var parts: [SetupPart] = [
                .field(SetupField(.recoveryKey, placeholder: L10n.firstRunRecoveryField(), kind: .secure, limit: EntryLimit.recoveryCharacters))
            ]
            if stage == .checkingKey {
                parts.append(.notice(.status(L10n.firstRunRecoveryChecking())))
            } else if let refusal {
                parts.append(.notice(.refusal(refusal)))
            }
            return SetupPage(
                layout: .step, header: .none, kicker: base.kicker, title: L10n.firstRunRecoveryTitle(), body: .plain(L10n.firstRunRecoveryBody()),
                parts: parts,
                footer: SetupFooter(
                    leading: SetupFooterButton(L10n.firstRunBack(), action: .back, isEnabled: stage != .checkingKey),
                    trailing: SetupFooterButton(
                        SetupCopy.continueButton, action: .submitRecoveryKey, isEnabled: !typed.isEmpty && stage != .checkingKey, isRunning: stage == .checkingKey)),
                isBusy: stage == .checkingKey, reservedStatusLine: L10n.firstRunRecoveryChecking())
        case (.notify, .requestingNotifications):
            return SetupPage(
                layout: .step, header: .none, kicker: base.kicker, title: base.title, body: base.body,
                parts: base.parts + [.notice(.status(SetupCopy.awaitingNotificationPermission))]
                    + (securityReadNotice.map { securityReadParts(.weather($0.sentence, [])) } ?? []),
                footer: SetupFooter(
                    leading: SetupFooterButton(SetupCopy.notNow, action: .skipStep, isEnabled: false),
                    trailing: SetupFooterButton(SetupCopy.turnOnNotifications, action: .turnOnNotifications, isEnabled: false, isRunning: true)),
                isBusy: true, reservedStatusLine: base.reservedStatusLine)
        case (.notify, .page) where retriesSecurityRead:
            return base.adding(.notice(.status(SetupCopy.firstRunSecurityReading)))
        case (.notify, .page) where notificationAnswer == .unavailable:
            let withPermission = base.adding(.notice(.weather(SetupCopy.notificationPermissionUnavailable, [])))
            return (securityReadNotice.map(securityReadParts) ?? []).reduce(withPermission) { $0.adding($1) }
        case (.loginItems, _) where notificationAnswer != nil && notificationAnswer != .unavailable:
            return base.adding(.notice(.done(notificationAnswer == .allowed ? SetupCopy.notificationPermissionAllowed : SetupCopy.notificationPermissionDeclined)))
        case (.keepSafe, .offeringKey):
            return SetupPage(
                layout: .step, header: .none, kicker: base.kicker, title: base.title, body: base.body,
                footer: SetupFooter(
                    leading: SetupFooterButton(SetupCopy.later, action: .skipStep),
                    trailing: SetupFooterButton(L10n.bannerSetUpRecovery(), action: .makeRecoveryKey)))
        case (.keepSafe, .makingKey):
            return SetupPage(
                layout: .step, header: .none, kicker: base.kicker, title: base.title, body: base.body, parts: [.notice(.status(waitsForKeys ? L10n.firstRunWaitingForKeys() : L10n.firstRunMakingKey()))],
                footer: SetupFooter(leading: SetupFooterButton(SetupCopy.later, action: .skipStep)), isBusy: true)
        case (.keepSafe, .confirmingSavedKey):
            return SetupPage(
                layout: .step, header: .none, kicker: base.kicker, title: base.title, body: base.body,
                parts: base.parts + [.notice(.status(SetupCopy.recordingSavedKey))],
                footer: SetupFooter(
                    leading: base.footer.leading,
                    trailing: SetupFooterButton(SetupCopy.continueButton, action: .keyWasSaved, isEnabled: false, isRunning: true)),
                isBusy: true, reservedStatusLine: SetupCopy.recordingSavedKey)
        case (.keepSafe, .page) where confirmationRefusal != nil:
            return base.adding(.notice(.weather(confirmationRefusal ?? "", [])))
        case (.keepSafe, .page) where saveNotice != nil && !recoveryKey.isEmpty:
            return base.adding(.notice(saveNotice ?? .done("")))
        case (.keepSafe, .keyFailed):
            return SetupPage(
                layout: .step, header: .none, kicker: base.kicker, title: base.title, body: base.body,
                parts: [.notice(.weather(failure.map { "\($0) \(L10n.firstRunKeyFailed())" } ?? L10n.firstRunKeyFailed(), []))],
                footer: SetupFooter(
                    leading: SetupFooterButton(SetupCopy.later, action: .skipStep), trailing: SetupFooterButton(SetupCopy.tryAgain, action: .makeRecoveryKey)))
        default:
            guard step == .notify else {
                return base
            }
            return (securityReadNotice.map(securityReadParts) ?? []).reduce(base) { $0.adding($1) }
        }
    }
}

/// The app-owned first-run result, after macOS answers or the request fails.
nonisolated package enum FirstRunNotificationDecision: Sendable, Equatable {
    /// The user allowed notifications.
    case allowed
    /// The user declined notifications.
    case declined
    /// The question itself could not finish.
    case unavailable
}

/// How Save to File… of the recovery key ended.
nonisolated package enum RecoveryKeySave: Sendable, Equatable {
    /// The file, named here, holds the key: written, flushed to disk and read back equal.
    case saved(String)
    /// The file, named here, could not be written, flushed or read back equal.
    case failed(String)
    /// The person cancelled the panel.
    case cancelled
}

extension SetupPage {
    /// The page with `part` after its own.
    fileprivate func adding(_ part: SetupPart) -> SetupPage {
        SetupPage(
            layout: layout, header: header, kicker: kicker, title: title, body: body, parts: parts + [part], footer: footer, isBusy: isBusy,
            refusalShakes: refusalShakes, reservedStatusLine: reservedStatusLine)
    }
}
