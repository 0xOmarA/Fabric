package import AppKit
internal import FabricComponents
internal import FabricCore
package import FabricPresentation
package import FabricSearch
internal import FabricStrings

/// The From and In popovers of the results page (DESIGN.md 3.6.8.3, S13; Slack's `search/036` and `search/038`,
/// measured 2026-11-17 at about 0.36 pixels a point, then Fabric's 0.9): 270 pt wide under the chip, a 32 pt search
/// field 16 pt from the top and 20 pt from the sides ("e.g. Ava Chen", "e.g. #design-review"), then "Recent" and
/// "Suggestions" headers on the checkboxes' column and 30 pt rows: a checkbox at 24, a 20 pt avatar or glyph at 47, the
/// name in 13.5 pt at 74. Checking a row applies
/// at once and the popover stays open; several checked are ORed (Q5). It is drawn in the page, over the results, as a
/// floating card: the page's tests and renders reach it, and Escape or a click outside closes it.
package final class SearchFacetPopover: NSView, NSSearchFieldDelegate {
    /// Its width: Slack's about 300 at 0.9.
    package static let width: CGFloat = 270
    /// A row's height: Slack's about 34 at 0.9.
    package static let rowHeight: CGFloat = 30
    /// A section header's height.
    package static let headerHeight: CGFloat = 26
    /// The search field's height, and its inset from the top and the sides.
    package static let field = (height: CGFloat(32), top: CGFloat(16), side: CGFloat(20))
    /// Where a row's checkbox, picture and name start, and the picture's side.
    package static let row = (checkbox: CGFloat(24), picture: CGFloat(47), pictureSide: CGFloat(20), name: CGFloat(74))
    /// The most rows shown.
    package static let mostRows = 10
    /// What it chooses.
    package let facet: SearchFilterFacet
    /// The modifier its rows write.
    package let modifier: SearchModifier
    /// The search field.
    package let field: NSTextField = MemberLookupField(
        editorFont: FabricFont.font(size: SearchPageMetrics.facetEntryFont, weight: .regular, design: .standard),
        palette: { appearance in
            /// The display roles for the picker.
            let display = DesignAppearance(appearance)
            return .init(
                ink: FabricColor.resolved(.bodyText, in: display).color,
                fill: FabricColor.resolved(.cardBackground, in: display).color,
                edge: FabricColor.resolved(.pickerSearchEdge, in: display).color,
                placeholder: FabricColor.resolved(.metaText, in: display).color)
        },
        magnifier: { ink in
            FabricSymbol.image(SymbolUse(.magnifyingglass, 14, .medium)).map { BandSearchField.tinted($0, ink) }
        })
    /// The choices scroll independently beneath the fixed editor.
    private let scroller = ListScrollView()
    /// The full choice list measures independently of the viewport.
    private let choices = FlippedContainerView()
    /// The native viewport for scrolling to a choice.
    package var choiceViewport: NSScrollView { scroller }
    /// The shared rounded frame behind the filter and its rows.
    private let plate = SearchResultPlateView(
        radius: SearchPageMetrics.facetRadius, stroke: SearchPageMetrics.chipStroke, selectedStroke: SearchPageMetrics.chipStroke
    ) { appearance, _ in
        /// The appearance the plate resolves its colours in.
        let display = DesignAppearance(appearance)
        return .init(fill: FabricColor.resolved(.cardBackground, in: display).color, edge: FabricColor.resolved(.controlEdge, in: display).color)
    }
    /// The persistent operation title for the filters reached through More.
    private let operation = searchLabel(FabricFont.font(size: SearchPageMetrics.facetSectionFont, weight: .semibold, design: .standard))
    /// A readable progress or empty message occupies the same line in the choice viewport.
    private let lookupNotice = searchLabel(FabricFont.font(size: SearchPageMetrics.facetEntryFont, weight: .regular, design: .standard))
    /// Retry is present only when the visible lookup could not complete.
    package var lookupRetry: NSButton? { failureNotice.isHidden ? nil : failureNotice.retry }
    /// The visible lookup state, when there are no choices.
    package var lookupStatus: String? {
        if !failureNotice.isHidden { return failureNotice.sentence.stringValue }
        return lookupNotice.isHidden ? nil : lookupNotice.stringValue
    }
    /// A failed read stays in the picker with the shared local Retry placement.
    private lazy var failureNotice: InlineNoticeView = makeFailureNotice()
    /// The failure sentence with Retry, which reads the typed filter again with the field focused.
    private func makeFailureNotice() -> InlineNoticeView {
        let sentence = SetupFormLabel(
            text: L10n.searchPageUnavailable(), font: FabricFont.font(size: SearchPageMetrics.facetEntryFont, weight: .regular, design: .standard),
            ink: FabricColor.color(.metaText))
        let retry = SearchOutlinedButton(style: .smallOutlined)
        retry.showTitle(L10n.searchTryAgain())
        retry.frame.size = retry.intrinsicContentSize
        return InlineNoticeView(sentence: sentence, tint: FabricColor.color(.metaText), placement: .retry, actions: [retry]) { [weak self] in
            guard let self else { return }
            FormKit.window(of: self)?.makeFirstResponder(field)
            typed(field.stringValue)
        }
    }
    /// The rows shown, in order.
    package private(set) var rows: [SearchFacetRow] = []
    /// The section headers shown.
    package private(set) var headers: [NSTextField] = []
    /// Told the field's text changed.
    var typed: (String) -> Void = { _ in }
    /// Told a row was checked or unchecked.
    var checked: (String, Bool) -> Void = { _, _ in }
    /// The results page dismisses this picker and restores its opener when Escape is pressed.
    var cancelled: () -> Void = {}
    /// Repositions the card after a new set of choices changes its ideal height.
    var contentChanged: () -> Void = {}
    /// Source for the suggested people.
    private weak var avatars: (any RoomAvatarImages)?

    /// A popover choosing `facet`, writing `modifier`.
    package init(facet: SearchFilterFacet, modifier: SearchModifier, avatars: (any RoomAvatarImages)? = nil) {
        self.facet = facet
        self.modifier = modifier
        self.avatars = avatars
        super.init(frame: CGRect(x: 0, y: 0, width: Self.width, height: 100))
        wantsLayer = true
        shadow = MenuCardLayout.shadow()
        let name: String = switch modifier {
        case .with: L10n.searchPageMoreWith()
        case .mentions: L10n.searchPageMoreMentions()
        default: facet == .people ? L10n.searchPageFrom() : L10n.searchPageIn()
        }
        operation.stringValue = name.trimmingCharacters(in: CharacterSet(charactersIn: ".…"))
        operation.textColor = FabricColor.color(.metaText)
        operation.isHidden = modifier != .with && modifier != .mentions
        operation.hideFromVoiceOver()
        addSubview(plate)
        addSubview(operation)
        field.placeholderString = facet == .people ? L10n.searchPageFromPlaceholder() : L10n.searchPageInPlaceholder()
        field.delegate = self
        field.setVoiceOverLabel(field.placeholderString)
        addSubview(field)
        lookupNotice.textColor = FabricColor.color(.metaText)
        lookupNotice.setVoiceOverRole(.staticText)
        lookupNotice.isHidden = true
        choices.addSubview(lookupNotice)
        failureNotice.isHidden = true
        choices.addSubview(failureNotice)
        scroller.show(choices)
        addSubview(scroller)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(operation.stringValue)
    }

    /// Popovers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Removes stale actions and shows progress while the current text is being looked up.
    func showLoading() {
        show([], chosen: [], state: .loading)
    }

    /// Keeps the typed edit and offers a local retry when the directory could not be read.
    func showFailure() {
        show([], chosen: [], state: .failed)
    }

    /// Shows `values`, recent ones first under "Recent", the rest under "Suggestions", each checked when `chosen` holds its value.
    package func show(_ values: [SearchFacetValue], chosen: Set<String>) {
        show(values, chosen: chosen, state: .answered)
    }

    /// The lookup can be pending even when there are no choices.
    private enum LookupState {
        /// A fulfilled read with or without matches.
        case answered
        /// The directory is reading the current edit.
        case loading
        /// The directory could not read the current edit.
        case failed
    }

    /// Updates the options and the notice as one picker state.
    private func show(_ values: [SearchFacetValue], chosen: Set<String>, state: LookupState) {
        let previous = rows
        let window = FormKit.window(of: self)
        let focused = previous.first { $0.checkbox === window?.firstResponder }
        headers.forEach { $0.removeFromSuperview() }
        rows = []
        headers = []
        let offered = (values.filter(\.recent) + values.filter { !$0.recent }).prefix(Self.mostRows)
        let recent = offered.prefix(while: \.recent)
        let rest = offered.dropFirst(recent.count)
        let collisions = Dictionary(grouping: offered, by: \.name).filter { Set($0.value.map(\.value)).count > 1 }
        for (title, group) in [(L10n.searchPageRecent(), recent), (L10n.searchPageSuggestions(), rest)] where !group.isEmpty {
            let header = searchLabel(FabricFont.font(size: SearchPageMetrics.facetSectionFont, weight: .semibold, design: .standard))
            header.stringValue = title
            header.textColor = FabricColor.color(.metaText)
            header.setVoiceOverRole(.staticText)
            choices.addSubview(header)
            headers.append(header)
            for value in group {
                let row: SearchFacetRow
                if let existing = previous.first(where: { candidate in
                    candidate.value == value && !rows.contains(where: { $0 === candidate })
                }) {
                    existing.checkbox.state = chosen.contains(value.value) ? .on : .off
                    row = existing
                } else {
                    row = SearchFacetRow(value: value, checked: chosen.contains(value.value), avatars: avatars)
                    row.toggled = { [weak self] value, on in self?.checked(value, on) }
                    choices.addSubview(row)
                }
                let collisionsForName = collisions[value.name]
                let uniqueAddress = value.address.flatMap { address in
                    collisionsForName?.filter { ($0.address ?? $0.value) == address }.count == 1 ? address : nil
                }
                row.showAddress(collisionsForName == nil ? nil : uniqueAddress ?? value.value)
                rows.append(row)
            }
        }
        for old in previous where !rows.contains(where: { $0 === old }) {
            old.removeFromSuperview()
        }
        lookupNotice.isHidden = !rows.isEmpty || state == .failed
        lookupNotice.stringValue = switch (state, facet) {
        case (.loading, .people): L10n.searchPageLookingUpPeople()
        case (.loading, _): L10n.searchPageLookingUpConversations()
        default: L10n.searchPageNothing()
        }
        failureNotice.isHidden = state != .failed
        frame.size.height = height(forWidth: bounds.width)
        contentChanged()
        needsLayout = true
        if let window, let focused, !rows.contains(where: { $0 === focused }) {
            layoutSubtreeIfNeeded()
            let replacement = rows.first { $0.value.value == focused.value.value }
            if replacement.map({ window.makeFirstResponder($0.checkbox) }) != true {
                window.makeFirstResponder(field)
            }
        }
    }

    /// The full height before the page applies the space available beside its chip.
    func height(forWidth width: CGFloat) -> CGFloat { editorBottom + listHeight(forWidth: width) }

    /// The sticky editor's height, including the optional operation label.
    var editorBottom: CGFloat { entryTop + Self.field.height + SearchPageMetrics.facetRowsTop }

    /// The measured document extends beyond the viewport when necessary.
    private func listHeight(forWidth width: CGFloat) -> CGFloat {
        let rowsHeight = if failureNotice.isHidden { rows.reduce(CGFloat(0)) { $0 + $1.height(forWidth: width) } } else { failureHeight(forWidth: width) }
        return CGFloat(headers.count) * Self.headerHeight + max(rowsHeight, Self.rowHeight) + SearchPageMetrics.facetBottom
    }

    /// The local failure wraps to the actual choice viewport.
    private func failureHeight(forWidth width: CGFloat) -> CGFloat {
        failureNotice.height(forWidth: max(width - 2 * Self.field.side, 1))
    }

    /// More's secondary facet names stand just above their entry field.
    private var entryTop: CGFloat {
        Self.field.top + (operation.isHidden ? 0 : Self.headerHeight)
    }

    /// Places the field, the headers and the rows.
    override package func layout() {
        super.layout()
        plate.frame = bounds
        let width = max(bounds.width - 2 * Self.field.side, 0)
        operation.frame = CGRect(x: Self.field.side, y: Self.field.top, width: width, height: Self.headerHeight)
        field.frame = CGRect(x: Self.field.side, y: entryTop, width: width, height: Self.field.height)
        scroller.frame = CGRect(x: 0, y: editorBottom, width: bounds.width, height: max(bounds.height - editorBottom, 0))
        let listWidth = scroller.contentSize.width
        choices.frame = CGRect(x: 0, y: 0, width: listWidth, height: listHeight(forWidth: listWidth))
        if !failureNotice.isHidden {
            failureNotice.frame = CGRect(x: Self.field.side, y: 0, width: max(listWidth - 2 * Self.field.side, 0),
                                         height: failureHeight(forWidth: listWidth))
        }
        let noticeHeight = lookupNotice.intrinsicContentSize.height
        lookupNotice.frame = CGRect(x: Self.row.checkbox, y: (Self.rowHeight - noticeHeight) / 2,
                                    width: max(listWidth - 2 * Self.row.checkbox, 0), height: noticeHeight)
        var y: CGFloat = 0
        var rowIndex = 0
        let recentCount = rows.filter(\.value.recent).count
        for (index, header) in headers.enumerated() {
            header.frame = CGRect(x: Self.row.checkbox, y: y + 6, width: max(listWidth - 2 * Self.row.checkbox, 0), height: 16)
            y += Self.headerHeight
            let count = index == 0 && recentCount > 0 ? recentCount : rows.count - rowIndex
            for row in rows[rowIndex..<min(rowIndex + count, rows.count)] {
                let height = row.height(forWidth: listWidth)
                row.frame = CGRect(x: 0, y: y, width: listWidth, height: height)
                y += height
            }
            rowIndex += count
        }
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// The field's text changed: the values are asked for again.
    package func controlTextDidChange(_ obj: Notification) {
        typed(field.stringValue)
    }

    /// Escape from a choice dismisses the picker just as Escape in its editor does.
    override package func cancelOperation(_ sender: Any?) {
        cancelled()
    }

    /// The field editor hands Escape back to its own picker, and keeps Tab and Shift-Tab in it: they reach its first or
    /// last choice where Keyboard Navigation lets a checkbox take the keyboard, and otherwise leave it in the field, never
    /// handing it to the window's next view (C-195: Tab left for the toolbar's search field, which closed the picker).
    package func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.cancelOperation(_:)):
            cancelled()
            return true
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)):
            let reachable = rows.map(\.checkbox).filter(\.canBecomeKeyView)
            let target = command == #selector(NSResponder.insertTab(_:)) ? reachable.first : reachable.last
            if let target, let window = FormKit.window(of: self) {
                window.makeFirstResponder(target)
            }
            return true
        default:
            return false
        }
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
    /// The displayed option name, separate from the checkbox's spoken name.
    private let name: SetupFormLabel
    /// The secondary address only visible when the same name identifies two filter targets.
    private let address = SetupFormLabel(
        text: "", font: FabricFont.font(size: SearchPageMetrics.identityFont, weight: .regular, design: .standard), ink: FabricColor.color(.metaText))
    /// The secondary address shown in the current row, if any.
    package var shownAddress: String? { address.isHidden ? nil : address.stringValue }
    /// An identity never shares a line with the display name.
    func height(forWidth width: CGFloat) -> CGFloat {
        let textWidth = labelWidth(width)
        let height = name.height(forColumnWidth: textWidth) + addressHeight(textWidth)
        return max(SearchFacetPopover.rowHeight, height + 2 * SearchPageMetrics.choiceAddressGap)
    }
    /// The entire row uses native press tracking while the checkbox remains its spoken action.
    private let press = ContentButtonView(
        .title("", FabricFont.font(size: SearchPageMetrics.facetEntryFont, weight: .regular, design: .standard)),
        metrics: .init(height: SearchFacetPopover.rowHeight, radius: SearchPageMetrics.facetHeldRadius, padding: 0, outlineWidth: 0),
        reach: .shared
    ) { appearance, state, _ in
        /// The pressed row's fill; none at rest.
        let fill = state == .pressed ? FabricColor.resolved(.rowHover, in: DesignAppearance(appearance)).color : nil
        return .init(fill: fill, ink: .clear)
    }
    /// Told the row was checked or unchecked.
    var toggled: (String, Bool) -> Void = { _, _ in }

    /// A row of `value`, checked or not.
    init(value: SearchFacetValue, checked: Bool, avatars: (any RoomAvatarImages)? = nil) {
        self.value = value
        name = SetupFormLabel(
            text: value.name, font: FabricFont.font(size: SearchPageMetrics.facetNameFont, weight: .regular, design: .standard), ink: FabricColor.color(.bodyText))
        let check = ActionButtonView(checkboxWithTitle: value.name, target: nil, action: nil)
        check.reach = .shared
        // Tab reaches the choice when the window's Keyboard Navigation is on, as every other control of the window.
        check.keyboardNavigation = { [weak check] in check.map(ShellWindow.keyboardNavigation(for:)) ?? false }
        checkbox = check
        switch value.mark {
        case .person(let user):
            let avatar = AvatarView(side: SearchFacetPopover.row.pictureSide, surface: .card)
            avatar.show(person: user, from: avatars)
            picture = avatar
        case .room(let mark):
            let glyph = DecorativeImageView()
            glyph.image = FabricSymbol.image(SymbolUse(mark == .privateRoom ? .person2 : .number, 14))
            glyph.contentTintColor = FabricColor.color(.metaText)
            picture = glyph
        }
        super.init(frame: .zero)
        checkbox.state = checked ? .on : .off
        checkbox.title = ""
        checkbox.setVoiceOverLabel(value.name)
        checkbox.target = self
        checkbox.action = #selector(checkboxChanged(_:))
        name.hideFromVoiceOver()
        addSubview(checkbox)
        addSubview(picture)
        addSubview(name)
        address.textColor = FabricColor.color(.metaText)
        address.font = FabricFont.font(size: SearchPageMetrics.identityFont, weight: .regular, design: .standard)
        address.lineBreakMode = .byCharWrapping
        address.cell?.truncatesLastVisibleLine = false
        address.hideFromVoiceOver()
        address.isHidden = true
        addSubview(address)
        press.target = self
        press.action = #selector(pressReleased(_:))
        press.sendAction(on: .leftMouseUp)
        press.keyboardNavigation = { false }
        press.hideFromVoiceOver()
        addSubview(press)
    }

    /// Rows are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Makes lookalike choices distinguishable on screen and in the same spoken checkbox.
    func showAddress(_ identity: String?) {
        address.isHidden = identity == nil
        address.stringValue = identity ?? ""
        checkbox.setVoiceOverLabel(identity.map { "\(value.name), \($0)" } ?? value.name)
        press.toolTip = identity
        checkbox.toolTip = identity
        needsLayout = true
    }

    /// The checkbox changed.
    @objc private func checkboxChanged(_ sender: NSButton) {
        toggled(value.value, sender.state == .on)
    }

    /// A confirmed native row press changes the checkbox once.
    @objc private func pressReleased(_ sender: NSButton) {
        checkbox.performClick(nil)
    }

    private func labelWidth(_ width: CGFloat) -> CGFloat {
        max(width - SearchFacetPopover.row.name - SearchPageMetrics.facetTrailingInset, 1)
    }

    private func addressHeight(_ width: CGFloat) -> CGFloat {
        address.isHidden ? 0 : address.height(forColumnWidth: width)
    }

    /// Places the checkbox, the picture and the name.
    override package func layout() {
        super.layout()
        let layout = SearchFacetPopover.row
        checkbox.frame = CGRect(x: layout.checkbox - 2, y: (bounds.height - 18) / 2, width: 18, height: 18)
        picture.frame = CGRect(x: layout.picture, y: (bounds.height - layout.pictureSide) / 2, width: layout.pictureSide, height: layout.pictureSide)
        let textWidth = labelWidth(bounds.width)
        let identityHeight = addressHeight(textWidth)
        let titleHeight = name.height(forColumnWidth: textWidth)
        let top = (bounds.height - titleHeight - identityHeight) / 2
        name.frame = CGRect(x: layout.name, y: top, width: textWidth, height: titleHeight)
        address.frame = CGRect(x: layout.name, y: name.frame.maxY, width: textWidth, height: identityHeight)
        press.frame = bounds
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }
}
