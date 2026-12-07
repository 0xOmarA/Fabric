package import AppKit
package import SwiftUI

/// The Settings window's measured geometry (DESIGN.md 3.24).
nonisolated package enum SettingsWindowMetrics {
    /// Fixed window width: Slack's Preferences dialog.
    package static let windowWidth: CGFloat = 800
    /// Default window height, shrinking to the room Slack's overlay leaves in a shorter window.
    package static let windowHeight: CGFloat = 700
    /// The room Slack's dialog overlay keeps clear of the window's edges: its top bar above, its padding elsewhere.
    package static let overlayInsets = NSEdgeInsets(top: 41, left: 28, bottom: 28, right: 28)
    /// Least window height.
    package static let minimumHeight: CGFloat = 480
    /// Modal header height before the separator.
    package static var modalHeader: CGFloat { FormTitleBarStyle.settingsHeight }
    /// The close target's centre from the trailing edge.
    package static var closeCentre: CGFloat { FormTitleBarStyle.settingsCloseCentre }
    /// The close target's side.
    package static var closeTarget: CGFloat { FormTitleBarStyle.closeTarget }
    /// The separator under the modal or account header.
    package static let hairline: CGFloat = 1
    /// The complete modal header and separator.
    package static var headerHeight: CGFloat { modalHeader + hairline }
    /// The account's title line height.
    package static let accountTitle: CGFloat = 40
    /// The account's tab row height.
    package static let tabRow: CGFloat = 34
    /// The trailing inset, as Slack's panel padding.
    package static let inset: CGFloat = 28
    /// The column's leading inset from the pane list.
    package static let leadingInset: CGFloat = 28
    /// The space above the first section or a pinned notice, and under the last section.
    package static let top: CGFloat = 20
    /// The widest a pane's content runs: Slack's panel less its padding and scroller.
    package static let measure: CGFloat = 508
    /// From a legend to its first row, as Slack's.
    package static let headingGap: CGFloat = 7
    /// The space on each side of a section rule, as Slack's.
    package static let breakGap: CGFloat = 20
    /// The gap between account tabs.
    package static let tabGap: CGFloat = 24
}

/// The native window arrangement keeps the title pinned above a fixed-width navigation list and a flexible column.
package enum SettingsWindowLayout {
    /// The initial frame for either layer of the window.
    package static var initialFrame: CGRect {
        CGRect(origin: .zero, size: CGSize(width: SettingsWindowMetrics.windowWidth, height: SettingsWindowMetrics.windowHeight))
    }

    /// Fits the settings window, makes its full-height content surface transparent at the titlebar, and stores its frame.
    package static func configure(_ window: NSWindow, autosaveName: NSWindow.FrameAutosaveName) {
        window.styleMask = [.titled, .closable, .resizable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.toolbar = nil
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.fullScreenNone)
        let width = SettingsWindowMetrics.windowWidth
        window.contentMinSize = NSSize(width: width, height: SettingsWindowMetrics.minimumHeight)
        window.contentMaxSize = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        window.setContentSize(NSSize(width: width, height: SettingsWindowMetrics.windowHeight))
        window.setFrameAutosaveName(autosaveName)
        hideWindowButtons(of: window)
        window.standardWindowButton(.miniaturizeButton)?.isEnabled = false
        window.standardWindowButton(.zoomButton)?.isEnabled = false
    }

    /// Keeps only the modal header's close control when AppKit adds its titlebar controls again.
    package static func hideWindowButtons(of window: NSWindow) {
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            if let shown = window.standardWindowButton(button) {
                shown.isHidden = true
                shown.removeFromSuperview()
            }
        }
    }

    /// Pins the title to the top and fills the space below with the supplied columns.
    package static func installTitle(_ title: NSView, above columns: NSView, in root: NSView) {
        attach([columns, title], to: root)
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: root.topAnchor),
            title.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            title.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            title.heightAnchor.constraint(equalToConstant: SettingsWindowMetrics.headerHeight),
            columns.topAnchor.constraint(equalTo: title.bottomAnchor),
            columns.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            columns.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            columns.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])
    }

    /// Gives navigation its measured width and lets content fill the remaining column.
    @discardableResult
    package static func installColumns(navigation: NSView, width: CGFloat, content: NSView, in root: NSView) -> NSLayoutConstraint {
        attach([navigation, content], to: root)
        let navigationWidth = navigation.widthAnchor.constraint(equalToConstant: width)
        NSLayoutConstraint.activate([
            navigation.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            navigation.topAnchor.constraint(equalTo: root.topAnchor),
            navigation.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            navigationWidth,
            content.leadingAnchor.constraint(equalTo: navigation.trailingAnchor),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            content.topAnchor.constraint(equalTo: root.topAnchor),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])
        return navigationWidth
    }

    /// Installs the supplied views in drawing order before applying constraints.
    private static func attach(_ views: [NSView], to root: NSView) {
        for view in views {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
    }
}

