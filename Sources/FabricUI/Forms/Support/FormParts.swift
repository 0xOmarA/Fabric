internal import FabricPresentation
internal import SwiftUI

/// A line of progress: a spinner, what is going on, and the button that stops it.
///
/// Every spinner of a form has one of these with a cancel button or a deadline behind it, so no form spins without a
/// way out (ES 1.8.11, EI E7).
struct BusyRow: View {
    /// What is going on.
    let text: String
    /// The label of the button that stops it, when the user may stop it.
    let cancelLabel: String?
    /// Stops it.
    let cancel: () -> Void

    /// The row.
    var body: some View {
        HStack(spacing: 12) {
            ProgressView()
                .controlSize(.small)
                .accessibilityHidden(true)
            Text(text)
            Spacer()
            if let cancelLabel {
                Button {
                    cancel()
                } label: {
                    Text(cancelLabel)
                }
            }
        }
    }
}

/// A sentence that tells the user why something did not work, with an icon.
struct NoticeRow: View {
    /// The sentence.
    let text: String

    /// The row.
    var body: some View {
        Label(text, systemImage: LegacyStyle.formNoticeSymbol)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A sentence that confirms something went well, with an icon.
struct SuccessRow: View {
    /// The sentence.
    let text: String

    /// The row.
    var body: some View {
        Label(text, systemImage: LegacyStyle.formSuccessSymbol)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A button with a text label: every button of a form is one of these or spells the same `Button` and `Text` pair
/// out, so each has a label a screen reader can speak (lint L14, ES 1.8.1).
struct TextButton: View {
    /// The label.
    let title: String
    /// What the button does.
    let action: () -> Void

    /// The button.
    var body: some View {
        Button {
            action()
        } label: {
            Text(title)
        }
    }
}

/// A Settings row an account may not use is drawn disabled with the reason as its help text (ES 1.4.7: a guest's rows
/// that need a full account); a row the account's server does not allow is not drawn at all (owner decision 15).
struct FullAccountGate: ViewModifier {
    /// Whether the row's action is offered.
    let availability: ActionAvailability
    /// The action, whose sentence is the help text.
    let action: AccountAction

    /// The row, disabled with help text when its action needs a full account.
    func body(content: Content) -> some View {
        switch availability {
        case .offered: content
        case .needsFullAccount: content.disabled(true).help(GuestCopy.needsFullAccount(action))
        case .notOfferedByServer: EmptyView()
        }
    }
}

/// Every form row can be gated by the account's capabilities.
extension View {
    /// Draws the row disabled with `action`'s sentence as help text unless `availability` offers it.
    func gated(_ availability: ActionAvailability, _ action: AccountAction) -> some View {
        modifier(FullAccountGate(availability: availability, action: action))
    }
}
