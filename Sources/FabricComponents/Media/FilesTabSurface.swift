package import AppKit

/// The measured Files header, footer and content field. The host supplies its controls and the current content.
package final class FilesTabSurface: TabContentFocusView {
    /// Resolves the Files field role in the current appearance.
    private let fill: (NSAppearance) -> NSColor
    /// Relays the content measure after the shell's own arrangement.
    package var contentResized: (CGFloat) -> Void = { _ in }
    /// The native switch and filter command.
    private let navigation: (segments: NSSegmentedControl, filter: NSButton, count: NSTextField)
    /// The status sentence and trailing action.
    private let footer: (status: NSTextField, action: NSButton)
    /// The scroll or collection group is the content at rest.
    private let body: NSView
    /// The current waiting, empty or error component.
    package weak var stateView: NSView? {
        didSet { needsLayout = true }
    }
    /// Whether `stateView` measures the whole tab rather than the content below the segments: an empty tab's words stand
    /// where every conversation tab's do (Pins' place, Slack's `states/071`), the segments and filter drawn over it.
    package var stateCoversTheTab = false {
        didSet { needsLayout = true }
    }

    /// Mounts the controls within the Files tab's measured field.
    package init(segments: NSSegmentedControl, filter: NSButton, count: NSTextField, body: NSView, status: NSTextField, action: NSButton,
                 fill: @escaping (NSAppearance) -> NSColor) {
        self.fill = fill
        self.navigation = (segments, filter, count)
        self.footer = (status, action)
        self.body = body
        super.init(frame: CGRect(origin: .zero, size: FileEntryMetrics.defaultTabSize))
        [segments, filter, count, body, status, action].forEach(addSubview)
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
        let top = metrics.tabHeader
        let inset = metrics.tabInset
        let gap = metrics.gap
        let filterSide = metrics.filterSide
        let labelHeight = metrics.lineHeight
        let (segments, filter, count) = navigation
        segments.sizeToFit()
        segments.frame.origin = CGPoint(x: inset, y: (top - segments.frame.height) / 2)
        filter.frame = CGRect(x: segments.frame.maxX + gap, y: (top - filterSide) / 2, width: filterSide, height: filterSide)
        let countX = (filter.isHidden ? segments.frame.maxX : filter.frame.maxX) + gap
        count.frame = CGRect(x: countX, y: (top - labelHeight) / 2, width: max(0, bounds.width - countX - inset), height: labelHeight)
        let (status, action) = footer
        let footerHeight = status.stringValue.isEmpty && action.isHidden ? 0 : metrics.tabFooter
        body.frame = CGRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top - footerHeight))
        stateView?.frame = stateCoversTheTab ? bounds : body.frame
        action.sizeToFit()
        action.frame.origin = CGPoint(x: max(0, bounds.width - inset - action.frame.width), y: body.frame.maxY + (footerHeight - action.frame.height) / 2)
        status.frame = CGRect(x: inset, y: body.frame.maxY + (footerHeight - labelHeight) / 2,
                              width: max(0, action.frame.minX - inset - gap), height: labelHeight)
        contentResized(body.frame.width)
    }
}

/// The Files collection's accessible group, with its complete list even when the native grid recycles its views.
package final class FileEntryAccessibilityGroup: NSView {
    /// The localized name of the list.
    private let name: String
    /// Every entry's accessibility element in the displayed order.
    package var itemElements: () -> [Any] = { [] }

    /// A named accessibility group for the file tiles or documents.
    package init(name: String) {
        self.name = name
        super.init(frame: .zero)
    }

    /// The collection label comes from its host.
    package required init?(coder: NSCoder) { nil }

    /// Supplies all children to the external accessibility client.
    override package func accessibilityChildren() -> [Any]? { itemElements() }

    /// A group is one accessible element itself.
    override package func isAccessibilityElement() -> Bool { true }

    /// AppKit's group role exposes all supplied children.
    override package func accessibilityRole() -> NSAccessibility.Role? { .group }

    /// The Files tab's localized name.
    override package func accessibilityLabel() -> String? { name }
}
