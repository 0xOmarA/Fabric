internal import AppKit
internal import FabricComponents
internal import FabricCore
package import FabricPresentation
internal import FabricStrings
package import SwiftUI

/// What a departure consent asks before anything is sent (DESIGN 3.30.5): the action, the account it names, whether
/// the server takes "Also erase my messages" (v1.10 or later), and the keys-at-risk sentence of Sign Out… when this
/// Mac holds message keys no trusted backup has.
nonisolated package struct DepartureConsentFacts: Sendable, Hashable {
    /// Sign Out of All Devices or Deactivate.
    package let action: AccountDepartureAction
    /// The account's Matrix ID.
    package let user: String
    /// Whether the erase checkbox is drawn.
    package let offersErasure: Bool
    /// The keys-at-risk sentence, when this Mac holds keys that are in no trusted backup.
    package let keysAtRisk: String?

    /// Facts of their parts.
    package init(action: AccountDepartureAction, user: String, offersErasure: Bool, keysAtRisk: String?) {
        self.action = action
        self.user = user
        self.offersErasure = offersErasure
        self.keysAtRisk = keysAtRisk
    }
}

/// Where a departure consent stands (DESIGN 3.30.5): asking, running (with Cancel while nothing can have left), or its
/// outcome's sentences with OK, and Cancel Request while a request still waits on this Mac.
nonisolated package enum DepartureSheetState: Sendable, Hashable {
    /// The consent, before its destructive button.
    case asking(DepartureConsentFacts)
    /// The departure runs; Cancel is drawn only while its intent is unwritten or queued.
    case running(AccountDepartureAction, cancellable: Bool)
    /// How `action` ended: the sentences, and whether Cancel Request is offered beside OK.
    case outcome(AccountDepartureAction, [String], cancelRequest: Bool, title: String = "Request Couldn’t Be Completed")

    /// The window and header follow the same availability rule as the footer's Cancel.
    package var allowsClose: Bool {
        if case .running(_, let cancellable) = self {
            return cancellable
        }
        return true
    }

    /// The action the sheet is about.
    package var action: AccountDepartureAction {
        switch self {
        case .asking(let facts): facts.action
        case .running(let action, _), .outcome(let action, _, _, _): action
        }
    }
}

/// Where a guest's Create an Account sheet stands (DESIGN 3.22.11): the password fields with the last problem, the
/// attempt running, or its end.
nonisolated package enum GuestUpgradeSheetState: Sendable, Hashable {
    /// New Password and Verify Password, with the line of the last attempt that ended without an account.
    case editing(problem: String?)
    /// Continue sent the upgrade; the server's stages follow on the authentication sheet.
    case creating
    /// "Your account is ready." and Done.
    case ready
    /// The server does not upgrade guests: the sentence, Create New Account… and Cancel.
    case notOffered(String)
    /// Another end with its sentence and Done (a separate account, a session that could not be kept).
    case ended(String)
}

