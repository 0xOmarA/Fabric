internal import FabricComponents
internal import FabricPresentation
internal import SwiftUI

/// A verification warning with its explanation and the shared refusal mark.
struct NoticeRow: View {
    /// The sentence.
    let text: String

    /// The row.
    var body: some View {
        FormRefusalLine(text, symbol: SymbolName.exclamationmarkTriangle.rawValue)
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
        case .needsFullAccount:
            let reason = GuestCopy.needsFullAccount(action)
            VStack(alignment: .leading, spacing: FormSectionMetrics.descriptionGap) {
                content.disabled(true)
                PrefsText(reason, role: .prefsHelp, colour: .fixed(.metaText))
            }
            .focusable()
            .accessibilityElement(children: .combine)
            .help(reason)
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
