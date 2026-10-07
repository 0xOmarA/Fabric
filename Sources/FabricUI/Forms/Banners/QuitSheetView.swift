internal import SwiftUI

/// The quit sheet (PN 1.10.4): what Fabric cannot do while it is closed and why, per reason with the accounts it
/// concerns, with Fix, Quit Anyway and a "Don't ask again" per reason.
///
/// ```swift
/// QuitSheetView(model: sheet)
/// ```
struct QuitSheetView: View {
    /// The model whose reasons are shown.
    let model: QuitSheetModel

    /// The reasons and the two buttons.
    var body: some View {
        if case .asking(let content) = model.state {
            VStack(alignment: .leading, spacing: 14) {
                Text(BannerCopy.quitTitle)
                    .font(.title3)
                ForEach(content.reasons, id: \.code) { reason in
                    reasonRow(reason)
                }
                HStack {
                    Button {
                        model.quitAnyway()
                    } label: {
                        Text(BannerCopy.quitAnyway)
                    }
                    Spacer()
                    Button {
                        model.fix()
                    } label: {
                        Text(BannerCopy.quitFix)
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(24)
            .frame(width: 460)
        }
    }

    /// One reason with its accounts and its checkbox.
    private func reasonRow(_ reason: QuitReason) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(BannerCopy.delivery(reason.problem))
                .fixedSize(horizontal: false, vertical: true)
            ForEach(reason.accounts, id: \.account) { concern in
                Text(concern.name)
                    .foregroundStyle(.secondary)
            }
            Toggle(isOn: Binding(get: { reason.dontAskAgain }, set: { _ in model.toggleDontAskAgain(code: reason.code) })) {
                Text(BannerCopy.dontAskAgain)
            }
        }
    }
}