/// The two departure consents (DESIGN 3.30.5), in the Settings sheets' anatomy (`FormSheet`, as Change Password):
/// Sign Out of All Devices? with the keys-at-risk card where this Mac would lose keys, and Deactivate with "Also erase
/// my messages" where the server takes it. Cancel, the default, leads and the destructive button trails, as in every
/// question of the app (B-78); only the destructive button builds the consent. While the departure runs the buttons give
/// way to the progress row, with Cancel only while nothing can have left; the outcome's sentences end it with OK.
package struct AccountDepartureSheet: View {
    /// The form.
    let model: AccountFormModel
    /// "Also erase my messages".
    @State private var erase = false

    /// The sheet over `model`.
    package init(model: AccountFormModel) {
        self.model = model
    }

    /// The sheet.
    package var body: some View {
        let state = model.departureSheet ?? .outcome(.signOutOfAllDevices, [], cancelRequest: false)
        FormSheet(
            title(for: state), size: .confirmation, allowsClose: state.allowsClose,
            close: { model.perform(.closeDepartureSheet) }, shortcuts: shortcutActions(state)
        ) {
            content(state)
        } footer: {
            footer(state)
        }
    }

    /// Commands and confirmations offered by the current departure step.
    private func shortcutActions(_ state: DepartureSheetState) -> [SheetShortcutAction] {
        let close = SheetShortcutAction(SearchCallFileShortcuts.closeDeparture, enabled: state.allowsClose) { model.perform(.closeDepartureSheet) }
        switch state {
        case .asking(let facts):
            let command = facts.action == .signOutOfAllDevices
                ? SearchCallFileShortcuts.confirmSignOutAll : SearchCallFileShortcuts.confirmDeactivation
            let confirm = SheetShortcutAction(command) {
                model.perform(.confirmDeparture(facts.action, erase: facts.offersErasure && erase))
            }
            return facts.action == .deactivate && facts.offersErasure
                ? [close, confirm, SheetShortcutAction(SearchCallFileShortcuts.toggleEraseOnDeparture) { erase.toggle() }]
                : [close, confirm]
        case .running(_, let cancellable):
            return cancellable ? [SheetShortcutAction(SearchCallFileShortcuts.stopDeparture) { model.perform(.cancelDeparture) }] : []
        case .outcome(_, _, let cancelRequest, _):
            return cancelRequest
                ? [close, SheetShortcutAction(SearchCallFileShortcuts.cancelDepartureRequest) { model.perform(.cancelDepartureRequest) }]
                : [close]
        }
    }

    /// The title of the consent for `action` of `user`.
    static func title(of action: AccountDepartureAction, user: String) -> String {
        switch action {
        case .signOutOfAllDevices: L10n.departureSignOutAllTitle()
        case .deactivate: L10n.departureDeactivateTitle(user: user)
        }
    }

    private func title(for state: DepartureSheetState) -> String {
        switch state {
        case .asking(let facts): Self.title(of: facts.action, user: facts.user)
        case .running(let action, _): action == .signOutOfAllDevices ? "Signing Out of All Devices…" : "Deactivating Account…"
        case .outcome(_, _, let queued, let title): queued ? "Request Queued" : title
        }
    }

    /// The body.
    @ViewBuilder private func content(_ state: DepartureSheetState) -> some View {
        switch state {
        case .asking(let facts):
            switch facts.action {
            case .signOutOfAllDevices:
                PrefsText(L10n.departureSignOutAllBody(user: facts.user), role: .prefsBody, colour: .fixed(.bodyText))
                if let keys = facts.keysAtRisk {
                    DepartureWarningCard(sentence: keys)
                }
            case .deactivate:
                PrefsText(L10n.departureDeactivateBody(), role: .prefsBody, colour: .fixed(.bodyText))
                if facts.offersErasure {
                    PrefsCheckboxRow(L10n.departureEraseCheckbox(), help: L10n.departureEraseHelp(), isOn: $erase)
                }
            }
        case .running:
            PrefsText(model.facts.account.userId.rawValue, role: .prefsBody, colour: .fixed(.bodyText))
        case .outcome(_, let sentences, _, _):
            PrefsText(model.facts.account.userId.rawValue, role: .prefsBody, colour: .fixed(.bodyText))
            ForEach(sentences, id: \.self) { sentence in
                PrefsText(sentence, role: .prefsBody, colour: .fixed(.bodyText))
            }
        }
    }

    /// The buttons, or the progress row in their place.
    @ViewBuilder private func footer(_ state: DepartureSheetState) -> some View {
        switch state {
        case .asking(let facts):
            let destructive = facts.action == .signOutOfAllDevices ? L10n.departureSignOutAllButton() : L10n.departureDeactivateButton()
            DepartureAnswerButtons(destructive: destructive, cancel: { model.perform(.closeDepartureSheet) }) {
                model.perform(.confirmDeparture(facts.action, erase: facts.offersErasure && erase))
            }
        case .running(let action, let cancellable):
            FormFeedbackLine(.progress) {
                SlackSpinner().frame(width: FormFeedbackStyle.progressSide, height: FormFeedbackStyle.progressSide)
            } words: {
                PrefsText(
                    action == .signOutOfAllDevices ? L10n.departureSigningOut() : L10n.departureDeactivating(), role: .prefsHelp, colour: .fixed(.metaText))
            } action: {
                EmptyView()
            }
            if cancellable {
                Button(L10n.departureCancel()) { model.perform(.cancelDeparture) }.buttonStyle(PrefsButtonStyle.dialog()).fixedSize()
                    .keyboardShortcut(.cancelAction).accessibilityLabel(L10n.departureCancel())
            }
        case .outcome(_, _, let cancelRequest, _):
            if cancelRequest {
                Button(L10n.departureCancelRequest()) { model.perform(.cancelDepartureRequest) }.buttonStyle(PrefsButtonStyle.dialog()).fixedSize()
                    .accessibilityLabel(L10n.departureCancelRequest())
            }
            Button(SettingsCopy.close) { model.perform(.closeDepartureSheet) }.buttonStyle(PrefsButtonStyle.dialog(.primary)).fixedSize()
                .keyboardShortcut(.defaultAction).accessibilityLabel(SettingsCopy.close)
        }
    }
}

