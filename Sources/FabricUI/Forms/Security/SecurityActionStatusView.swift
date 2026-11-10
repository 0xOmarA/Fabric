internal import FabricCore
internal import SwiftUI

/// The strip at the top of the security pane that shows the one running action: the confirmation of a destructive
/// action with what it loses, the progress of a running one, and the typed result of a finished one (EI E7).
///
/// A recovery key made for the user is shown here, once, with the words that say it is the only copy.
///
/// ```swift
/// SecurityActionStatusView(model: actions)
/// ```
struct SecurityActionStatusView: View {
    /// The model whose state is shown.
    let model: SecurityActionModel

    /// One view per state, nothing while idle.
    var body: some View {
        switch model.state {
        case .idle:
            EmptyView()
        case .confirming(let action):
            confirmation(of: action)
        case .running:
            BusyRow(text: SecurityCopy.working, cancelLabel: nil) {}
        case .finished(_, let result):
            finished(result)
        }
    }

    /// The consequences of a destructive action and the two buttons.
    private func confirmation(of action: SecurityAction) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(SecurityCopy.confirmationTitle(action))
                .font(.headline)
            ForEach(Array(action.consequences.enumerated()), id: \.offset) { _, consequence in
                Label(SecurityCopy.consequence(consequence), systemImage: LegacyStyle.formNoticeSymbol)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button {
                    model.decline()
                } label: {
                    Text(SecurityCopy.decline)
                }
                Spacer()
                Button {
                    model.confirm()
                } label: {
                    Text(SecurityCopy.confirm)
                }
            }
        }
    }

    /// The result in words, with the recovery key when one was made, and the button that dismisses it.
    private func finished(_ result: SecurityResult) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if result.succeeded {
                SuccessRow(text: SecurityCopy.result(result))
            } else {
                NoticeRow(text: SecurityCopy.result(result))
            }
            if case .completed(.recoveryKeyCreated(.some(let key))) = result {
                Text(SecurityCopy.recoveryKeyOnce)
                    .fixedSize(horizontal: false, vertical: true)
                Text(key.revealForRecovery())
                    .font(Font(FabricFont.font(.recoveryKey) as CTFont))
                    .textSelection(.enabled)
            }
            HStack {
                Spacer()
                Button {
                    model.dismiss()
                } label: {
                    Text(SecurityCopy.done)
                }
                if let followUp = model.state.followUp {
                    Button {
                        model.begin(followUp)
                    } label: {
                        Text(SecurityCopy.resetAnyway)
                    }
                }
            }
        }
    }
}
