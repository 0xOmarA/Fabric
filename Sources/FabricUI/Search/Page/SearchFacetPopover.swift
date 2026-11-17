package import AppKit
internal import FabricCore
package import FabricPresentation
package import FabricSearch
internal import FabricStrings

/// The From and In popovers of the results page (DESIGN.md 3.6.8.3, S13; Slack's `search/036` and `search/038`): 260
/// pt wide under the chip, a search field at the top ("e.g. Ava Chen", "e.g. #design-review"), then "Recent" and
/// "Suggestions" sections of 26 pt rows, each a checkbox, an 18 pt avatar or glyph and the name. Checking a row applies
/// at once and the popover stays open; several checked are ORed (Q5). It is drawn in the page, over the results, as a
/// floating card: the page's tests and renders reach it, and Escape or a click outside closes it.
package final class SearchFacetPopover: NSView, NSTextFieldDelegate {
    /// Its width.
    package static let width: CGFloat = 260
    /// A row's height.
    package static let rowHeight: CGFloat = 26
    /// The most rows shown.
    package static let mostRows = 10
    /// What it chooses.
    package let facet: SearchFilterFacet
    /// The modifier its rows write.
    package let modifier: SearchModifier
    /// The search field.
    package let field = NSTextField()
    /// The rows shown, in order.
    package private(set) var rows: [SearchFacetRow] = []
    /// The section headers shown.
    package private(set) var headers: [NSTextField] = []
    /// Told the field's text changed.
    var typed: (String) -> Void = { _ in }
    /// Told a row was checked or unchecked.
    var checked: (String, Bool) -> Void = { _, _ in }

    /// A popover choosing `facet`, writing `modifier`.
    package init(facet: SearchFilterFacet, modifier: SearchModifier) {
        self.facet = facet
        self.modifier = modifier
        super.init(frame: CGRect(x: 0, y: 0, width: Self.width, height: 100))
        wantsLayer = true
        shadow = MenuCardLayout.shadow()
        field.placeholderString = facet == .people ? L10n.searchPageFromPlaceholder() : L10n.searchPageInPlaceholder()
        field.font = FabricFont.font(size: 13, weight: .regular, design: .standard)
        field.bezelStyle = .roundedBezel
        field.delegate = self
        field.setVoiceOverLabel(field.placeholderString)
        addSubview(field)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(facet == .people ? L10n.searchPageFrom() : L10n.searchPageIn())
    }

    /// Popovers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Shows `values`, recent ones first under "Recent", the rest under "Suggestions", each checked when `chosen` holds
    /// its value.
    package func show(_ values: [SearchFacetValue], chosen: Set<String>) {
        rows.forEach { $0.removeFromSuperview() }
        headers.forEach { $0.removeFromSuperview() }
        rows = []
        headers = []
        let recent = values.filter(\.recent)
        let rest = values.filter { !$0.recent }
        for (title, group) in [(L10n.searchPageRecent(), recent), (L10n.searchPageSuggestions(), rest)] where !group.isEmpty {
            let header = searchLabel(FabricFont.font(size: 12, weight: .semibold, design: .standard))
            header.stringValue = title
            header.textColor = FabricColor.color(.metaText)
            header.setVoiceOverRole(.staticText)
            addSubview(header)
            headers.append(header)
            for value in group.prefix(Self.mostRows - rows.count) {
                let row = SearchFacetRow(value: value, checked: chosen.contains(value.value))
                row.toggled = { [weak self] value, on in self?.checked(value, on) }
                addSubview(row)
                rows.append(row)
            }
        }
        frame.size.height = fittingHeight
        needsLayout = true
    }

    /// The height of the field, the headers and the rows.
    private var fittingHeight: CGFloat {
        10 + 28 + 6 + CGFloat(headers.count) * 24 + CGFloat(rows.count) * Self.rowHeight + 8
    }

    /// Places the field, the headers and the rows.
    override package func layout() {
        super.layout()
        field.frame = CGRect(x: 10, y: 10, width: bounds.width - 20, height: 28)
        var y: CGFloat = 44
        var rowIndex = 0
        let recentCount = rows.filter(\.value.recent).count
        for (index, header) in headers.enumerated() {
            header.frame = CGRect(x: 12, y: y + 4, width: bounds.width - 24, height: 16)
            y += 24
            let count = index == 0 && recentCount > 0 ? recentCount : rows.count - rowIndex
            for row in rows[rowIndex..<min(rowIndex + count, rows.count)] {
                row.frame = CGRect(x: 0, y: y, width: bounds.width, height: Self.rowHeight)
                y += Self.rowHeight
            }
            rowIndex += count
        }
    }

    /// The card: `cardBackground`, radius 8, a 1 pt `controlEdge`.
    override package func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        FabricColor.color(.cardBackground).setFill()
        path.fill()
        FabricColor.color(.controlEdge).setStroke()
        path.stroke()
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// The field's text changed: the values are asked for again.
    package func controlTextDidChange(_ obj: Notification) {
        typed(field.stringValue)
    }

    /// The click that only brings Fabric forward does nothing.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        false
    }
}

/// A row of a filter popover: a checkbox, an 18 pt avatar or glyph, the name.
package final class SearchFacetRow: NSView {
    /// The value.
    package let value: SearchFacetValue
    /// The checkbox, named by the value.
    package let checkbox: NSButton
    /// The picture.
    private let picture: NSView
    /// Told the row was checked or unchecked.
    var toggled: (String, Bool) -> Void = { _, _ in }

    /// A row of `value`, checked or not.
    init(value: SearchFacetValue, checked: Bool) {
        self.value = value
        checkbox = SearchFacetCheckbox(checkboxWithTitle: value.name, target: nil, action: nil)
        switch value.mark {
        case .person(let user):
            let avatar = AvatarView(side: 18, surface: .card)
            avatar.show(.defaultAvatar(userID: user.rawValue))
            picture = avatar
        case .room(let mark):
            let glyph = DecorativeImageView()
            glyph.image = FabricSymbol.image(SymbolUse(mark == .privateRoom ? .lock : .number, 13))
            glyph.contentTintColor = FabricColor.color(.metaText)
            picture = glyph
        }
        super.init(frame: .zero)
        checkbox.state = checked ? .on : .off
        checkbox.title = ""
        checkbox.setVoiceOverLabel(value.name)
        checkbox.target = self
        checkbox.action = #selector(checkboxChanged(_:))
        let name = searchLabel(FabricFont.font(size: 13, weight: .regular, design: .standard))
        name.stringValue = value.name
        name.textColor = FabricColor.color(.bodyText)
        name.hideFromVoiceOver()
        addSubview(checkbox)
        addSubview(picture)
        addSubview(name)
    }

    /// Rows are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// The checkbox changed.
    @objc private func checkboxChanged(_ sender: NSButton) {
        toggled(value.value, sender.state == .on)
    }

    /// Places the checkbox, the picture and the name.
    override package func layout() {
        super.layout()
        checkbox.frame = CGRect(x: 10, y: (bounds.height - 18) / 2, width: 18, height: 18)
        picture.frame = CGRect(x: 34, y: (bounds.height - 18) / 2, width: 18, height: 18)
        subviews.last?.frame = CGRect(x: 60, y: (bounds.height - 17) / 2, width: bounds.width - 70, height: 17)
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// A click anywhere on the row checks or unchecks it.
    override package func mouseDown(with event: NSEvent) {
        checkbox.performClick(nil)
    }
}

/// A popover row's checkbox: it does nothing on the click that only brings Fabric forward.
final class SearchFacetCheckbox: NSButton {
    /// The click that only brings Fabric forward does nothing.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        false
    }
}
