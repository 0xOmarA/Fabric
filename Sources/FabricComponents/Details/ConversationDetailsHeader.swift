public import AppKit

/// The measured title, actions and section strip in DESIGN §3.13.2.
nonisolated package enum ConversationDetailsHeaderMetrics {
    /// Slack's channel details modal width.
    package static let sheetWidth: CGFloat = 580
    /// The leading edge of the title, actions and sections.
    package static let inset: CGFloat = 28
    /// The sheet's Back and Close hit targets.
    package static let controlSide: CGFloat = 28
    /// The default height of the action pills.
    package static let pillHeight: CGFloat = 28
    /// Space between available header actions.
    package static let pillGap = PillActionMetrics.gap
    /// The title row, also used by a pushed page.
    package static let titleRow: CGFloat = 59.5
    /// The tab row, including the line underneath it.
    package static let tabRow: CGFloat = 40.25
    /// Vertical centre of the title and navigation controls.
    package static let titleCentre: CGFloat = 33.75
    /// The close target's side, larger than Back's.
    package static let closeSide: CGFloat = 36
    /// Vertical centre of the close target.
    package static let closeCentre: CGFloat = 38
    /// Measured distance from Close's centre to the trailing edge.
    package static let closeCentreInset: CGFloat = 38
    /// Measured gap between adjacent tab frames.
    package static let tabGap: CGFloat = 28
    /// The group or space picture in the title.
    package static let avatarSide: CGFloat = 28
    /// Vertical offset of a room glyph to align its ink with the title.
    package static let glyphLift: CGFloat = 0
    /// Horizontal adjustment for the system number glyph.
    package static let numberOffset: CGFloat = 0
    /// Horizontal adjustment for the filled padlock.
    package static let lockOffset: CGFloat = 1.5
    /// Distance from the leading edge to a public room title.
    package static let numberAdvance: CGFloat = 24
    /// Distance from the leading edge to a private room title.
    package static let lockAdvance: CGFloat = 20
    /// Space after the avatar or encryption badge.
    package static let titleItemGap: CGFloat = 8
    /// How far the Back target overhangs the content column.
    package static let backOverhang: CGFloat = 8
    /// Space between Back and the pushed title.
    package static let backGap: CGFloat = 6
    /// Minimum separation between title or badge and Close.
    package static let closeGap: CGFloat = 12
    /// Height of the encryption badge.
    package static let badgeHeight: CGFloat = 20
    /// Centre of tab titles from the top of their row.
    package static let tabCentre: CGFloat = 24.125
    /// How far a tab reacts above and below its title's centre: down to the strip's foot, where the underline lies, and
    /// as far up, so its title stays centred (B-118).
    package static var tabReach: CGFloat { tabRow - tabCentre }
    /// The hairline under the header and the radius of the tab underline.
    package static let hairline: CGFloat = 1
    /// The selected tab mark above the hairline.
    package static let underlineHeight: CGFloat = 2
}

/// A details header whose title decoration and optional controls describe the current page.
package struct ConversationDetailsHeaderContent {
    /// A fitted view supplied by the action or tab component.
    package struct Item {
        /// The native view the header arranges.
        package let view: NSView
        /// The content width reported by the action or tab.
        package let width: CGFloat

        /// Binds a view and its current measured width.
        package init(_ view: NSView, width: CGFloat) {
            self.view = view
            self.width = width
        }
    }

    /// The decoration and spacing before the title.
    package enum Leading {
        /// The Back action on a pushed page.
        case back(NSView)
        /// A picture of a space or group.
        case avatar(NSView)
        /// The number glyph or padlock.
        case roomGlyph(Item, height: CGFloat, isPublic: Bool)
    }

    /// The title's leading decoration or navigation action.
    package let leading: Leading
    /// The optional encryption badge and its fitted width.
    package let badge: Item?
    /// The available actions in visual order.
    package let pills: [Item]
    /// Sections in visual order.
    package let tabs: [Item]
    /// An index in the current section list.
    package let selectedTab: Int?

    /// Carries the available header controls for the current page.
    package init(leading: Leading, badge: Item? = nil, pills: [Item] = [], tabs: [Item] = [], selectedTab: Int? = nil) {
        self.leading = leading
        self.badge = badge
        self.pills = pills
        self.tabs = tabs
        self.selectedTab = selectedTab
    }

    /// The body sits below the title and whichever other rows are present.
    package static func height(hasPills: Bool, hasTabs: Bool) -> CGFloat {
        ConversationDetailsHeaderMetrics.titleRow
            + (hasPills ? ConversationDetailsHeaderMetrics.pillHeight : 0)
            + (hasTabs ? ConversationDetailsHeaderMetrics.tabRow : 0)
    }

    /// The header components visible in this mode.
    fileprivate var visibleViews: [NSView] {
        let decoration: NSView
        switch leading {
        case .back(let view), .avatar(let view): decoration = view
        case .roomGlyph(let item, _, _): decoration = item.view
        }
        return [decoration] + [badge?.view].compactMap { $0 } + pills.map(\.view) + tabs.map(\.view)
    }
}

