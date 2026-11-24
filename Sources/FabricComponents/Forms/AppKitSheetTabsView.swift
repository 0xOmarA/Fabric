public import AppKit

/// A native sheet radio strip with a measured underline below the selected title.
open class AppKitSheetTabsView: NSView {
    /// The tabs, in order.
    package let tabs: [NSButton]
    /// The selected tab's index.
    package private(set) var selectedIndex: Int
    /// The underline.
    private let underline = CALayer()
    /// A sheet's underline resolves independently for inactive and key windows.
    package var isKeyAppearance = true {
        didSet { needsLayout = true }
    }
    /// The styled title's shared text attributes.
    private let titleAttributes: [NSAttributedString.Key: Any]
    /// Gap, line height and corner radius of the underline.
    private let geometry: (gap: CGFloat, thickness: CGFloat, radius: CGFloat)
    /// The tab's palette in its current appearance, including the key-state underline.
    private let colours: (NSAppearance, Bool) -> TabStripColours

    /// Installs the fixed C67 radio strip with the host's type and appearance roles.
    package init(
        titles: [String], selected: Int, titleAttributes: [NSAttributedString.Key: Any],
        geometry: (gap: CGFloat, thickness: CGFloat, radius: CGFloat),
        colours: @escaping (NSAppearance, Bool) -> TabStripColours
    ) {
        selectedIndex = selected
        self.titleAttributes = titleAttributes
        self.geometry = geometry
        self.colours = colours
        tabs = titles.map { NSButton(title: $0, target: nil, action: nil) }
        super.init(frame: CGRect(x: 0, y: 0, width: 400, height: 34))
        wantsLayer = true
        for (index, tab) in tabs.enumerated() {
            tab.isBordered = false
            tab.setButtonType(.radio)
            tab.imagePosition = .noImage
            tab.tag = index
            tab.target = self
            tab.action = #selector(choose(_:))
            tab.setAccessibilityRole(.radioButton)
            tab.cell?.setAccessibilityRole(.radioButton)
            addSubview(tab)
        }
        layer?.addSublayer(underline)
        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
    }

    /// Tabs are never decoded from archives.
    public required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override public var isFlipped: Bool {
        true
    }

    /// Selects the clicked tab.
    @objc private func choose(_ sender: NSButton) {
        select(sender.tag)
    }

    /// Selects tab `index`.
    package func select(_ index: Int) {
        guard tabs.indices.contains(index) else {
            return
        }
        selectedIndex = index
        needsLayout = true
    }

    /// ← and → move between tabs.
    override public func keyDown(with event: NSEvent) {
        switch event.specialKey {
        case .some(.leftArrow): select(selectedIndex - 1)
        case .some(.rightArrow): select(selectedIndex + 1)
        default: super.keyDown(with: event)
        }
    }

    /// Lays the tabs out again, which re-resolves their colours, in the appearance the tabs now draw in.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    /// Lays the tabs out 20 pt apart and draws the underline under the selected one.
    override public func layout() {
        super.layout()
        let palette = colours(effectiveAppearance, isKeyAppearance)
        var x: CGFloat = 0
        for (index, tab) in tabs.enumerated() {
            let selected = index == selectedIndex
            tab.state = selected ? .on : .off
            var attributes = titleAttributes
            attributes[.foregroundColor] = selected ? palette.selected : palette.rest
            tab.attributedTitle = NSAttributedString(string: tab.title, attributes: attributes)
            let width = tab.attributedTitle.size().width.rounded(.up)
            tab.frame = CGRect(x: x, y: 6, width: width, height: 20)
            x += width + geometry.gap
        }
        if tabs.indices.contains(selectedIndex) {
            let tab = tabs[selectedIndex]
            let thickness = geometry.thickness
            underline.frame = CGRect(x: tab.frame.minX, y: bounds.height - thickness, width: tab.frame.width, height: thickness)
            underline.cornerRadius = geometry.radius
            underline.backgroundColor = palette.underline.cgColor
        }
    }
}
