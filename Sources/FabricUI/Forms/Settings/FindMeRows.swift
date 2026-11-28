internal import AppKit
internal import FabricComponents
internal import FabricStrings
internal import Foundation
internal import SwiftUI

/// "Let people find me" on the email and phone card (DESIGN 3.24.2; identity-service-api.md "Establishing
/// associations"): whether each listed address can be found through the account's identity server. Present only while
/// an identity server is chosen and the homeserver lets addresses be bound (`m.3pid_changes`).
nonisolated package struct FindMeFacts: Sendable, Equatable {
    /// The identity server's name ("id.example.org").
    package var server: String
    /// Each listed address's box.
    package var boxes: [String: FindMeBox]
    /// Whether a bind or unbind runs: the boxes are disabled meanwhile.
    package var busy: Bool
    /// The line under the card after a bind or unbind failed.
    package var failure: String?

    /// Facts of their parts.
    package init(server: String, boxes: [String: FindMeBox], busy: Bool = false, failure: String? = nil) {
        self.server = server
        self.boxes = boxes
        self.busy = busy
        self.failure = failure
    }

    /// Whether any box is not known yet.
    package var mixed: Bool {
        boxes.values.contains(.unknown)
    }
}

/// A Find Me box's spoken value while Fabric has not asked the identity server: "not checked yet". A known box keeps
/// the checkbox's own value (checked or not); an empty value given to it reached VoiceOver as no state at all (B21).
private struct NotCheckedYet: ViewModifier {
    /// Whether the box's state is not known.
    let unknown: Bool

    /// The content, with the spoken value only while the state is not known.
    func body(content: Content) -> some View {
        if unknown {
            content.accessibilityValue(L10n.findMeNotChecked())
        } else {
            content
        }
    }
}

/// The country a listed phone number is read from when it is bound: the Mac's region (DESIGN 3.24.2).
package enum FindMeCountry {
    /// The Mac's region's ISO 3166 code, "US" when it names none.
    package static var current: String {
        Locale.current.region?.identifier ?? "US"
    }
}

/// One address's find-me box.
nonisolated package enum FindMeBox: Sendable, Equatable {
    /// The identity server finds the account by this address.
    case checked
    /// It does not.
    case unchecked
    /// Fabric has not asked the identity server yet (it holds no token for it, or the lookup failed).
    case unknown
}

/// Where the find-me confirmation sheet stands.
nonisolated package enum FindMeSheetState: Sendable, Hashable {
    /// The identity server sent its message to `address`: the user follows the link or types the code, with the last
    /// step's problem.
    case confirming(address: String, server: String, problem: String?)
    /// The address is being bound.
    case finishing(address: String)
}

/// One address of the email and phone card with its find-me box (3.24.2): the box, then the address, truncated in the
/// middle with the whole address as its tooltip. A box whose state Fabric has not asked the identity server for shows
/// the mixed state, never an unchecked box (C-285).
struct FindMeAddressRow: View {
    /// The form.
    let model: AccountFormModel
    /// The address.
    let address: String
    /// Whether it is an email address or a phone number, nil for a medium this build does not know.
    let kind: ContactKind?
    /// The find-me facts, nil when the boxes are not drawn.
    let findMe: FindMeFacts?

    /// The row: the kind's symbol before the address, and the kind read before it (C-284).
    var body: some View {
        if let findMe {
            let box = findMe.boxes[address] ?? .unknown
            PrefsChoiceLine(
                kind: .checkbox, title: shown, help: nil, isOn: box == .checked, isMixed: box == .unknown, titleSymbol: symbol,
                titleColour: .fixed(.bodyText), helpColour: .fixed(.metaText)
            ) { model.perform(.findMe(address, box != .checked)) }
            .disabled(findMe.busy)
            .accessibilityLabel(spoken(L10n.findMeBoxLabel(address: shown)))
            .modifier(NotCheckedYet(unknown: box == .unknown))
        } else {
            HStack(spacing: SettingsRowGlyphMetrics.gap) {
                if let symbol {
                    // One slot for every kind's symbol, so an email's and a phone's words start at one place (V1N-5).
                    PrefsKindSymbol(symbol, colour: .fixed(.metaText)).frame(width: Self.symbolSlot)
                }
                PrefsText(shown, role: .prefsBody, colour: .fixed(.bodyText)).lineLimit(1).truncationMode(.middle).help(shown)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken(shown))
        }
    }

