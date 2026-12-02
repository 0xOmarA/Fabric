package import FabricComponents
package import FabricCore
package import AppKit
package import FabricPresentation
package import SwiftUI
internal import FabricStrings

/// The shared window dimensions used by the Settings host and its composition.
package typealias SettingsColumnMetrics = SettingsWindowMetrics

/// A pane's rows as the composition hands them to the column.
package typealias SettingsPaneBody = AnyView

/// The display options' contrast the Settings window's SwiftUI draws with, following every change of the source (C-355:
/// no view of the window was told it, so each pane drew its standard inks under Increase Contrast, and Appearance never
/// said that a brought-in theme gives way to Fabric's high-contrast colours). Without a source it stays standard.
///
/// ```swift
/// let columns = SettingsColumnsController(model: settings, content: content, contrast: SettingsContrast(options: parts.displayOptions)) {}
/// ```
@MainActor
package final class SettingsContrast: Observable {
    /// The observation of `contrast`.
    private let registrar = ObservationRegistrar()
    /// The contrast now.
    private var stored: ContrastSetting
    /// The source's calls; its handler holds the follower weakly, so a window that closed leaves only a no-op.
    private var registration: DisplayOptionsRegistration?

    /// Follows `options`' contrast, standard while there is none.
    package init(options: DisplayOptionsSource?) {
        stored = options?.options.contrast ?? .standard
        registration = options?.observe { [weak self] changed in
            self?.set(changed.contrast)
        }
    }

    /// The display options' contrast.
    package var contrast: ContrastSetting {
        registrar.access(self, keyPath: \.contrast)
        return stored
    }

    /// Records `contrast` when it changed.
    private func set(_ contrast: ContrastSetting) {
        guard contrast != stored else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.contrast) { stored = contrast }
    }
}

/// `content` drawn in the Settings window's contrast, redrawn when it changes.
struct SettingsContrastRoot<Content: View>: View {
    /// The window's contrast.
    let contrast: SettingsContrast
    /// What draws in it.
    let content: Content

