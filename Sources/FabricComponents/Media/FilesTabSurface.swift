package import AppKit

/// The measured Files header, footer and content field. The host supplies its controls and the current content.
package final class FilesTabSurface: TabContentFocusView {
    /// Resolves the Files field role in the current appearance.
    private let fill: (NSAppearance) -> NSColor
    /// Relays the content measure after the shell's own arrangement.
    package var contentResized: (CGFloat) -> Void = { _ in }
    /// The search field, the pills and the filter select.
    private let navigation: (search: NSView, pills: [NSView], select: NSView)
    /// The status sentence and trailing action.
    private let footer: (status: NSTextField, action: NSButton)
    /// The scroll or collection group is the content at rest.
    private let body: NSView
    /// The current waiting, empty or error component.
    package private(set) var stateView: NSView?
    /// Empty tabs measure the whole field. Search and filter controls remain in front of them.
    private var stateCoversTheTab: Bool { (stateView as? ContentStateView)?.statePlacement == .upperCard }

    /// Installs the replacement for the grid and keeps only that view active.
    package func showState(_ state: NSView?) {
        stateView?.removeFromSuperview()
        stateView = state
        body.isHidden = state != nil
        if let state { addSubview(state, positioned: stateCoversTheTab ? .below : .above, relativeTo: nil) }
        needsLayout = true
    }

    /// Mounts the controls within the Files tab's measured field.
    package init(search: NSView, pills: [NSView], select: NSView, body: NSView, status: NSTextField, action: NSButton,
                 fill: @escaping (NSAppearance) -> NSColor) {
        self.fill = fill
        self.navigation = (search, pills, select)
        self.footer = (status, action)
        self.body = body
        super.init(frame: CGRect(origin: .zero, size: FileEntryMetrics.defaultTabSize))
        ([search] + pills + [select, body, status, action]).forEach(addSubview)
        setAccessibilityElement(false)
    }

    /// The tab's controls are supplied by its host.
    package required init?(coder: NSCoder) { nil }

    /// Height grows downward from the header.
    override package var isFlipped: Bool { true }

    /// The solid field beneath the gallery.
    override package var isOpaque: Bool { true }

    /// Draws the resolved field colour.
    override package func draw(_ dirtyRect: NSRect) {
        fill(effectiveAppearance).setFill()
        dirtyRect.fill()
    }

    /// Places the content between the measured header and optional footer.
    override package func layout() {
        super.layout()
        let metrics = FileEntryMetrics.self
        var top = metrics.tabHeader
        let inset = metrics.tabInset
        let gap = metrics.gap
        let labelHeight = metrics.lineHeight
        let rightToLeft = userInterfaceLayoutDirection == .rightToLeft
        let (search, pills, select) = navigation
        search.frame = CGRect(x: inset, y: metrics.searchTop, width: max(0, bounds.width - 2 * inset), height: metrics.searchHeight)
        let selectWidth = (select as? CommandSelectView)?.measuredWidth ?? select.intrinsicContentSize.width
        let group = pills.reduce(CGFloat.zero) { $0 + $1.intrinsicContentSize.width + FilterPillMetrics.gap }
        let available = max(bounds.width - 2 * inset, 0)
        // Keep the category buttons in place across tabs. Borrow at most two points per
        // side from their padding before giving the filter its own line.
        let deficit = max(group + selectWidth - available, 0)
        let trim = min(4, ceil(deficit / CGFloat(max(pills.count, 1))))
        var x = inset
        for pill in pills {
            let width = pill.intrinsicContentSize.width - trim
            pill.frame = CGRect(x: rightToLeft ? bounds.width - x - width : x, y: metrics.pillTop, width: width, height: FilterPillMetrics.height)
            x += width + FilterPillMetrics.gap
        }
        let wrap = !select.isHidden && x + selectWidth > bounds.width - inset
        let extra = wrap ? FilterPillMetrics.height + FilterPillMetrics.gap : 0
        top += extra
        let width = min(selectWidth, available)
        select.frame = CGRect(x: rightToLeft != wrap ? inset : bounds.width - inset - width, y: metrics.pillTop + extra,
                              width: width, height: FilterPillMetrics.height)
        let (status, action) = footer
        let footerHeight = status.stringValue.isEmpty && action.isHidden ? 0 : metrics.tabFooter
        body.frame = CGRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top - footerHeight))
        stateView?.frame = stateCoversTheTab ? bounds : body.frame
        (stateView as? ContentStateView)?.reservedTop = stateCoversTheTab ? top : 0
        action.sizeToFit()
        action.frame.origin = CGPoint(x: max(0, bounds.width - inset - action.frame.width), y: body.frame.maxY + (footerHeight - action.frame.height) / 2)
        status.frame = CGRect(x: inset, y: body.frame.maxY + (footerHeight - labelHeight) / 2,
                              width: max(0, action.frame.minX - inset - gap), height: labelHeight)
        contentResized(body.frame.width)
    }
}

/// The Files collection's accessible group, with its complete list even when the native grid recycles its views.
package final class FileEntryAccessibilityGroup: ProgrammaticView {
    /// The localized name of the list.
    private let name: String
    /// Every entry's accessibility element in the displayed order.
    package var itemElements: () -> [Any] = { [] }

    /// A named accessibility group for the file tiles or documents.
    package init(name: String) {
        self.name = name
        super.init(frame: .zero)
    }

    /// Supplies all children to the external accessibility client.
    override package func accessibilityChildren() -> [Any]? { itemElements() }

    /// A group is one accessible element itself.
    override package func isAccessibilityElement() -> Bool { true }

    /// AppKit's group role exposes all supplied children.
    override package func accessibilityRole() -> NSAccessibility.Role? { .group }

    /// The Files tab's localized name.
    override package func accessibilityLabel() -> String? { name }
}
