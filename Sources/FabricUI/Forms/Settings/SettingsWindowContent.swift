package import FabricCore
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
    /// The modal header's height above its hairline: Slack's Preferences header measures 76 pt to its 1 pt hairline
    /// (`preferences/003`).
    package static let modalHeader: CGFloat = 76
    /// The modal title's leading inset (Slack's "Preferences" starts 28 pt in).
    package static let modalTitleInset: CGFloat = 28
    /// The close ×'s centre from the window's trailing edge (Slack's sits 38 pt in, centred on the title).
    package static let closeCentre: CGFloat = 38
    /// The close ×'s target side.
    package static let closeTarget: CGFloat = 28
    /// An account header's name line.
    package static let accountTitle: CGFloat = 40
    /// An account header's tab row.
    package static let tabRow: CGFloat = 34
    /// The column's trailing inset, and the space under its last section.
    package static let inset: CGFloat = 32
    /// The column's leading inset from the pane list's end: Slack's section titles' first ink sits 250 pt from the
    /// modal's leading edge (`preferences/003`, 500 px at 2x), 29 pt after its list's 221 pt; a label's own side bearing
    /// takes the other half point.
    package static let leadingInset: CGFloat = 28.5
    /// The space above the first section, so its title's cap sits 28 pt under the modal header's hairline as Slack's
    /// first section does.
    package static let top: CGFloat = 24
    /// The gap between account tabs.
    package static let tabGap: CGFloat = 24
}

/// A pane's rows as the composition hands them to the column.
package typealias SettingsPaneBody = AnyView

/// What the content column draws for a pane: the composition supplies each pane's rows. Fabric ships no help book, so
/// the header has no help button until one exists (owner decision 15: a control that cannot work is left out).
@MainActor
package struct SettingsColumnContent {
    /// The rows of `pane`.
    package let pane: (SettingsPane) -> AnyView

    /// Content of its parts.
    package init(pane: @escaping (SettingsPane) -> AnyView) {
        self.pane = pane
    }
}

