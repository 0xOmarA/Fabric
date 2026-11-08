package import AppKit
package import FabricPresentation
internal import FabricStrings

/// The results card's header (DESIGN.md 3.6.3), 78 pt with the hard edge so its foot lines up with the conversation card
/// beside it: the 44 pt title row (Slack's 'Results for: glass', the words in 16.5 pt Regular and the query in Bold,
/// tail-truncated before the scope control; the
/// scope control, a plain small `NSSegmentedControl`, 14 pt from the trailing edge) and the 34 pt tab row (All,
/// Messages, Conversations, Files, each a 13 pt Semibold label and its count in 13 pt Medium `metaText`; the selected
/// tab in `bodyText` with the 2 pt `tabUnderline`). The tabs and the scope control are the only filters.
package final class SearchResultsHeaderView: NSView {
    /// The title row's height.
    static let titleRow: CGFloat = 44
    /// The title's leading inset.
    static let leading: CGFloat = 18

    /// The title.
    package let title = NSTextField(labelWithString: "")
    /// The query the title names in Bold.
    private var query = ""
    /// The scope control.
    package let scope = NSSegmentedControl()
    /// The tab buttons, in `SearchTab`'s order.
    package let tabs: [NSButton] = SearchTab.allCases.map { _ in NSButton() }
    /// The selected tab.
    package private(set) var selected = SearchTab.all
    /// Each tab's count.
    package private(set) var counts: [SearchTab: Int] = [:]
    /// The selected tab's underline.
    private let underline = CALayer()
    /// The hard edge.
    private let hairline = NSView()
    /// Called when a tab is clicked.
    var tabChosen: (SearchTab) -> Void = { _ in }
    /// Called when a scope segment is chosen.
    var scopeChosen: (Int) -> Void = { _ in }

    /// An empty header.
    package init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 532, height: SearchResultsViewController.headerHeight))
        identifier = SearchIdentifier.resultsHeader
        wantsLayer = true
        title.font = FabricFont.font(size: 16.5, weight: .bold, design: .standard)
        title.lineBreakMode = .byTruncatingTail
        title.maximumNumberOfLines = 1
        title.cell?.truncatesLastVisibleLine = true
        addSubview(title)
        scope.segmentStyle = .rounded
        scope.controlSize = .small
        scope.trackingMode = .selectOne
        scope.target = self
        scope.action = #selector(scopeClicked(_:))
        scope.setAccessibilityLabel(L10n.searchScopeLabel())
        addSubview(scope)
        for (button, tab) in zip(tabs, SearchTab.allCases) {
            button.isBordered = false
            button.setButtonType(.momentaryChange)
            button.setAccessibilityRole(.radioButton)
            button.setAccessibilityLabel(SearchWords.tab(tab))
            button.target = self
            button.action = #selector(tabClicked(_:))
            addSubview(button)
        }
        underline.cornerRadius = 1
        layer?.addSublayer(underline)
        hairline.wantsLayer = true
        addSubview(hairline)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        showScope(conversation: nil, scoped: false)
        refreshColours()
    }

    /// Headers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// Shows the title `text`, which names `query`: the words in Regular and the query in Bold, as Slack sets them.
    package func show(title text: String, query: String) {
        self.query = query
        title.stringValue = text
        setAccessibilityLabel(text)
        refreshColours()
        needsLayout = true
    }

    /// The title's words in Regular `nameText` with the query in Bold.
    private func titleString() -> NSAttributedString {
        let text = title.stringValue
        let ink = FabricColor.color(.nameText)
        let string = NSMutableAttributedString(string: text, attributes: [.font: FabricFont.font(size: 16.5, weight: .regular, design: .standard), .foregroundColor: ink])
        let range = (text as NSString).range(of: query, options: .backwards)
        if !query.isEmpty, range.location != NSNotFound {
            string.addAttribute(.font, value: FabricFont.font(size: 16.5, weight: .bold, design: .standard), range: range)
        }
        return string
    }

    /// Shows the scope control's segments: "Everywhere", and "In #name" when a conversation can be scoped; a private
    /// room's segment is drawn as an image of "In", its padlock and its name, as Slack names a private channel, read by
    /// VoiceOver as its words.
    package func showScope(conversation: SearchScopeName?, scoped: Bool) {
        let labels = SearchWords.scopeSegments(conversation: conversation)
        scope.segmentCount = labels.count
        for (index, label) in labels.enumerated() {
            if index == 1, let conversation, conversation.isPrivate {
                let font = scope.font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize(for: scope.controlSize))
                scope.setImage(SearchLockText.segmentImage(label, name: conversation.name, font: font, maximumWidth: 140), forSegment: index)
                scope.setLabel("", forSegment: index)
            } else {
                scope.setImage(nil, forSegment: index)
                scope.setLabel(label, forSegment: index)
            }
            scope.setWidth(index == 0 ? 0 : min(160, scope.width(forSegment: index)), forSegment: index)
        }
        scope.selectedSegment = scoped && labels.count > 1 ? 1 : 0
        needsLayout = true
    }

    /// Shows each tab's count.
    func show(counts: [SearchTab: Int]) {
        guard counts != self.counts else {
            return
        }
        self.counts = counts
        refreshColours()
        needsLayout = true
    }

    /// Selects `tab`.
    func select(_ tab: SearchTab) {
        selected = tab
        refreshColours()
        needsLayout = true
    }

    /// Places the title row and the tab row.
    override package func layout() {
        super.layout()
        let width = bounds.width
        scope.sizeToFit()
        let scopeWidth = min(scope.frame.width, max(width / 2, 120))
        scope.frame = CGRect(x: width - 14 - scopeWidth, y: (Self.titleRow - 24) / 2, width: scopeWidth, height: 24)
        let titleHeight: CGFloat = 21
        title.frame = CGRect(
            x: Self.leading, y: (Self.titleRow - titleHeight) / 2, width: max(scope.frame.minX - 12 - Self.leading, 0), height: titleHeight)
        var x = Self.leading
        let rowTop = Self.titleRow
        let rowHeight = SearchResultsViewController.headerHeight - Self.titleRow - 1
        for (button, tab) in zip(tabs, SearchTab.allCases) {
            button.sizeToFit()
            button.frame = CGRect(x: x, y: rowTop + (rowHeight - button.frame.height) / 2, width: button.frame.width, height: button.frame.height)
            button.setAccessibilityValue(tab == selected)
            if tab == selected {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                underline.frame = CGRect(x: button.frame.minX, y: SearchResultsViewController.headerHeight - 1 - 2, width: button.frame.width, height: 2)
                CATransaction.commit()
            }
            x = button.frame.maxX + 20
        }
        hairline.frame = CGRect(x: 0, y: SearchResultsViewController.headerHeight - 1, width: width, height: 1)
    }

    /// Colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColours()
    }

    /// The title, the tabs' labels and counts, the underline and the edge in the header's appearance.
    private func refreshColours() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            title.attributedStringValue = titleString()
            for (button, tab) in zip(tabs, SearchTab.allCases) {
                let ink = FabricColor.color(tab == selected ? .bodyText : .metaText)
                let label = NSMutableAttributedString(
                    string: SearchWords.tab(tab), attributes: [.font: FabricFont.font(size: 13, weight: .semibold, design: .standard), .foregroundColor: ink])
                label.append(
                    NSAttributedString(
                        string: "  \(counts[tab] ?? 0)",
                        attributes: [.font: FabricFont.font(size: 13, weight: .medium, design: .standard), .foregroundColor: FabricColor.color(.metaText)]))
                button.attributedTitle = label
                button.setAccessibilityLabel("\(SearchWords.tab(tab)) \(counts[tab] ?? 0)")
            }
            underline.backgroundColor = FabricColor.color(.tabUnderline).cgColor
            hairline.layer?.backgroundColor = FabricColor.color(.hairline).cgColor
        }
    }

    /// A tab was clicked.
    @objc private func tabClicked(_ sender: NSButton) {
        guard let index = tabs.firstIndex(of: sender) else {
            return
        }
        tabChosen(SearchTab.allCases[index])
    }

    /// The scope control chose a segment.
    @objc private func scopeClicked(_ sender: NSSegmentedControl) {
        scopeChosen(sender.selectedSegment)
    }
}
