package import AppKit
package import FabricPresentation
internal import FabricStrings

/// The results card's header (DESIGN.md 3.6.3): the title row and the tab row with the hard edge, 87 pt as the
/// conversation card's header (`ConversationHeaderView.height`), so the two hairlines meet in one line across the cards
/// when a result is open beside the results; then the scope chips' row under the edge, as Slack's filter row sits under
/// its tabs (`search/020`, `search/021`). The title row is the conversation's 50 pt (Slack's 'Results for: glass', the
/// words in 16.5 pt Regular and the query in Bold, tail-truncated 14 pt before the trailing edge); the 36 pt tab row
/// holds All, Messages, Conversations and Files, each a 13 pt Semibold label and its count in 13 pt Medium `metaText`,
/// the selected tab in `bodyText` with the 2 pt `tabUnderline` on the edge. The scope control, two of Slack's filter
/// chips, sits 12 pt under the edge from the title's leading inset. The tabs and the scope control are the only filters.
package final class SearchResultsHeaderView: NSView {
    /// The title row's height: the conversation header's title row.
    static let titleRow: CGFloat = ConversationHeaderView.titleRow
    /// The foot of the hard edge: the conversation header's height, so the two cards' edges line up.
    static let edge: CGFloat = ConversationHeaderView.height
    /// The top of the scope chips' row, 12 pt under the edge, as Slack's filter row sits under its tabs (`search/021`).
    static let chipRowTop: CGFloat = edge + 12
    /// The header's height with the chips' row and 4 pt under the chips: where the list starts.
    static let height: CGFloat = chipRowTop + SearchScopeChip.height + 4
    /// The title's leading inset.
    static let leading: CGFloat = 18

    /// The title.
    package let title = NSTextField(labelWithString: "")
    /// The query the title names in Bold.
    private var query = ""
    /// The scope control.
    package let scope = SearchScopeControl()
    /// The tab buttons, in `SearchTab`'s order.
    package let tabs: [NSButton] = SearchTab.allCases.map { _ in SearchTabButton() }
    /// The tab group VoiceOver reads the tabs in, named "Result Types".
    private lazy var tabGroup = VoiceOverGroup(role: .tabGroup, label: L10n.a11ySearchTabs(), host: self, members: tabs)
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
        title.setVoiceOverHeading()
        addSubview(title)
        scope.target = self
        scope.action = #selector(scopeClicked(_:))
        addSubview(scope)
        for (button, tab) in zip(tabs, SearchTab.allCases) {
            button.isBordered = false
            button.setButtonType(.momentaryChange)
            button.setVoiceOverRole(.radioButton)
            button.setVoiceOverLabel(SearchWords.tab(tab))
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

    /// The header's elements, with the tabs inside their tab group.
    override package func accessibilityChildren() -> [Any]? {
        tabGroup.gather(super.accessibilityChildren())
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

    /// Shows the scope control's chips: "Everywhere", and "In #name" when a conversation can be scoped; a private
    /// room's chip draws its padlock before the name, as Slack names a private channel, and VoiceOver reads its words.
    package func showScope(conversation: SearchScopeName?, scoped: Bool) {
        let labels = SearchWords.scopeSegments(conversation: conversation)
        let privateName = conversation.flatMap { $0.isPrivate ? $0.name : nil }
        scope.show(labels: labels, privateName: privateName, selected: scoped && labels.count > 1 ? 1 : 0)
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

    /// Places the title row, the tab row on the edge and the scope chips under it.
    override package func layout() {
        super.layout()
        let width = bounds.width
        scope.sizeToFit()
        let scopeWidth = min(scope.frame.width, max(width - Self.leading - 14, 0))
        scope.frame = CGRect(x: Self.leading, y: Self.chipRowTop, width: scopeWidth, height: SearchScopeChip.height)
        let titleHeight: CGFloat = 21
        title.frame = CGRect(x: Self.leading, y: (Self.titleRow - titleHeight) / 2, width: max(width - 14 - Self.leading, 0), height: titleHeight)
        var x = Self.leading
        let rowTop = Self.titleRow
        let rowHeight = Self.edge - Self.titleRow - 1
        for (button, tab) in zip(tabs, SearchTab.allCases) {
            button.sizeToFit()
            button.frame = CGRect(x: x, y: rowTop + (rowHeight - button.frame.height) / 2, width: button.frame.width, height: button.frame.height)
            button.setVoiceOverValue(tab == selected)
            if tab == selected {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                underline.frame = CGRect(x: button.frame.minX, y: Self.edge - 1 - 2, width: button.frame.width, height: 2)
                CATransaction.commit()
            }
            x = button.frame.maxX + 20
        }
        hairline.frame = CGRect(x: 0, y: Self.edge - 1, width: width, height: 1)
    }

    /// The hard edge's frame (tests: it lines up with the conversation header's).
    package var edgeFrame: CGRect {
        hairline.frame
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
                button.setVoiceOverLabel("\(SearchWords.tab(tab)) \(counts[tab] ?? 0)")
                button.setVoiceOverValue(tab == selected)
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
    @objc private func scopeClicked(_ sender: SearchScopeControl) {
        scopeChosen(sender.selectedSegment)
    }
}

/// A tab of the results card's header, drawn as the conversation header's tabs (3.6.3): a window button
/// (`KeyStopButton`), so it shows the pointing hand, that acts on the first click into a window that is not the active
/// one, as the conversation header's tabs and buttons do (the lead's list of 2026-11-13).
package final class SearchTabButton: KeyStopButton {
    /// The first click on an inactive window chooses the tab.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}