/// The Settings window's two columns (3.24): the pane list, 221 pt, beside the content column, both flat on one
/// `cardBackground` surface as Slack's Preferences draws them, with no system sidebar, material, divider or shadow
/// between them.
///
/// ```swift
/// let columns = SettingsColumnsController(model: settings, content: content) { openSignIn() }
/// window.contentViewController = SettingsModalController(columns: columns) { window.close() }
/// ```
package final class SettingsColumnsController: NSViewController {
    /// The pane list.
    package let list: SettingsPaneListController
    /// The content column.
    package let column: NSViewController

    /// The columns over `model` drawing `content`; Add Account… runs `addAccount`.
    package init(model: SettingsModel, content: SettingsColumnContent, addAccount: @escaping () -> Void) {
        list = SettingsPaneListController(model: model, addAccount: addAccount)
        let hosting = NSHostingController(rootView: SettingsColumnView(model: model, content: content))
        hosting.sizingOptions = []
        column = hosting
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The surface with the list at its leading edge and the column filling the rest.
    override package func loadView() {
        let root = SettingsSurfaceView(frame: NSRect(x: 0, y: 0, width: SettingsColumnMetrics.windowWidth, height: SettingsColumnMetrics.windowHeight))
        addChild(list)
        addChild(column)
        let listView = list.view
        let columnView = column.view
        for part in [listView, columnView] {
            part.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(part)
        }
        NSLayoutConstraint.activate([
            listView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            listView.topAnchor.constraint(equalTo: root.topAnchor),
            listView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            listView.widthAnchor.constraint(equalToConstant: SettingsListMetrics.width),
            columnView.leadingAnchor.constraint(equalTo: listView.trailingAnchor),
            columnView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            columnView.topAnchor.constraint(equalTo: root.topAnchor),
            columnView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
    }
}

/// The opaque `cardBackground` both columns sit on.
final class SettingsSurfaceView: NSView {
    /// The surface covers its bounds.
    override var isOpaque: Bool {
        true
    }

    /// Nothing on the surface blends with what is behind the window.
    override var allowsVibrancy: Bool {
        false
    }

    /// The surface's fill.
    override func draw(_ dirtyRect: NSRect) {
        FabricColor.color(.cardBackground).setFill()
        dirtyRect.fill()
    }
}

/// The content column: an account's header (its name, user ID and tabs over a hairline), then the pane's sections in a
/// scroll view on opaque `cardBackground`. The other panes have no header of their own: the window's modal header
/// names the window, as Slack's Preferences does, and the sections start under it.
struct SettingsColumnView: View {
    /// The window's navigation.
    let model: SettingsModel
    /// The panes' rows.
    let content: SettingsColumnContent
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast

    /// The column.
    var body: some View {
        let pane = model.pane
        VStack(alignment: .leading, spacing: 0) {
            if case .account = pane {
                SettingsAccountHeaderView(model: model)
                Rectangle().fill(colour(.hairline)).frame(height: 1).padding(.leading, SettingsColumnMetrics.leadingInset)
                    .padding(.trailing, SettingsColumnMetrics.inset)
            }
            if model.authenticationWaitsForForm {
                PrefsBannerRow(
                    kind: .info, text: BannerText(title: SettingsCopy.authenticationWaitsForForm, body: ""),
                    action: StateAction(title: SettingsCopy.showMainWindow) { model.showMainWindow?() }
                )
                .frame(width: PreferencesRows.measure, alignment: .leading)
                .padding(.leading, SettingsColumnMetrics.leadingInset).padding(.top, SettingsColumnMetrics.top)
            }
            ScrollView(.vertical) {
                content.pane(pane)
                    .frame(width: PreferencesRows.measure, alignment: .leading)
                    .padding(.leading, SettingsColumnMetrics.leadingInset).padding(.top, SettingsColumnMetrics.top).padding(.bottom, SettingsColumnMetrics.inset)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(SettingsColumnIdentity(row: pane.row, account: model.chosenAccount?.key))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(colour(.cardBackground))
        .ignoresSafeArea()
    }

    /// `role` in the display options' contrast.
    private func colour(_ role: ColourRole) -> Color {
        Color(nsColor: FabricColor.color(.fixed(role), contrast: contrast))
    }
}

/// The content column's identity: its row and the window's chosen account, so a pane drawn for another account (the
/// Account pop-up's choice, or the next account once the chosen one left) is a new view whose state and sheets start
/// empty, never the state of the account shown before.
package struct SettingsColumnIdentity: Hashable, Sendable {
    /// The pane list's row.
    package let row: SettingsPaneRow
    /// The window's chosen account, if any.
    package let account: AccountKey?

    /// The identity of `row` drawn for `account`.
    package init(row: SettingsPaneRow, account: AccountKey?) {
        self.row = row
        self.account = account
    }
}

/// An account pane's header (3.24.2), which Slack's Preferences has no counterpart for, drawn in its section type: the
/// account's name in 18 pt Bold (Slack's "Messaging defaults") with the user ID after it in `prefsDescription`, then the
/// three tabs in Slack's tab look (`preferences/026`'s "Slack themes").
struct SettingsAccountHeaderView: View {
    /// The window's navigation.
    let model: SettingsModel

    /// The header.
    var body: some View {
        let pane = model.pane
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                title(for: pane)
                Spacer(minLength: 8)
            }
            .padding(.leading, SettingsColumnMetrics.leadingInset).padding(.trailing, SettingsColumnMetrics.inset)
            .frame(height: SettingsColumnMetrics.accountTitle, alignment: .bottom)
            if case .account(_, let tab) = pane {
                SettingsTabRow(chosen: tab) { model.selectTab($0) }
                    .padding(.leading, SettingsColumnMetrics.leadingInset).frame(height: SettingsColumnMetrics.tabRow, alignment: .bottomLeading)
            }
        }
    }

    /// The account's name and user ID.
    @ViewBuilder private func title(for pane: SettingsPane) -> some View {
        if case .account(let key, _) = pane, let account = model.accounts.first(where: { $0.key == key }) {
            Text(SettingsCopy.name(of: account)).font(Font(SettingsAccountHeaderView.titleFont))
                .foregroundStyle(Color(nsColor: FabricColor.color(.fixed(.bodyText)))).lineLimit(1).truncationMode(.tail)
                .layoutPriority(1).accessibilityAddTraits(.isHeader)
            PrefsText(account.isGuest ? SettingsCopy.guest : account.userId.rawValue, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
                .lineLimit(1).truncationMode(.middle)
        }
    }

    /// The name's font: Slack's 18 pt Bold section title.
    static var titleFont: NSFont {
        FabricFont.font(size: 18, weight: .bold, design: .standard)
    }
}

/// The Settings window's header across its whole width, as Slack's Preferences modal draws it (`preferences/003`,
/// `004`): the window's name in 22/28 Black 28 pt in, the close × centred on it 38 pt from the trailing edge, and a
/// 1 pt `hairline` under the 76 pt header. Settings has no window chrome of its own; the × closes the window as ⌘W does,
/// and shows Slack's grey chip while the pointer is over it (`preferences/025`, `PrefsPlainButtonStyle`).
struct SettingsModalHeader: View {
    /// Closes the window.
    let close: () -> Void
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast

    /// The close ×.
    static var closeSymbol: SymbolUse { SymbolUse(.xmark, 16, .regular) }

    /// The header.
    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                PrefsText(SettingsCopy.windowTitle, role: .prefsPaneTitle, colour: .fixed(.bodyText)).lineLimit(1).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button(action: close) {
                    Image(nsImage: FabricSymbol.image(Self.closeSymbol) ?? NSImage()).renderingMode(.template)
                        .foregroundStyle(colour(.bodyText))
                        .frame(width: SettingsColumnMetrics.closeTarget, height: SettingsColumnMetrics.closeTarget).contentShape(Rectangle())
                }
                .buttonStyle(PrefsPlainButtonStyle()).accessibilityLabel(SettingsCopy.close).help(SettingsCopy.close)
            }
            .padding(.leading, SettingsColumnMetrics.modalTitleInset)
            .padding(.trailing, SettingsColumnMetrics.closeCentre - SettingsColumnMetrics.closeTarget / 2)
            .frame(height: SettingsColumnMetrics.modalHeader)
            Rectangle().fill(colour(.hairline)).frame(height: 1)
        }
        .background(colour(.cardBackground))
        .ignoresSafeArea()
    }

    /// `role` in the display options' contrast.
    private func colour(_ role: ColourRole) -> Color {
        Color(nsColor: FabricColor.color(.fixed(role), contrast: contrast))
    }
}

/// The Settings window's content (3.24): the modal header across the whole width over the pane list and the content
/// column. Escape closes the window, as it closes Slack's Preferences.
///
/// ```swift
/// window.contentViewController = SettingsModalController(columns: columns) { window.close() }
/// ```
package final class SettingsModalController: NSViewController {
    /// The columns under the header.
    package let columns: SettingsColumnsController
    /// Closes the window.
    private let close: () -> Void
    /// Runs after each layout of the content: the window's owner hides the window buttons again there, since AppKit
    /// puts them back when it lays its titlebar out anew.
    package var didLayout: () -> Void = {}
    /// The cursor the header's close × shows its pointer through: a test's recorder, or nil for the button's own
    /// (`PrefsPointer`). Read when the view loads.
    package var pointerCursor: PointerCursor?

    /// The header over `columns`; the close × and Escape run `close`.
    package init(columns: SettingsColumnsController, close: @escaping () -> Void) {
        self.columns = columns
        self.close = close
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The header's height with its hairline.
    package static var headerHeight: CGFloat { SettingsColumnMetrics.modalHeader + 1 }

    /// The header on top and the columns filling the rest.
    override package func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: SettingsColumnMetrics.windowWidth, height: SettingsColumnMetrics.windowHeight))
        let close = close
        let header = NSHostingView(rootView: SettingsModalHeader(close: { close() }).environment(\.prefsPointerCursor, pointerCursor))
        header.sizingOptions = []
        header.translatesAutoresizingMaskIntoConstraints = false
        addChild(columns)
        let body = columns.view
        body.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(body)
        root.addSubview(header)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: Self.headerHeight),
            body.topAnchor.constraint(equalTo: header.bottomAnchor),
            body.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            body.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
    }

    /// Escape closes the window.
    override package func cancelOperation(_ sender: Any?) {
        close()
    }

    /// Tells the window's owner the content was laid out.
    override package func viewDidLayout() {
        super.viewDidLayout()
        didLayout()
    }
}

