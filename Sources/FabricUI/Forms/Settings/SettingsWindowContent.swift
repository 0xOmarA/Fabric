internal import FabricCore
package import AppKit
package import FabricPresentation
package import SwiftUI

/// The geometry of the content column (3.24, "Pane layout").
nonisolated package enum SettingsColumnMetrics {
    /// The window's width, fixed.
    package static let windowWidth: CGFloat = 780
    /// The window's default height.
    package static let windowHeight: CGFloat = 640
    /// The window's least height.
    package static let minimumHeight: CGFloat = 480
    /// A pane header's height.
    package static let header: CGFloat = 52
    /// An account header's tab row.
    package static let tabRow: CGFloat = 34
    /// The column's side insets.
    package static let inset: CGFloat = 32
    /// The space above the first section.
    package static let top: CGFloat = 20
    /// The help button's inset from the column's trailing edge.
    package static let helpInset: CGFloat = 24
    /// The gap between account tabs.
    package static let tabGap: CGFloat = 24
}

/// What the content column draws for a pane: the composition supplies each pane's rows.
@MainActor
package struct SettingsColumnContent {
    /// The rows of `pane`.
    package let pane: (SettingsPane) -> AnyView
    /// Opens Fabric Help at an anchor.
    package let help: (String) -> Void

    /// Content of its parts.
    package init(pane: @escaping (SettingsPane) -> AnyView, help: @escaping (String) -> Void) {
        self.pane = pane
        self.help = help
    }
}

/// The Settings window's split (3.24): the system sidebar with the pane list, 220 pt, beside the opaque content column.
///
/// ```swift
/// let split = SettingsSplitController(model: settings, content: content) { openSignIn() }
/// window.contentViewController = split
/// ```
package final class SettingsSplitController: NSSplitViewController {
    /// The pane list.
    package let list: SettingsPaneListController
    /// The content column.
    package let column: NSViewController
    /// The sidebar's item.
    package let listItem: NSSplitViewItem
    /// The column's item.
    package let columnItem: NSSplitViewItem

    /// A split over `model` drawing `content`; Add Account… runs `addAccount`.
    package init(model: SettingsModel, content: SettingsColumnContent, addAccount: @escaping () -> Void) {
        list = SettingsPaneListController(model: model, addAccount: addAccount)
        let hosting = NSHostingController(rootView: SettingsColumnView(model: model, content: content))
        hosting.sizingOptions = []
        column = hosting
        listItem = NSSplitViewItem(sidebarWithViewController: list)
        columnItem = NSSplitViewItem(viewController: column)
        super.init(nibName: nil, bundle: nil)
        listItem.minimumThickness = SettingsListMetrics.width
        listItem.maximumThickness = SettingsListMetrics.width
        listItem.canCollapse = false
        listItem.allowsFullHeightLayout = true
        listItem.titlebarSeparatorStyle = .none
        columnItem.automaticallyAdjustsSafeAreaInsets = false
        columnItem.titlebarSeparatorStyle = .none
        columnItem.minimumThickness = SettingsColumnMetrics.windowWidth - SettingsListMetrics.width
        addSplitViewItem(listItem)
        addSplitViewItem(columnItem)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }
}

/// The content column: the pane's header with its title (and an account's tabs) and help button, a hairline, then the
/// pane's sections in a scroll view on opaque `cardBackground`.
struct SettingsColumnView: View {
    /// The window's navigation.
    let model: SettingsModel
    /// The panes' rows.
    let content: SettingsColumnContent
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast
    /// Whether motion is reduced.
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The column.
    var body: some View {
        let pane = model.pane
        VStack(alignment: .leading, spacing: 0) {
            SettingsHeaderView(model: model, help: content.help)
            Rectangle().fill(colour(.hairline)).frame(height: 1)
            ScrollView(.vertical) {
                content.pane(pane)
                    .frame(width: PreferencesRows.measure, alignment: .leading)
                    .padding(.leading, SettingsColumnMetrics.inset).padding(.top, SettingsColumnMetrics.top).padding(.bottom, SettingsColumnMetrics.inset)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(pane.row)
            .transition(.opacity)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: MotionToken.quick.seconds), value: pane.row)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(colour(.cardBackground))
        .ignoresSafeArea()
    }

