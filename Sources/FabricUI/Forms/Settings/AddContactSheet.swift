internal import AppKit
internal import FabricComponents
internal import FabricCore
internal import FabricTextLayout
internal import Foundation
internal import SwiftUI

/// The email and phone card's "Add Email or Phone Number" pull-down (3.24.2): Slack's bordered button with a chevron,
/// offering Add Email Address… and Add Phone Number…, each opening the add sheet.
struct AddContactMenu: View {
    /// The form.
    let model: AccountFormModel

    /// The pull-down.
    var body: some View {
        FormActionMenu(
            AccountFormCopy.addContact, disclosure: FabricSymbol.image(SymbolUse(.chevronDown, FormActionMenuMetrics.disclosureSize, .semibold)),
            style: PrefsButtonStyle()
        ) {
            Button(AccountFormCopy.addEmail) { model.perform(.addContact(.email)) }.accessibilityLabel(AccountFormCopy.addEmail)
            Button(AccountFormCopy.addPhone) { model.perform(.addContact(.phone)) }.accessibilityLabel(AccountFormCopy.addPhone)
        }
    }
}

/// The add-address sheet (3.24.2), a [C67] sheet 420 pt wide: the address (an email, or a country and a number), then
/// either the code the server sent, typed and verified, or the server's own confirmation (its email link or text)
/// followed by Continue; Resend asks again in the same session. Each page's inline error line says what the last step
/// met.
struct AddContactSheet: View {
    /// The form.
    let model: AccountFormModel
    /// The account's server, which the confirmation pages name.
    let server: String
    /// The typed email address.
    @State private var email = ""
    /// The chosen country (an ISO 3166 region), the Mac's region at first.
    @State private var country = Locale.current.region?.identifier ?? "US"
    /// The typed phone number.
    @State private var number = ""
    /// The typed code.
    @State private var code = ""

    /// The sheet.
    var body: some View {
        let state = model.contactSheet ?? .entering(.email, problem: nil)
        FormSheet(title(state), size: .compact, leading: resendButton(state), close: { model.perform(.closeContactSheet) },
                  shortcuts: shortcutActions(state)) {
            pageBody(state)
        } footer: {
            footer(state)
        }
    }

    /// Commands of the buttons on the current confirmation page.
    private func shortcutActions(_ state: ContactSheetState) -> [SheetShortcutAction] {
        let cancel = SheetShortcutAction(SearchCallFileShortcuts.cancelAddContact) { model.perform(.closeContactSheet) }
        let resend = SheetShortcutAction(SearchCallFileShortcuts.resendContactCode, enabled: state.startResending != nil) {
            model.perform(.resendContact)
        }
        switch state {
        case .entering(let kind, _):
            return [cancel, SheetShortcutAction(SearchCallFileShortcuts.submitContactAddress, enabled: ready(kind)) {
                model.perform(.submitContact(kind == .email ? .email(email) : .phone(country: country, number: number)))
            }]
        case .sending, .verifying, .finishing:
            return []
        case .resending:
            return [cancel]
        case .verifiedCode(_, _, _, let canRetry):
            return [cancel, SheetShortcutAction(SearchCallFileShortcuts.finishContact, enabled: canRetry) { model.perform(.finishContact) }]
        case .enterCode:
            let hasCode = !code.trimmingCharacters(in: .whitespaces).isEmpty
            return [cancel, resend, SheetShortcutAction(SearchCallFileShortcuts.submitContactCode, enabled: hasCode) {
                model.perform(.submitContactCode(code))
            }]
        case .confirming:
            return [cancel, resend, SheetShortcutAction(SearchCallFileShortcuts.finishContact) { model.perform(.finishContact) }]
        }
    }

    /// The title of `state`'s page.
    private func title(_ state: ContactSheetState) -> String {
        switch state {
        case .confirming(.email, _, _), .resending(.email, _, via: .link), .finishing(.email, _, via: .link): AccountFormCopy.checkEmail
        default: state.kind == .email ? AccountFormCopy.addEmailTitle : AccountFormCopy.addPhoneTitle
        }
    }

