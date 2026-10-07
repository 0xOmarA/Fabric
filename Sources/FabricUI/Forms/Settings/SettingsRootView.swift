package import FabricPresentation
internal import SwiftUI

/// The sentences of the Settings window's sidebar.
nonisolated package enum SettingsCopy {
    /// The name of a pane in the sidebar.
    package static func title(_ pane: SettingsPane) -> String {
        switch pane {
        case .accounts: "Accounts"
        case .notifications: "Notifications"
        case .security: "Security"
        case .appearance: "Appearance"
        case .media: "Media"
        case .calls: "Calls"
        case .storage: "Storage"
        case .advanced: "Advanced"
        }
    }

    /// The symbol of a pane in the sidebar.
    package static func symbol(_ pane: SettingsPane) -> String {
        switch pane {
        case .accounts: "person.crop.circle"
        case .notifications: "bell"
        case .security: "lock.shield"
        case .appearance: "paintbrush"
        case .media: "photo"
        case .calls: "phone"
        case .storage: "internaldrive"
        case .advanced: "gearshape.2"
        }
    }
}

/// The Settings window (ES 1.8.11): a sidebar of the panes and the pane `SettingsModel` names. Which pane is open
/// comes from the model, so a banner's button, a notification's link and the menu all land on the right pane; the
/// panes themselves are supplied by the composition root, so each is a view over its own subsystem's model.
///
/// ```swift
/// SettingsRootView(model: settings) { pane in AnyView(content(for: pane)) }
/// ```
struct SettingsRootView: View {
    /// The window's navigation.
    let model: SettingsModel
    /// The pane's content.
    let content: (SettingsPane) -> AnyView

    /// The sidebar and the pane.
    var body: some View {
        HStack(spacing: 0) {
            List(SettingsPane.allCases, id: \.self, selection: Binding(get: { model.pane }, set: { model.select($0) })) { pane in
                Label(SettingsCopy.title(pane), systemImage: SettingsCopy.symbol(pane))
                    .tag(pane)
            }
            .frame(width: 180)
            content(model.pane)
                .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minHeight: 420)
    }
}