    /// `role` in the display options' contrast.
    private func colour(_ role: ColourRole) -> Color {
        Color(nsColor: FabricColor.color(.fixed(role), contrast: contrast))
    }
}

/// A pane's header (3.24): the pane's name in `prefsPaneTitle` at the column's 32 pt inset, its baseline 34 pt below
/// the window top, and the system help button trailing; an account's header adds the user ID after the name and the
/// three tabs under it (3.24.2).
struct SettingsHeaderView: View {
    /// The window's navigation.
    let model: SettingsModel
    /// Opens Fabric Help at an anchor.
    let help: (String) -> Void

    /// The header.
    var body: some View {
        let pane = model.pane
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                title(for: pane)
                Spacer(minLength: 8)
                HelpLink { help(SettingsCopy.helpAnchor(pane)) }.accessibilityLabel(SettingsCopy.help)
            }
            .padding(.leading, SettingsColumnMetrics.inset).padding(.trailing, SettingsColumnMetrics.helpInset)
            .frame(height: SettingsColumnMetrics.header)
            if case .account(_, let tab) = pane {
                SettingsTabRow(chosen: tab) { model.selectTab($0) }
                    .padding(.leading, SettingsColumnMetrics.inset).frame(height: SettingsColumnMetrics.tabRow, alignment: .bottomLeading)
            }
        }
    }

    /// The pane's name, or an account's name and user ID.
    @ViewBuilder private func title(for pane: SettingsPane) -> some View {
        if case .account(let key, _) = pane, let account = model.accounts.first(where: { $0.key == key }) {
            PrefsText(SettingsCopy.name(of: account), role: .prefsPaneTitle, colour: .fixed(.bodyText)).lineLimit(1).truncationMode(.tail)
                .frame(minWidth: 160, alignment: .leading).layoutPriority(1).accessibilityAddTraits(.isHeader)
            PrefsText(account.isGuest ? SettingsCopy.guest : account.userId.rawValue, role: .prefsDescription, colour: .fixed(.metaText))
                .lineLimit(1).truncationMode(.middle)
        } else {
            PrefsText(SettingsCopy.title(pane), role: .prefsPaneTitle, colour: .fixed(.bodyText)).lineLimit(1).accessibilityAddTraits(.isHeader)
        }
    }
}

/// An account's tab row (3.24.2, as C35 draws a channel header's tabs): 13 pt Semibold, `metaText` and the chosen tab
/// `bodyText` over a 2 pt `tabUnderline`, 24 pt between tabs.
struct SettingsTabRow: View {
    /// The chosen tab.
    let chosen: AccountSettingsTab
    /// Chooses a tab.
    let choose: (AccountSettingsTab) -> Void
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast
    /// The colour scheme, for the theme's underline.
    @Environment(\.colorScheme) private var colorScheme

    /// The tabs.
    var body: some View {
        HStack(alignment: .bottom, spacing: SettingsColumnMetrics.tabGap) {
            ForEach(AccountSettingsTab.allCases, id: \.self) { tab in
                let selected = tab == chosen
                Button { choose(tab) } label: {
                    VStack(spacing: 7) {
                        Text(SettingsCopy.tab(tab)).font(Font(FabricFont.font(.sheetTab)))
                            .foregroundStyle(Color(nsColor: FabricColor.color(.fixed(selected ? .bodyText : .metaText), contrast: contrast)))
                        Rectangle().fill(selected ? Color(nsColor: FabricColor.color(.theme(.tabUnderline), contrast: contrast)) : Color.clear)
                            .frame(height: FabricMetric[.tabUnderline]).clipShape(RoundedRectangle(cornerRadius: FabricMetric[.tabUnderlineRadius]))
                    }
                    .fixedSize()
                }
                .buttonStyle(.plain)
                .accessibilityLabel(SettingsCopy.tab(tab))
                .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
            }
        }
        .accessibilityElement(children: .contain)
    }
}
