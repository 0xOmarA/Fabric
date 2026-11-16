package import AppKit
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
    /// The recovery key page's Continue: verify this Mac with `typed`, a recovery key or a passphrase.
    func enterRecovery(_ typed: String)
    /// Keep Your Messages Safe opened: make the account's recovery key.
    func makeRecoveryKey()
    /// Copy: put `key` on the pasteboard.
    func copy(_ key: String)
    /// Save to File…: write `key` to a file the user chooses.
    func save(_ key: String)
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
/// The recovery key is held only while its page shows and is never logged.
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
    }

    /// The page view.
    package let pageView: SetupPageView
    /// The account's pages.
    package let plan: FirstRunPlan
    /// The page shown.
    package private(set) var step: FirstRunStep
    /// Where it stands.
    package private(set) var stage = Stage.page
    /// What the app carries out.
    package weak var handler: (any FirstRunHandling)?
    /// The typed fields.
    private var values: [SetupFieldID: String] = [:]
    /// The recovery key Keep Your Messages Safe shows, once made.
    private var recoveryKey = ""
    /// The refusal under the recovery key field, after a key that did not verify this Mac.
    private var refusal: String?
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
        view = pageView
        preferredContentSize = SetupPageView.contentSize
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
            advance()
        case (.notify, .turnOnNotifications):
            handler?.turnOnNotifications()
            advance()
        case (.loginItems, .allowBackgroundItem):
            handler?.allowBackgroundItem()
            advance()
        case (.done, .finish):
            handler?.finished()
        case (_, .skipStep):
            if step == .verify, stage == .waitingForOtherDevice {
                handler?.skippedWhileAsking()
            }
            advance(skipping: step)
        default:
            return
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

    /// Whether the controller still holds the recovery key's words (only while Keep Your Messages Safe shows them).
    package var holdsRecoveryKey: Bool {
        !recoveryKey.isEmpty
    }

    /// The pages closed (Done, or the account left): the recovery key and anything typed are dropped, so no secret stays
    /// with a controller nobody shows.
    package func forgetSecrets() {
        recoveryKey = ""
        values = [:]
    }

    /// The recovery key could not be made: Keep Your Messages Safe says so and offers Later.
    package func recoveryKeyFailed() {
        guard step == .keepSafe else {
            return
        }
        stage = .keyFailed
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
            index += 1
        }
        step = index < steps.count ? steps[index] : .done
        stage = .page
        values = [:]
        // The recovery key's words are shown only on Keep Your Messages Safe; once it is left they are dropped.
        recoveryKey = ""
        refusal = nil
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
        let base = plan.page(step, recoveryKey: recoveryKey, values: values)
        switch (step, stage) {
        case (.verify, .waitingForOtherDevice):
            return base.adding(.notice(.status(L10n.firstRunVerifyWaiting())))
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
                    leading: SetupFooterButton(L10n.firstRunBack(), action: .back),
                    trailing: SetupFooterButton(
                        SetupCopy.continueButton, action: .submitRecoveryKey, isEnabled: !typed.isEmpty && stage != .checkingKey, isRunning: stage == .checkingKey)),
                isBusy: stage == .checkingKey)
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
        case (.keepSafe, .keyFailed):
            return SetupPage(
                layout: .step, header: .none, kicker: base.kicker, title: base.title, body: base.body, parts: [.notice(.refusal(L10n.firstRunKeyFailed()))],
                footer: SetupFooter(leading: SetupFooterButton(SetupCopy.later, action: .skipStep)))
        default:
            return base
        }
    }
}

extension SetupPage {
    /// The page with `part` after its own.
    fileprivate func adding(_ part: SetupPart) -> SetupPage {
        SetupPage(
            layout: layout, header: header, kicker: kicker, title: title, body: body, parts: parts + [part], footer: footer, isBusy: isBusy,
            refusalShakes: refusalShakes)
    }
}