/// The Settings pane keeps the active header and notice pinned while sections scroll at the Settings measure.
package struct SettingsPaneLayout<Identity: Hashable, Header: View, Notice: View, Content: View>: View {
    /// Changes when a different pane or account needs fresh scrolling and local state.
    private let identity: Identity
    /// The optional account header.
    private let header: Header?
    /// A notice pinned above the pane's scroll view.
    private let notice: Notice?
    /// The current pane's rows.
    private let content: Content
    /// The column's opaque colour.
    private let surface: Color
    /// The rule drawn only under an account header.
    private let separator: Color

    /// Lays out the current pane in the Settings window.
    package init(
        identity: Identity, header: Header?, notice: Notice?, surface: Color, separator: Color,
        @ViewBuilder content: () -> Content
    ) {
        self.identity = identity
        self.header = header
        self.notice = notice
        self.content = content()
        self.surface = surface
        self.separator = separator
    }

    /// The account header and notice stay above the independently scrolling form.
    package var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let header {
                header
                Rectangle().fill(separator).frame(height: SettingsWindowMetrics.hairline)
                    .padding(.leading, SettingsWindowMetrics.leadingInset).padding(.trailing, SettingsWindowMetrics.inset)
            }
            if let notice {
                measure(notice)
            }
            ScrollView(.vertical) {
                measure(content)
                    .padding(.bottom, SettingsWindowMetrics.top)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(SlackScrollerInstaller(tracked: true))
            }
            .id(identity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(surface)
        .ignoresSafeArea()
        .environment(\.formMeasure, SettingsWindowMetrics.measure)
        .environment(\.formBreakGap, SettingsWindowMetrics.breakGap)
        .environment(\.formHeadingGap, SettingsWindowMetrics.headingGap)
    }

    /// Notices and the form start at the same leading edge and use the same content width.
    private func measure(_ view: some View) -> some View {
        view.frame(minWidth: 0, maxWidth: SettingsWindowMetrics.measure, alignment: .leading)
            .padding(.leading, SettingsWindowMetrics.leadingInset).padding(.top, SettingsWindowMetrics.top)
            .padding(.trailing, SettingsWindowMetrics.inset)
    }
}

/// Gives the SwiftUI scroll view it sits in Slack's scroller: Preferences' tracked one, or the overlay one elsewhere.
package struct SlackScrollerInstaller: NSViewRepresentable {
    /// Whether the scroller draws Preferences' always-shown track.
    private let tracked: Bool

    /// A probe installing the overlay scroller, or the tracked one.
    package init(tracked: Bool = false) {
        self.tracked = tracked
    }

    /// A blank probe.
    package func makeNSView(context: Context) -> SlackScrollerProbe {
        SlackScrollerProbe(tracked: tracked)
    }

    /// Installs the scroller once the probe is in its scroll view.
    package func updateNSView(_ view: SlackScrollerProbe, context: Context) {
        view.install()
        DispatchQueue.main.async {
            view.install()
        }
    }
}

/// A blank view that gives the scroll view it lands in Slack's scroller as it arrives, so a new pane's first frame
/// never shows AppKit's own.
package final class SlackScrollerProbe: NSView {
    /// Whether the scroller draws Preferences' always-shown track.
    private let tracked: Bool

    /// A probe installing the overlay scroller, or the tracked one.
    init(tracked: Bool) {
        self.tracked = tracked
        super.init(frame: .zero)
    }

    /// Built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Installs the scroller in the scroll view the probe now sits in, if any.
    func install() {
        SlackScroller.install(in: enclosingScrollView, tracked: tracked)
    }

    /// The probe reached its scroll view: the scroller goes in before the pane draws.
    override package func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        install()
    }

    /// The probe reached a window, its scroll view with it.
    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        install()
    }
}
