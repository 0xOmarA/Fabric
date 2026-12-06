internal import AppKit
internal import FabricComponents

/// A heading over a section of the Files tab's All view, with See all at the trailing side, as Slack's.
final class FilesSectionHeader: NSView, NSCollectionViewElement {
    /// The identifier the grid makes headers with.
    static let identifier = NSUserInterfaceItemIdentifier("fabric.files.sectionHeader")
    /// The header's height, the heading's line and the space round it.
    static let height: CGFloat = 36
    /// The heading's top inside the header.
    private static let top: CGFloat = 8
    /// The heading's line height.
    private static let lineHeight: CGFloat = 19.5
    /// The heading's and link's inset from the grid's edges.
    private static let inset = FileEntryMetrics.tabInset + 8

    /// The heading.
    let title = NSTextField(labelWithString: "")
    /// See all.
    let seeAll = LinkButton(title: MediaStrings.seeAll)
    /// What See all does.
    var onSeeAll: () -> Void = {}

    /// An empty header the grid configures.
    override init(frame: NSRect) {
        super.init(frame: frame)
        title.font = FabricFont.font(size: 13, weight: .bold, design: .standard)
        title.textColor = FabricColor.color(.filesSectionText)
        title.setAccessibilityRole(.staticText)
        seeAll.translatesAutoresizingMaskIntoConstraints = true
        seeAll.target = self
        seeAll.action = #selector(seeAllPressed)
        addSubview(title)
        addSubview(seeAll)
    }

    /// Headers are built in code only.
    required init?(coder: NSCoder) { nil }

    /// Lays out top-down.
    override var isFlipped: Bool { true }

    /// Places the heading at the leading side and See all at the trailing side.
    override func layout() {
        super.layout()
        let rightToLeft = userInterfaceLayoutDirection == .rightToLeft
        let link = seeAll.intrinsicContentSize
        let linkX = rightToLeft ? Self.inset : bounds.width - Self.inset - link.width
        seeAll.frame = CGRect(x: linkX, y: Self.top, width: link.width, height: Self.lineHeight)
        let titleWidth = max(bounds.width - 3 * Self.inset - link.width, 0)
        title.alignment = rightToLeft ? .right : .left
        title.frame = CGRect(x: rightToLeft ? bounds.width - Self.inset - titleWidth : Self.inset, y: Self.top, width: titleWidth, height: Self.lineHeight)
    }

    /// Redraws the heading's colour in the new appearance.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        title.textColor = FabricColor.color(.filesSectionText)
    }

    /// Shows only that section.
    @objc private func seeAllPressed() {
        onSeeAll()
    }
}