    /// `content` with the contrast in its environment.
    var body: some View {
        content.environment(\.fabricContrast, contrast.contrast)
    }
}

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
    /// The contrast the column and the window's header draw with.
    package let contrast: SettingsContrast
    /// Updates the title bar when the compact Back control appears or disappears.
    var showsBackChanged: () -> Void = {}
    /// Whether Back can reveal the list in place of the content column.
    private(set) var showsBack = false
    /// Whether the compact layout is showing the pane list.
    private var showsList = false
    /// Changes width to show two columns or one.
    private var navigationWidth: NSLayoutConstraint?
    /// The dialog hosting the compact list's keyboard focus.
    weak var hostWindow: NSWindow?

    /// The columns over `model` drawing `content` in `contrast`; Add Account… runs `addAccount`.
    package init(
        model: SettingsModel, content: SettingsColumnContent, contrast: SettingsContrast = SettingsContrast(options: nil), addAccount: @escaping () -> Void
    ) {
        list = SettingsPaneListController(model: model, addAccount: addAccount)
        self.contrast = contrast
        let hosting = NSHostingController(rootView: SettingsContrastRoot(contrast: contrast, content: SettingsColumnView(model: model, content: content)))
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
        let root = WindowFieldSurface.windowRoot(frame: SettingsWindowLayout.initialFrame) { appearance in
            FabricColor.resolved(.cardBackground, in: DesignAppearance(appearance)).color
        }
        addChild(list)
        addChild(column)
        navigationWidth = SettingsWindowLayout.installColumns(navigation: list.view, width: SettingsListMetrics.width, content: column.view, in: root)
        list.activateChoice = { [weak self] in self?.showSelectedPane() }
        view = root
    }

    /// Fits both columns where the pane has room for its controls, or one column in a narrow parent.
    override package func viewWillLayout() {
        super.viewWillLayout()
        fitColumns()
    }

    /// Shows the current destination in a narrow dialog.
    package func showSelectedPane() {
        let needsFocus = showsList && hostWindow?.firstResponder === list.table
        showsList = false
        fitColumns()
        if needsFocus {
            _ = hostWindow?.makeFirstResponder(nil)
            hostWindow?.selectNextKeyView(nil)
        }
    }

    /// Returns to the pane list in a narrow dialog.
    func showPaneList() {
        showsList = true
        fitColumns()
        _ = hostWindow?.makeFirstResponder(list.table)
    }

    /// Keeps the inactive column out of input and accessibility while its width is zero.
    private func fitColumns() {
        guard let navigationWidth else { return }
        let compact = view.bounds.width < 650
        let back = compact && !showsList
        navigationWidth.constant = compact ? (showsList ? max(0, view.bounds.width - SettingsListMetrics.selectionInset) : 0) : SettingsListMetrics.width
        list.view.isHidden = back
        column.view.isHidden = compact && showsList
        if showsBack != back {
            showsBack = back
            showsBackChanged()
        }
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
        SettingsPaneLayout(
            identity: SettingsColumnIdentity(row: pane.row, account: model.chosenAccount?.key),
            header: accountHeader(for: pane), notice: authenticationNotice, surface: colour(.cardBackground), separator: colour(.hairline)
        ) {
            content.pane(pane)
        }
    }

    /// Only the account pane supplies an account header and its tab controls.
    private func accountHeader(for pane: SettingsPane) -> SettingsAccountHeaderView? {
        if case .account = pane {
            return SettingsAccountHeaderView(model: model)
        }
        return nil
    }

    /// The authorization notice is pinned until the form no longer has to wait.
    private var authenticationNotice: PrefsBannerRow? {
        guard model.authenticationWaitsForForm else {
            return nil
        }
        return PrefsBannerRow(
            kind: .info, text: BannerText(title: SettingsCopy.authenticationWaitsForForm, body: ""),
            action: StateAction(title: SettingsCopy.showMainWindow) { model.showMainWindow?() }
        )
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
            Group { title(for: pane) }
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
            let identifier = SettingsAccountIdentifier(
                account.isGuest ? SettingsCopy.guest : account.userId.rawValue,
                server: account.isGuest ? nil : account.userId.server.rawValue, font: FabricFont.font(.prefsDescription))
            SettingsAccountIdentity(
                identifier: identifier, displayName: SettingsCopy.name(of: account), font: Self.titleFont,
                ink: Color(nsColor: FabricColor.color(.fixed(.bodyText)))
            ) { text in
                PrefsText(text, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
            }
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
    /// The text of the dialog header.
    var title = SettingsCopy.windowTitle
    /// Closes the window.
    let close: () -> Void
    /// Whether the close × can close the window: not while a sheet is over it, which must end first (C-183).
    var closeEnabled = true
    /// Returns to the pane list in the compact layout.
    var back: (() -> Void)?
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast

    /// The close ×.
    static var closeSymbol: SymbolUse { SymbolUse(.xmark, 16, .regular) }

    /// The header.
    var body: some View {
        FormTitleBar(style: .settings, surface: colour(.cardBackground), separator: colour(.hairline)) {
            HStack(spacing: FabricMetric[.space12]) {
                if let back {
                    Button(action: back) {
                        HStack(spacing: FabricMetric[.space4]) {
                            if let glyph = FabricSymbol.image(SymbolUse(.chevronLeft, FabricMetric[.space12], .semibold)) {
                                Image(nsImage: glyph).flipsForRightToLeftLayoutDirection(true).accessibilityHidden(true)
                            }
                            Text(SettingsCopy.windowTitle)
                        }
                    }
                        .accessibilityLabel(SettingsCopy.windowTitle)
                        .fixedSize()
                        .buttonStyle(PrefsPlainButtonStyle())
                        .disabled(!closeEnabled)
                }
                PrefsText(title, role: .prefsPaneTitle, colour: .fixed(.bodyText)).lineLimit(1)
            }
        } close: {
            FormTitleCloseButton(SettingsCopy.close, glyph: FabricSymbol.image(Self.closeSymbol) ?? NSImage(),
                                 ink: colour(.bodyText), style: PrefsPlainButtonStyle(), close: close)
            .disabled(!closeEnabled)
        }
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
    package static var headerHeight: CGFloat { SettingsWindowMetrics.headerHeight }

    /// The header, kept to redraw its close × as a sheet comes and goes.
    private var header: NSHostingView<AnyView>?
    /// Whether the close × is on: not while a sheet is over the window (C-183).
    private var closeEnabled = true
    /// Tracks pane changes, including deep links that keep the same compact width.
    private var headerFollower: FormFollower?
    /// Whether a sheet is over the window, as its notices said: from the one a sheet begins with, which can come before
    /// AppKit names it the window's attached sheet, to the one it ends with.
    package var sheetIsOver: Bool { !closeEnabled }
    /// The window's sheet notices.
    private var sheetObservations: [NotificationObservation] = []

    /// The header on top and the columns filling the rest.
    override package func loadView() {
        let root = NSView(frame: SettingsWindowLayout.initialFrame)
        let header = NSHostingView(rootView: headerView())
        header.sizingOptions = []
        self.header = header
        addChild(columns)
        columns.showsBackChanged = { [weak self] in self?.refreshHeader() }
        SettingsWindowLayout.installTitle(header, above: columns.view, in: root)
        view = root
        headerFollower = FormFollower(host: root) { [weak self] in self?.refreshHeader() }
    }

    /// Follows `window`'s sheets: while one is over it the header's close × is off, as the window refuses to close under
    /// it (a leave of the identity server still waiting for the server, C-183). Each notice says which way the sheet
    /// went: the one that a sheet begins can come before AppKit names it the window's attached sheet.
    package func followSheets(of window: NSWindow) {
        columns.hostWindow = window
        sheetObservations = [(NSWindow.willBeginSheetNotification, false), (NSWindow.didEndSheetNotification, true)].map { name, enabled in
            NotificationObservation(center: .default, names: [name], object: window, delivery: .duringPost) { [weak self] in
                self?.showClose(enabled: enabled)
            }
        }
    }

    /// Redraws the header's close × on or off.
    private func showClose(enabled: Bool) {
        closeEnabled = enabled
        refreshHeader()
    }

    /// Rebuilds the header after a nested sheet or compact navigation change.
    private func refreshHeader() {
        header?.rootView = headerView()
    }

    override package func updateViewConstraints() {
        headerFollower?.update()
        super.updateViewConstraints()
    }

    /// The header with its close × as it stands.
    private func headerView() -> AnyView {
        let close = close
        let pane = columns.list.model.pane
        let title = columns.showsBack ? SettingsCopy.title(pane) : SettingsCopy.windowTitle
        let header = SettingsModalHeader(title: title, close: { close() }, closeEnabled: closeEnabled,
                                         back: columns.showsBack ? { [weak columns] in columns?.showPaneList() } : nil)
            .environment(\.prefsPointerCursor, pointerCursor)
        return AnyView(SettingsContrastRoot(contrast: columns.contrast, content: header))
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
/// established; the lead's rules of 2026-11-13). The strip sits in a `NativeControlHost`, so its tabs' parent is the strip
/// that lists them, never SwiftUI's stand-in for the hosted view (K6).
struct SettingsTabRow: NSViewRepresentable {
    /// The chosen tab.
    let chosen: AccountSettingsTab
    /// Chooses a tab.
    let choose: (AccountSettingsTab) -> Void
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast
    /// The panel's cursor is shared by its SwiftUI and native controls.
    @Environment(\.prefsPointerCursor) private var pointerCursor
    /// SwiftUI's enabled environment applies to all tabs of this row.
    @Environment(\.isEnabled) private var isEnabled

    /// Creates the Settings variant without changing the form's navigation shortcuts.
    func makeNSView(context: Context) -> NativeControlHost<TabStripView> {
        let strip = TabStripView(style: TabStripStyle(
            font: FabricFont.font(size: 13, weight: .bold, design: .standard), spacing: SettingsColumnMetrics.tabGap,
            underlineGap: 7, underlineHeight: FabricMetric[.tabUnderline], underlineRadius: FabricMetric[.tabUnderlineRadius]
        ), colours: colours)
        strip.allowsArrowSelection = false
        strip.selectionFollowsHost = true
        strip.reach = .local
        return NativeControlHost(strip)
    }

    /// The account model provides the chosen tab while the kit paints and tracks its native controls.
    func updateNSView(_ host: NativeControlHost<TabStripView>, context: Context) {
        let strip = host.control
        let tabs = AccountSettingsTab.allCases
        let cursor = pointerCursor ?? PrefsPointer.common
        strip.pointerChanged = { inside, holder in
            if inside {
                cursor.follow(.pointingHand, holder: holder)
            } else {
                cursor.leave(holder: holder)
            }
        }
        strip.setColours(colours)
        let items = tabs.enumerated().map { index, tab in
            StripItem(id: String(index), title: SettingsCopy.tab(tab), isEnabled: isEnabled)
        }
        strip.show(items, selected: tabs.firstIndex(of: chosen).map { String($0) }) { id in
            if let index = Int(id), tabs.indices.contains(index) {
                choose(tabs[index])
            }
        }
        host.invalidateIntrinsicContentSize()
    }

    /// Intrinsic sizing follows the same type and inter-tab measurements as the current form.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NativeControlHost<TabStripView>, context: Context) -> CGSize? {
        nsView.control.intrinsicContentSize
    }

    /// Resolves the Settings tab's semantic ink and underline in the strip's own appearance.
    private func colours(in appearance: NSAppearance) -> TabStripColours {
        let appearance = DesignAppearance(appearance, contrast: contrast)
        return TabStripColours(rest: FabricColor.resolved(.metaText, in: appearance).color,
                               selected: FabricColor.resolved(.bodyText, in: appearance).color,
                               underline: FabricColor.resolved(.tabUnderline, in: appearance).color)
    }
}