    /// The address as the card shows it.
    private var shown: String {
        AccountFormCopy.shown(address, kind: kind)
    }

    /// The width every kind's symbol takes before its address.
    private static let symbolSlot: CGFloat = 17

    /// The symbol of the address's kind.
    private var symbol: SymbolName? {
        kind.map { $0 == .email ? .envelope : .phone }
    }

    /// `label` with the address's kind read first.
    private func spoken(_ label: String) -> String {
        kind.map { "\(AccountFormCopy.spokenKind($0)), \(label)" } ?? label
    }
}

/// The help line under the card: what the boxes do, and while any is not known yet, that Fabric has not asked.
struct FindMeHelp: View {
    /// The facts.
    let findMe: FindMeFacts

    /// The line.
    var body: some View {
        let sentence = findMe.mixed ? L10n.findMeHelp() + " " + L10n.findMeNotCheckedYet(server: findMe.server) : L10n.findMeHelp()
        FormSectionBody(.settingsNotes) {
            PrefsText(sentence, role: .prefsHelp, colour: .fixed(.metaText))
            if let failure = findMe.failure {
                PrefsErrorLine(failure)
            }
        }
    }
}

/// The find-me confirmation sheet (3.24.2, [C67], 420 pt): "Confirm ava@example.org", what the identity server sent,
/// an optional code field, Cancel and Continue.
struct FindMeSheet: View {
    /// The form.
    let model: AccountFormModel
    /// The typed code.
    @State private var code = ""

    /// Whether the sheet may be closed in `state`, by Cancel or the header's Close alike: not while the bind runs.
    static func closes(in state: FindMeSheetState) -> Bool {
        if case .finishing = state { false } else { true }
    }

    /// The sheet.
    var body: some View {
        let state = model.findMeSheet ?? .finishing(address: "")
        let finishing = if case .finishing = state { true } else { false }
        let address: String =
            switch state {
            case .confirming(let address, _, _), .finishing(let address): address
            }
        // The header's Close follows Cancel: neither ends the sheet while the bind runs (C-289).
        let close = { model.perform(.closeFindMeSheet) }
        let submit = { model.perform(.submitFindMeCode(code)) }
        let closes = Self.closes(in: state)
        FormSheet(L10n.findMeConfirmTitle(address: address), size: .compact, allowsClose: closes, close: close, shortcuts: [
            SheetShortcutAction(SearchCallFileShortcuts.cancelFindMe, enabled: closes, perform: close),
            SheetShortcutAction(SearchCallFileShortcuts.submitFindMeCode, enabled: !finishing, perform: submit),
        ]) {
            if case .confirming(_, let server, let problem) = state {
                PrefsText(L10n.findMeConfirmBody(server: server, address: address), role: .prefsBody, colour: .fixed(.bodyText))
                PrefsTextInput(AccountFormCopy.code, text: $code)
                if let problem {
                    PrefsErrorLine(problem)
                }
            }
        } footer: {
            if finishing {
                SlackSpinner()
            }
            Button(AccountFormCopy.cancel, action: close).buttonStyle(PrefsButtonStyle()).fixedSize()
                .keyboardShortcut(.cancelAction).accessibilityLabel(AccountFormCopy.cancel).disabled(!closes)
            Button(AccountFormCopy.continueTitle, action: submit).buttonStyle(PrefsButtonStyle(.primary)).firstClick(.others).fixedSize()
                .keyboardShortcut(.defaultAction).accessibilityLabel(AccountFormCopy.continueTitle).disabled(finishing)
        }
    }
}