/// The fixed composition of a conversation details title, actions and sections.
open class ConversationDetailsHeader: NSView {
    /// Short name for the sheet's measured dimensions.
    private typealias Metrics = ConversationDetailsHeaderMetrics

    /// The selection mark above the bottom rule.
    private let underline = CALayer()
    /// The separator between the header and body.
    private let hairline = CALayer()
    /// The sheet or destination title.
    private let titleField: NSTextField
    /// The native Close action.
    private let closeControl: NSView

    /// Creates the fixed header and installs its always visible controls.
    package init(title: NSTextField, close: NSView) {
        titleField = title
        closeControl = close
        super.init(frame: CGRect(origin: .zero, size: CGSize(width: Metrics.sheetWidth, height: Metrics.titleRow)))
        wantsLayer = true
        layer?.addSublayer(hairline)
        layer?.addSublayer(underline)
        underline.cornerRadius = Metrics.hairline
    }

    /// The header is assembled from native views in code.
    public required init?(coder: NSCoder) { nil }

    /// Top-leading placement follows the reading order of the sheet.
    override public var isFlipped: Bool { true }

    /// Places the supplied components and hides controls unavailable in the current mode.
    package func layoutHeader(_ content: ConversationDetailsHeaderContent, divider: NSColor, selection: NSColor) {
        let visible = Set(content.visibleViews.map(ObjectIdentifier.init))
        for view in subviews where view !== titleField && view !== closeControl {
            view.isHidden = !visible.contains(ObjectIdentifier(view))
        }

        let side = Metrics.closeSide
        let centre = Metrics.titleCentre
        closeControl.frame = CGRect(x: bounds.width - Metrics.closeCentreInset - side / 2, y: Metrics.closeCentre - side / 2, width: side, height: side)
        let x = placeLeading(content.leading)
        titleField.sizeToFit()
        let badgeWidth = content.badge.map { $0.width + Metrics.titleItemGap } ?? 0
        let titleWidth = min(titleField.frame.width, closeControl.frame.minX - Metrics.closeGap - x - badgeWidth)
        titleField.frame = CGRect(x: x, y: (centre - titleField.frame.height / 2).rounded(), width: max(titleWidth, 0), height: titleField.frame.height)
        if let badge = content.badge {
            badge.view.frame = CGRect(x: titleField.frame.maxX + Metrics.titleItemGap, y: centre - Metrics.badgeHeight / 2,
                                      width: badge.width, height: Metrics.badgeHeight)
        }

        let tabStart = placePills(content.pills)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        placeTabs(content.tabs, selected: content.selectedTab, top: tabStart)
        hairline.frame = CGRect(x: 0, y: bounds.height - Metrics.hairline, width: bounds.width, height: Metrics.hairline)
        hairline.backgroundColor = divider.cgColor
        underline.backgroundColor = selection.cgColor
        CATransaction.commit()
    }

    /// Fits the leading decoration and returns the point at which title text begins.
    private func placeLeading(_ leading: ConversationDetailsHeaderContent.Leading) -> CGFloat {
        let centre = Metrics.titleCentre
        let inset = Metrics.inset
        switch leading {
        case .back(let back):
            let side = Metrics.controlSide
            back.frame = CGRect(x: inset - Metrics.backOverhang, y: centre - side / 2, width: side, height: side)
            return back.frame.maxX + Metrics.backGap
        case .avatar(let avatar):
            let side = Metrics.avatarSide
            avatar.frame = CGRect(x: inset, y: centre - side / 2, width: side, height: side)
            return avatar.frame.maxX + Metrics.titleItemGap
        case .roomGlyph(let glyph, let height, let isPublic):
            let offset = isPublic ? Metrics.numberOffset : Metrics.lockOffset
            glyph.view.frame = CGRect(x: inset + offset, y: (centre - height / 2 - Metrics.glyphLift).rounded(), width: glyph.width, height: height)
            return inset + (isPublic ? Metrics.numberAdvance : Metrics.lockAdvance)
        }
    }

    /// Aligns the available actions and returns the top of the tab row.
    private func placePills(_ pills: [ConversationDetailsHeaderContent.Item]) -> CGFloat {
        var x = Metrics.inset
        for pill in pills {
            pill.view.frame = CGRect(x: x, y: Metrics.titleRow, width: pill.width, height: Metrics.pillHeight)
            x = pill.view.frame.maxX + Metrics.pillGap
        }
        return Metrics.titleRow + (pills.isEmpty ? 0 : Metrics.pillHeight)
    }

    /// Places the measured tab targets and moves the underline to the selected target.
    private func placeTabs(_ tabs: [ConversationDetailsHeaderContent.Item], selected: Int?, top: CGFloat) {
        var x = Metrics.inset
        underline.isHidden = true
        for (index, tab) in tabs.enumerated() {
            tab.view.frame = CGRect(x: x, y: top + Metrics.tabCentre - Metrics.tabReach, width: tab.width, height: 2 * Metrics.tabReach)
            if index == selected {
                underline.isHidden = false
                underline.frame = CGRect(x: x, y: bounds.height - Metrics.underlineHeight,
                                         width: tab.width, height: Metrics.underlineHeight)
            }
            x = tab.view.frame.maxX + Metrics.tabGap
        }
    }
}