/// An account's tab row (3.24.2, as Slack draws its Preferences and details tabs, `preferences/026`'s "Slack themes",
/// `channel-management/021`'s "About"): 13 pt Bold, `metaText` and the chosen tab `bodyText` over a 2 pt
/// `tabUnderline`, 24 pt between tabs. A tab shows the pointing hand and no hover look (Slack's tab hover is not
/// established; the lead's rules of 2026-11-13).
struct SettingsTabRow: View {
    /// The chosen tab.
    let chosen: AccountSettingsTab
    /// Chooses a tab.
    let choose: (AccountSettingsTab) -> Void
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast
    /// The colour scheme, for the theme's underline.
    @Environment(\.colorScheme) private var colorScheme

    /// A tab's title: Slack's 13 pt Bold.
    static var font: NSFont {
        FabricFont.font(size: 13, weight: .bold, design: .standard)
    }

    /// The tabs.
    var body: some View {
        HStack(alignment: .bottom, spacing: SettingsColumnMetrics.tabGap) {
            ForEach(AccountSettingsTab.allCases, id: \.self) { tab in
                let selected = tab == chosen
                Button { choose(tab) } label: {
                    VStack(spacing: 7) {
                        Text(SettingsCopy.tab(tab)).font(Font(Self.font))
                            .foregroundStyle(Color(nsColor: FabricColor.color(.fixed(selected ? .bodyText : .metaText), contrast: contrast)))
                        Rectangle().fill(selected ? Color(nsColor: FabricColor.color(.theme(.tabUnderline), contrast: contrast)) : Color.clear)
                            .frame(height: FabricMetric[.tabUnderline]).clipShape(RoundedRectangle(cornerRadius: FabricMetric[.tabUnderlineRadius]))
                    }
                    .fixedSize()
                }
                .buttonStyle(.plain)
                .prefsPointer()
                .accessibilityLabel(SettingsCopy.tab(tab))
                .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
            }
        }
        .accessibilityElement(children: .contain)
    }
}
