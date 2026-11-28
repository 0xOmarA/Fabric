internal import FabricComponents
internal import FabricPresentation
package import SwiftUI

/// The progress and result of an encryption action begun from a sheet over the main window (Set Up Recovery… from the
/// foot's reminder, Enter Recovery Key…, Import Keys…): the same strip Privacy & Security shows, in a sheet of the
/// window where the action began, so a new recovery key shows there with Copy, Save to File…, its last group and I
/// Saved It, and nothing ends in another window (C-429: the key appeared mid-page in a separate Settings window). The
/// sheet closes once the action's model is back at rest (Done, Later, I Saved It); its close answers as the strip's
/// own Cancel or Done would, and is not offered while the action runs.
package struct EncryptionProgressSheet: View {
    /// The running action's model.
    let actions: SecurityActionModel
    /// The title of the sheet the action began in.
    let title: String
    /// Takes the sheet down.
    let close: () -> Void

    /// The sheet for `actions`, begun in the sheet titled `title`.
    package init(actions: SecurityActionModel, title: String, close: @escaping () -> Void) {
        self.actions = actions
        self.title = title
        self.close = close
    }

    /// The strip in Slack's dialog.
    package var body: some View {
        let status = EncryptionStatus(actions.state)
        FormSheet(Self.title(status, begun: title), allowsClose: !status.isBusy, close: finish) {
            EncryptionStatusStrip(status: status, actions: actions)
        } footer: {
            EmptyView()
        }
        .onChange(of: actions.state == .idle) { _, idle in
            if idle {
                close()
            }
        }
    }

    /// "Your recovery key" over a new key, otherwise the title of the sheet the action began in.
    static func title(_ status: EncryptionStatus, begun: String) -> String {
        if case .finished(_, _, let key?, _) = status, !key.isEmpty {
            return SecurityCopy.recoveryKeyShownTitle
        }
        return begun
    }

    /// The close: declines a confirmation, leaves a result (a shown key stays kept, as Later leaves it), then closes.
    private func finish() {
        if case .confirming = actions.state {
            actions.decline()
        } else {
            actions.dismiss()
        }
        close()
    }
}