    /// The page of `state`, then its one status line, whose room the sheet keeps while it is empty: a failure or
    /// progress line coming or going never changes the sheet's height or moves its buttons (V1N-6: the sheet grew from 246
    /// to 276 pt when "Resending…" or a failure appeared).
    @ViewBuilder private func pageBody(_ state: ContactSheetState) -> some View {
        pageContent(state)
        ZStack(alignment: .topLeading) {
            PrefsErrorLine(" ").hidden().accessibilityHidden(true)
            statusLine(state)
        }
    }

    /// The page's fields and words for `state`.
    @ViewBuilder private func pageContent(_ state: ContactSheetState) -> some View {
        switch state {
        case .entering(let kind, _):
            addressFields(kind)
        case .sending(let kind):
            addressFields(kind).disabled(true)
        case .enterCode(_, let address, _):
            codeContext(address, confirmed: false, editable: true)
        case .verifying(_, let address):
            codeContext(address, confirmed: false, editable: false)
        case .verifiedCode(_, let address, _, _):
            codeContext(address, confirmed: true, editable: false)
        case .confirming(let kind, _, _):
            linkContext(kind)
        case .resending(let kind, let address, let method):
            if method == .code {
                codeContext(address, confirmed: false, editable: false)
            } else {
                linkContext(kind)
            }
        case .finishing(let kind, let address, let method):
            switch method {
            case .code:
                codeContext(address, confirmed: true, editable: false)
            case .link:
                linkContext(kind)
            }
        }
    }

    /// The status line of `state`: its failure, or the progress of what it waits for; nothing on a quiet page.
    @ViewBuilder private func statusLine(_ state: ContactSheetState) -> some View {
        switch state {
        case .entering(_, let problem?), .enterCode(_, _, let problem?), .verifiedCode(_, _, let problem?, _), .confirming(_, _, let problem?):
            PrefsErrorLine(problem)
        case .verifying:
            progress(AccountFormCopy.checkingCode)
        case .resending:
            progress(AccountFormCopy.resendingContact)
        case .finishing:
            progress(AccountFormCopy.addingVerifiedAddress)
        case .entering, .sending, .enterCode, .verifiedCode, .confirming:
            EmptyView()
        }
    }

    /// Keeps the original code field and selected address beneath the explanation at every code step.
    private func codeContext(_ address: String, confirmed: Bool, editable: Bool) -> some View {
        let title = confirmed ? AccountFormCopy.codeConfirmed(for: address) : AccountFormCopy.codeSent(to: address)
        return Group {
            PrefsText(title, role: .prefsBody, colour: .fixed(.bodyText))
            LabeledSheetField(AccountFormCopy.code) { PrefsTextInput(AccountFormCopy.code, text: $code) }
                .disabled(!editable)
        }
    }

    /// The server-selected out-of-app validation instructions.
    private func linkContext(_ kind: ContactKind) -> some View {
        PrefsText(kind == .email ? AccountFormCopy.openTheLink(server) : AccountFormCopy.textConfirms(server), role: .prefsBody, colour: .fixed(.bodyText))
    }

    /// Places progress after the retained validation content.
    private func progress(_ text: String) -> some View {
        FormFeedbackLine(.progress) {
            SlackSpinner()
        } words: {
            PrefsText(text, role: .prefsBody, colour: .fixed(.bodyText))
        } action: {
            EmptyView()
        }
    }