/// The keys-at-risk card of Sign Out of All Devices? (DESIGN 3.30.5): radius 8 on `bannerWarningFill`, 12 pt padding,
/// the 16 pt outline triangle in `bannerWarningGlyph` and the sentence in 13/18 `bodyText`.
private struct DepartureWarningCard: View {
    /// The sentence.
    let sentence: String
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast

    /// The card.
    var body: some View {
        FormFeedbackLine(.warningCard, fill: colour(.bannerWarningFill)) {
            FormFeedbackLine<EmptyView, EmptyView, EmptyView>.warningGlyph(
                FabricSymbol.image(SymbolUse(.exclamationmarkTriangle, FormFeedbackStyle.warningGlyph)), tint: colour(.bannerWarningGlyph))
        } words: {
            PrefsText(sentence, role: .bannerBody, colour: .fixed(.bodyText)).fixedSize(horizontal: false, vertical: true)
        } action: {
            EmptyView()
        }
    }

    /// Resolves the warning roles in the chosen contrast.
    private func colour(_ role: ColourRole) -> Color {
        Color(nsColor: FabricColor.color(.fixed(role), contrast: contrast))
    }
}

/// A guest's Create an Account sheet (DESIGN 3.22.11), in Change Password's anatomy: the sentence that the
/// conversations and the Matrix ID stay, New Password with its help line and Verify Password, Cancel and Continue;
/// the server's stages follow on the authentication sheet; then the outcome's sentence.
package struct GuestUpgradeSheet: View {
    /// The form.
    let model: AccountFormModel
    /// New Password.
    @State private var new = ""
    /// Verify Password.
    @State private var verify = ""

    /// The sheet over `model`.
    package init(model: AccountFormModel) {
        self.model = model
    }

    /// The sheet.
    package var body: some View {
        let state = model.upgradeSheet ?? .editing(problem: nil)
        let creating = state == .creating
        FormSheet(L10n.guestUpgradeTitle(), close: { model.perform(.closeUpgradeSheet) }, shortcuts: shortcutActions(state)) {
            switch state {
            case .editing, .creating:
                fields(state)
            case .ready:
                PrefsText(L10n.guestUpgradeReady(), role: .prefsBody, colour: .fixed(.bodyText))
            case .notOffered(let sentence), .ended(let sentence):
                PrefsText(sentence, role: .prefsBody, colour: .fixed(.bodyText))
            }
        } footer: {
            switch state {
            case .editing, .creating:
                if creating {
                    SlackSpinner()
                }
                Button(AccountFormCopy.cancel) { model.perform(.closeUpgradeSheet) }.buttonStyle(PrefsButtonStyle()).fixedSize()
                    .keyboardShortcut(.cancelAction).accessibilityLabel(AccountFormCopy.cancel).disabled(creating)
                Button(AccountFormCopy.continueTitle) { model.perform(.submitUpgrade(password: new)) }
                    .buttonStyle(PrefsButtonStyle(.primary)).firstClick(.others).fixedSize()
                    .keyboardShortcut(.defaultAction).accessibilityLabel(AccountFormCopy.continueTitle)
                    .disabled(creating || new.isEmpty || new != verify)
            case .notOffered:
                Button(AccountFormCopy.cancel) { model.perform(.closeUpgradeSheet) }.buttonStyle(PrefsButtonStyle()).fixedSize()
                    .keyboardShortcut(.cancelAction).accessibilityLabel(AccountFormCopy.cancel)
                Button(L10n.guestUpgradeCreateNew()) { model.perform(.createNewAccount) }.buttonStyle(PrefsButtonStyle(.primary)).firstClick(.others).fixedSize()
                    .keyboardShortcut(.defaultAction).accessibilityLabel(L10n.guestUpgradeCreateNew())
            case .ready, .ended:
                Button(AccountFormCopy.done) { model.perform(.closeUpgradeSheet) }.buttonStyle(PrefsButtonStyle(.primary)).fixedSize()
                    .keyboardShortcut(.defaultAction).accessibilityLabel(AccountFormCopy.done)
            }
        }
    }

    /// Commands and availability from the active guest upgrade step.
    private func shortcutActions(_ state: GuestUpgradeSheetState) -> [SheetShortcutAction] {
        let close = SheetShortcutAction(SearchCallFileShortcuts.closeGuestUpgrade) { model.perform(.closeUpgradeSheet) }
        switch state {
        case .editing:
            return [close, SheetShortcutAction(SearchCallFileShortcuts.submitGuestUpgrade, enabled: !new.isEmpty && new == verify) {
                model.perform(.submitUpgrade(password: new))
            }]
        case .creating:
            return []
        case .notOffered:
            return [close, SheetShortcutAction(SearchCallFileShortcuts.createAccountAfterUpgrade) { model.perform(.createNewAccount) }]
        case .ready, .ended:
            return [close]
        }
    }

    /// The sentence, the two password fields, their help and the last problem.
    @ViewBuilder private func fields(_ state: GuestUpgradeSheetState) -> some View {
        PrefsText(L10n.guestUpgradeBody(user: model.facts.account.userId.rawValue), role: .prefsBody, colour: .fixed(.bodyText))
        LabeledSheetField(AccountFormCopy.newPassword, secure: $new, content: .newPassword)
        PrefsText(AccountFormCopy.passwordHelp, role: .prefsHelp, colour: .fixed(.metaText))
        LabeledSheetField(AccountFormCopy.verifyPassword, secure: $verify, content: .newPassword)
        if !verify.isEmpty, new != verify {
            PrefsErrorLine(AccountFormCopy.passwordsDiffer)
        }
        if case .editing(.some(let problem)) = state {
            PrefsErrorLine(problem)
        }
    }
}

