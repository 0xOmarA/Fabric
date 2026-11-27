/// One page of first run (DESIGN 3.23), in the order the pages come.
nonisolated package enum FirstRunStep: Sendable, Hashable, CaseIterable {
    /// Verify This Mac: only when the account has a cross-signing identity and other devices.
    case verify
    /// Keep Your Messages Safe: only without recovery.
    case keepSafe
    /// Get Notified: asks before the system's notification prompt.
    case notify
    /// Run in the Background: explains the Login Items step before macOS asks; a numbered page of its own.
    case loginItems
    /// Done.
    case done
}

/// What first run knows about the new account, which decides its pages (3.23): who it is, whether it has an identity
/// with other devices to verify from, whether it has recovery, and whether it is a guest, whose first run shows only Get
/// Notified and Done. Each page is Slack's onboarding step (`SetupLayout.step`): no header, the kicker, title and lead at
/// the leading edge, and the buttons on one row under them, the primary first and the skip last.
nonisolated package struct FirstRunPlan: Sendable, Equatable {
    /// The account's Matrix ID.
    package let user: String
    /// Whether the account has a cross-signing identity and other devices.
    package let hasIdentityWithOtherDevices: Bool
    /// Whether the account has recovery (key backup with secret storage).
    package let hasRecovery: Bool
    /// Whether the account is a guest.
    package let isGuest: Bool
    /// Whether another device of the account can verify this one: Use Another Device is offered only then.
    package let canAskAnotherDevice: Bool
    /// Whether Set Up Recovery can work here: this Mac holds the identity, is making it, or verifies first on Verify This
    /// Mac. Keep Your Messages Safe is offered only then; elsewhere it could only fail.
    package let canSetUpRecovery: Bool

    /// A plan for `user`.
    package init(
        user: String, hasIdentityWithOtherDevices: Bool, hasRecovery: Bool, isGuest: Bool = false, canAskAnotherDevice: Bool = true,
        canSetUpRecovery: Bool = true
    ) {
        self.user = user
        self.hasIdentityWithOtherDevices = hasIdentityWithOtherDevices
        self.hasRecovery = hasRecovery
        self.isGuest = isGuest
        self.canAskAnotherDevice = canAskAnotherDevice
        self.canSetUpRecovery = canSetUpRecovery
    }

    /// The numbered pages this account gets, in order: the ones the kicker counts, every page but Done, so no two pages
    /// read the same step.
    package var numberedSteps: [FirstRunStep] {
        guard !isGuest else {
            return [.notify, .loginItems]
        }
        var steps: [FirstRunStep] = []
        if hasIdentityWithOtherDevices {
            steps.append(.verify)
        }
        if !hasRecovery && canSetUpRecovery {
            steps.append(.keepSafe)
        }
        return steps + [.notify, .loginItems]
    }

    /// Every page in order, Done included.
    package var steps: [FirstRunStep] {
        numberedSteps + [.done]
    }

    /// "Step 2 of 3" over `step`'s title, drawn only when the account gets two or more numbered pages and never on Done.
    package func kicker(for step: FirstRunStep, excluding excluded: FirstRunStep? = nil) -> String? {
        let numbered = numberedSteps.filter { $0 != excluded }
        guard numbered.count >= 2, let index = numbered.firstIndex(of: step) else {
            return nil
        }
        return SetupCopy.step(index + 1, of: numbered.count)
    }

    /// The page of `step`; `recoveryKey` is the key Keep Your Messages Safe shows.
    package func page(
        _ step: FirstRunStep, recoveryKey: String = "", values: [SetupFieldID: String] = [:], excludingFromProgress excluded: FirstRunStep? = nil
    ) -> SetupPage {
        let kicker = kicker(for: step, excluding: excluded)
        switch step {
        case .verify:
            var parts: [SetupPart] = []
            if canAskAnotherDevice {
                parts.append(.method(SetupMethod(SetupCopy.useAnotherDevice, image: .symbol(.laptopcomputerAndIphone), action: .verifyWithAnotherDevice)))
            }
            if hasRecovery {
                parts.append(.method(SetupMethod(SetupCopy.useRecoveryKey, image: .symbol(.keyFill), action: .verifyWithRecoveryKey)))
            }
            return SetupPage(
                layout: .step, header: .none, kicker: kicker, title: SetupCopy.verifyTitle, body: .plain(SetupCopy.verifyBody), parts: parts,
                footer: SetupFooter(leading: SetupFooterButton(SetupCopy.skipForNow, action: .skipStep)))
        case .keepSafe:
            let lastGroup = recoveryKey.split(separator: " ").last.map(String.init) ?? ""
            let typed = values[.lastGroup] ?? ""
            var parts: [SetupPart] = [
                .recoveryKey(recoveryKey), .line(SetupLine(SetupCopy.lastGroupLine, alignment: .leading)),
                .field(SetupField(.lastGroup, placeholder: SetupCopy.lastGroupPlaceholder, kind: .code)),
            ]
            // A whole group that is not the key's last says so under the field, as Settings does (C-236), so a wrong
            // group is not met with a grey Continue alone.
            if !lastGroup.isEmpty, typed.count >= lastGroup.count, typed != lastGroup {
                parts.append(.notice(.refusal(SecurityCopy.recoveryKeyGroupWrong)))
            }
            return SetupPage(
                layout: .step, header: .none, kicker: kicker, title: SetupCopy.keepSafeTitle, body: .plain(SetupCopy.keepSafeBody),
                parts: parts,
                footer: SetupFooter(
                    leading: SetupFooterButton(SetupCopy.later, action: .skipStep),
                    trailing: SetupFooterButton(SetupCopy.continueButton, action: .keyWasSaved, isEnabled: !lastGroup.isEmpty && typed == lastGroup)),
                reservedStatusLine: SetupCopy.recordingSavedKey)
        case .notify:
            return SetupPage(
                layout: .step, header: .none, kicker: kicker, title: SetupCopy.notifyTitle, body: .plain(SetupCopy.notifyBody),
                footer: SetupFooter(
                    leading: SetupFooterButton(SetupCopy.notNow, action: .skipStep),
                    trailing: SetupFooterButton(SetupCopy.turnOnNotifications, action: .turnOnNotifications)),
                reservedStatusLine: SetupCopy.awaitingNotificationPermission)
        case .loginItems:
            return SetupPage(
                layout: .step, header: .none, kicker: kicker, title: SetupCopy.loginItemsTitle, body: .plain(SetupCopy.loginItemsBody),
                footer: SetupFooter(
                    leading: SetupFooterButton(SetupCopy.notNow, action: .skipStep),
                    trailing: SetupFooterButton(SetupCopy.allowBackgroundActivity, action: .allowBackgroundItem)))
        case .done:
            return SetupPage(
                layout: .step, header: .none, title: SetupCopy.doneTitle,
                body: .text(SetupCopy.runs(SetupCopy.doneBody(user), emphasising: user)),
                footer: SetupFooter(trailing: SetupFooterButton(SetupCopy.done, action: .finish)))
        }
    }
}