    /// The first page's fields.
    @ViewBuilder private func addressFields(_ kind: ContactKind) -> some View {
        switch kind {
        case .email:
            LabeledSheetField(AccountFormCopy.emailAddress) { PrefsTextInput(AccountFormCopy.emailAddress, text: $email) }
        case .phone:
            LabeledSheetField(AccountFormCopy.country) {
                PopUpButton(items: Self.countries.map(\.name), selection: Binding(
                    get: { Self.countries.firstIndex { $0.code == country } ?? 0 },
                    set: { country = Self.countries[$0].code }))
                .fixedSize().accessibilityLabel(AccountFormCopy.country)
            }
            LabeledSheetField(AccountFormCopy.phoneNumber) { PrefsTextInput(AccountFormCopy.phoneNumber, text: $number) }
        }
    }

    /// The footer of `state`'s page: Resend leading on the code and confirmation pages, then Cancel and the step's
    /// default button.
    @ViewBuilder private func footer(_ state: ContactSheetState) -> some View {
        switch state {
        case .entering(let kind, _), .sending(let kind):
            let sending = if case .sending = state { true } else { false }
            if sending {
                SlackSpinner()
            }
            cancel.disabled(sending)
            primary(AccountFormCopy.continueTitle, enabled: !sending && ready(kind)) {
                model.perform(.submitContact(kind == .email ? .email(email) : .phone(country: country, number: number)))
            }
        case .enterCode:
            cancel
            primary(AccountFormCopy.verify, enabled: !code.trimmingCharacters(in: .whitespaces).isEmpty) { model.perform(.submitContactCode(code)) }
        case .verifying:
            cancel.disabled(true)
            primary(AccountFormCopy.verify, enabled: false) {}
        case .verifiedCode(_, _, _, let canRetry):
            cancel
            if canRetry {
                primary(AccountFormCopy.tryAgain, enabled: true) { model.perform(.finishContact) }
            }
        case .confirming:
            cancel
            primary(AccountFormCopy.continueTitle, enabled: true) { model.perform(.finishContact) }
        case .resending(_, _, let method):
            cancel
            primary(method == .code ? AccountFormCopy.verify : AccountFormCopy.continueTitle, enabled: false) {}
        case .finishing:
            cancel.disabled(true)
            primary(AccountFormCopy.continueTitle, enabled: false) {}
        }
    }

    /// Whether the first page's fields are filled.
    private func ready(_ kind: ContactKind) -> Bool {
        switch kind {
        case .email: email.contains("@")
        case .phone: number.contains { $0.isNumber }
        }
    }

    /// Cancel.
    private var cancel: some View {
        Button(AccountFormCopy.cancel) { model.perform(.closeContactSheet) }.buttonStyle(PrefsButtonStyle()).fixedSize()
            .keyboardShortcut(.cancelAction).accessibilityLabel(AccountFormCopy.cancel)
    }

    /// The footer's leading Resend Code, Resend Email or Resend Text, on the pages that wait for the server's message.
    private func resendButton(_ state: ContactSheetState) -> AnyView? {
        let title: String
        switch state {
        case .enterCode, .resending(_, _, via: .code): title = AccountFormCopy.resendCode
        case .confirming(.email, _, _), .resending(.email, _, via: .link): title = AccountFormCopy.resendEmail
        case .confirming(.phone, _, _), .resending(.phone, _, via: .link): title = AccountFormCopy.resendText
        case .entering, .sending, .verifying, .verifiedCode, .finishing: return nil
        }
        return AnyView(
            Button(title) { model.perform(.resendContact) }.buttonStyle(PrefsButtonStyle()).fixedSize().accessibilityLabel(title)
                .disabled(state.startResending == nil))
    }

    /// The default button.
    private func primary(_ title: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(PrefsButtonStyle(.primary)).firstClick(.others).fixedSize().keyboardShortcut(.defaultAction)
            .accessibilityLabel(title).disabled(!enabled)
    }

    /// The countries the phone page offers: every ISO region the Mac names, by name.
    static let countries: [(code: String, name: String)] = Locale.Region.isoRegions
        .compactMap { region in Locale.current.localizedString(forRegionCode: region.identifier).map { (region.identifier, $0) } }
        .filter { $0.0.count == 2 }
        .sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
}