/// The answer row every account departure asks with (B-78): Cancel, then the destructive button as wide as the widest
/// departure's (`destructiveWidth`), the window's own dialog buttons `AppKitFormLayout.Dialog.actionGap` apart, so Cancel stands
/// at one place in Sign Out's question and in the Sign Out of All Devices and Deactivate consents beside it (a click at
/// one sheet's Cancel landed on the next sheet's red button).
nonisolated package enum DepartureAnswerRow {
    /// The plain Sign Out question's destructive title.
    package static let signOutTitle = "Sign Out"

    /// The destructive button's width in every departure question: the widest departure title's.
    @MainActor package static var destructiveWidth: CGFloat {
        [signOutTitle, L10n.departureSignOutAllButton(), L10n.departureDeactivateButton()]
            .map { FormKit.dialogFilledWidth($0, style: .destructive) }.max() ?? 0
    }
}

/// A departure consent's Cancel and destructive button as the window's questions draw theirs: Cancel outlined and the
/// Return key's safe default, the destructive button red at the departures' shared width, refusing a first click that
/// only brings the window forward.
struct DepartureAnswerButtons: View {
    /// The destructive button's title.
    let destructive: String
    /// Cancel.
    let cancel: () -> Void
    /// The destructive answer.
    let confirm: () -> Void
    /// The buttons' target.
    @State private var presses = DepartureAnswerPresses()

    /// The row, as wide as its two buttons and their gap, since a stack of AppKit buttons gives SwiftUI no size of its
    /// own.
    var body: some View {
        let cancelWidth = FormKit.dialogWidth(L10n.departureCancel(), style: .outlined)
        let confirmWidth = max(DepartureAnswerRow.destructiveWidth, FormKit.dialogFilledWidth(destructive, style: .destructive))
        let size = CGSize(width: cancelWidth + AppKitFormLayout.Dialog.actionGap + confirmWidth, height: FormKit.dialogButtonHeight)
        NativeFormControl(size: size, make: {
            let cancelButton = FormKit.dialogButton(L10n.departureCancel(), style: .outlined)
            cancelButton.keyEquivalent = "\r"
            cancelButton.target = presses
            cancelButton.action = #selector(DepartureAnswerPresses.cancelPressed(_:))
            let confirmButton = FormKit.dialogFilledButton(destructive, style: .destructive, minimumWidth: DepartureAnswerRow.destructiveWidth)
            confirmButton.refusesFirstClick = true
            confirmButton.target = presses
            confirmButton.action = #selector(DepartureAnswerPresses.confirmPressed(_:))
            return FormKit.row([cancelButton, confirmButton], spacing: AppKitFormLayout.Dialog.actionGap)
        }, update: { _ in
            presses.cancel = cancel
            presses.confirm = confirm
        })
        .frame(width: size.width, height: size.height)
    }
}

/// The departure buttons' target: runs what the row last gave it.
@MainActor
final class DepartureAnswerPresses: NSObject {
    /// Cancel's answer.
    var cancel: () -> Void = {}
    /// The destructive answer.
    var confirm: () -> Void = {}

    /// Cancel was pressed.
    @objc func cancelPressed(_ sender: Any?) {
        cancel()
    }

    /// The destructive button was pressed.
    @objc func confirmPressed(_ sender: Any?) {
        confirm()
    }
}
