internal import AppKit
internal import FabricComponents
internal import FabricStrings
internal import FabricUI

/// The menu sizes to its rows. Short screens scroll the document; checking a row keeps the panel and its controls alive.
final class ActivityFiltersController: NSViewController, NSSearchFieldDelegate {
    let checklist = ActivityFacetChecklist()
    /// VIP and cleared filters have independent state from the type checklist.
    let additional = ActivityFacetChecklist()
    var onChangePicker: () -> Void = {}
    /// Dismissal returns to the Activity toolbar.
    var onClose: () -> Void = {}
    /// Names a saved view using the selected filters.
    var onCreate: () -> Void = {}
    /// Receives the sender menu index when a person chooses a source.
    var onSender: (Int) -> Void = { _ in }
    var onSearch: (String) -> Void = { _ in }
    /// Reports a change in preferred size to the existing child window.
    var onResize: (CGSize) -> Void = { _ in }
    /// Available space below the presenting control on its display.
    var maximumHeight = ActivityFilterLook.maximumHeight

    private let scroll = NSScrollView()
    /// Owns the spacing and measured height of each menu page.
    private let document = FilterDocument()
    /// Only the scope choices scroll when the catalogue is long.
    private let scopeList = NSScrollView()
    /// Constrains the viewport independently of its document.
    private var scopeListHeight: NSLayoutConstraint?
    /// The largest list displayed this visit, capped to keep the search field still while typing.
    private var scopeCapacity: CGFloat = 0
    private let explanation = NSTextField(wrappingLabelWithString: "")
    private let style: ActivityFeedStyle
    private let seeksScopes: Bool
    private let search = NSSearchField()
    /// Sender eligibility applies alongside the chosen notification types.
    private let source: PrefsSelectButton
    /// Enabled as soon as the choices can define a custom view.
    private let create = ActivityCreateViewButton(title: L10n.activityInboxCreateView(), style: .green)

    init(style: ActivityFeedStyle, seeksScopes: Bool = false) {
        self.style = style
        self.seeksScopes = seeksScopes
        source = ActivityFilterLook.senderPicker(font: style.font(ActivityFilterLook.headingSize))
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = CGSize(width: ActivityInboxMetrics.filtersSize.width * max(1, min(1.4, style.scale)), height: ActivityInboxMetrics.filtersSize.height)
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
        view = NSView(frame: NSRect(origin: .zero, size: preferredContentSize))
        scroll.frame = view.bounds
        scroll.autoresizingMask = [.width, .height]
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = document
        view.addSubview(scroll)
        let title = label(seeksScopes ? L10n.activityInboxScopePicker() : L10n.activityInboxFilterBy(), size: ActivityFilterLook.headingSize, bold: true)
        title.setVoiceOverRole(.headingRole)
        let close = FormButton(image: SlackComposerGlyph.close.image(side: ActivityFilterLook.closeGlyph), label: L10n.settingsClose(), ink: .searchQuietText, radius: 8)
        close.target = self
        close.action = #selector(closeMenu)
        let heading = NSStackView(views: [title, NSView(), close])
        heading.alignment = .centerY
        // Slack's close sits nearer the edge than the title does.
        heading.edgeInsets = NSEdgeInsets(top: 0, left: ActivityFilterLook.edge - ActivityFilterLook.closeInset, bottom: 0, right: 0)
        close.widthAnchor.constraint(equalToConstant: ActivityFilterLook.closeSide).isActive = true
        close.heightAnchor.constraint(equalToConstant: ActivityFilterLook.closeSide).isActive = true
        document.append(heading, inset: ActivityFilterLook.closeInset, gap: ActivityFilterLook.closeInset,
                        height: max(ActivityFilterLook.closeSide, title.intrinsicContentSize.height))
        if seeksScopes {
            search.placeholderString = L10n.activityInboxScopeSearch()
            search.setVoiceOverLabel(L10n.activityInboxScopeSearch())
            search.setAccessibilityIdentifier("activity-scope-search")
            search.delegate = self
            search.target = self
            search.action = #selector(searchChanged)
            search.sendsSearchStringImmediately = true
            explanation.textColor = style.metadata
            explanation.font = style.font(ActivityFilterLook.captionSize)
            explanation.isHidden = true
            document.append(search, inset: ActivityFilterLook.edge, gap: 6)
            checklist.setAccessibilityLabel(L10n.activityInboxScopePicker())
            scopeList.drawsBackground = false
            scopeList.hasVerticalScroller = true
            scopeList.autohidesScrollers = true
            scopeList.documentView = checklist
            scopeListHeight = scopeList.heightAnchor.constraint(equalToConstant: 0)
            scopeListHeight?.isActive = true
            document.append(scopeList, gap: 8)
            // Use the same viewport for results and the empty state. Reserving a separate
            // label line pushed even the first result away from the search field.
            explanation.translatesAutoresizingMaskIntoConstraints = false
            document.addSubview(explanation)
            NSLayoutConstraint.activate([
                explanation.leadingAnchor.constraint(equalTo: search.leadingAnchor),
                explanation.trailingAnchor.constraint(equalTo: search.trailingAnchor),
                explanation.topAnchor.constraint(equalTo: scopeList.topAnchor, constant: 6),
            ])
            document.append(scopeButton(), inset: ActivityFilterLook.edge, gap: 4, height: ActivityFilterLook.rowHeight)
        } else {
            let caption = label(L10n.activityInboxFrom(), size: ActivityFilterLook.captionSize)
            document.append(caption, inset: ActivityFilterLook.edge, gap: 10)
            source.addItems(withTitles: [L10n.activityInboxAllSenders(), L10n.activityInboxPeople(), L10n.activityInboxAutomated()])
            source.setVoiceOverLabel(L10n.activityInboxFrom())
            source.target = self
            source.action = #selector(senderChanged)
            source.presentsChoices = { [weak self] _ in self?.showSenders() }
            document.append(source, inset: ActivityFilterLook.edge, gap: 9, height: ActivityFilterLook.sourceHeight)
            document.append(checklist, gap: 13)
            let rule = NSBox()
            rule.boxType = .separator
            document.append(rule, gap: 12, height: ActivityFilterLook.rule)
            document.append(label(L10n.activityInboxAdditional(), size: ActivityFilterLook.captionSize), inset: ActivityFilterLook.edge, gap: 14)
            additional.setAccessibilityLabel(L10n.activityInboxAdditional())
            document.append(additional, gap: 9)
            document.append(scopeButton(), inset: ActivityFilterLook.edge - ActivityFilterLook.scopeGlyphLead, height: ActivityFilterLook.rowHeight)
            create.setColours { native, state, enabled in
                let appearance = DesignAppearance(native)
                let fill = enabled ? ContentButtonLook.fill(of: .green, in: ContentButtonState(state), appearance: appearance)
                    : FabricColor.resolved(.primaryDisabledFill, in: appearance).color
                return ContentButtonColours(fill: fill, ink: FabricColor.resolved(enabled ? .onPrimary : .primaryDisabledText, in: appearance).color,
                                           keepsInkWhenDisabled: true)
            }
            create.target = self
            create.action = #selector(createView)
            document.append(create, inset: ActivityFilterLook.edge, gap: 11, height: ActivityFilterLook.footerHeight)
        }
        document.finish(bottom: ActivityFilterLook.edge)
    }

    /// The rows' look: Slack draws their words and icons in the bright ink, not the heading's grey.
    private var rowStyle: ActivityFeedStyle {
        var rows = style
        rows.ink = style.unreadText
        return rows
    }

    /// Applies the feed typeface and text-size preference to menu headings and captions.
    private func label(_ title: String, size: CGFloat, bold: Bool = false) -> NSTextField {
        let field = ActivityFilterLabel(labelWithString: title)
        field.font = style.font(size, emphasized: bold)
        field.textColor = bold ? style.ink : style.metadata
        return field
    }

    /// Opens the scope chooser or returns to the type checklist.
    private func scopeButton() -> NSButton {
        let title = seeksScopes ? L10n.activityInboxScopeBack() : L10n.activityInboxScopePicker()
        let button = ScopeLinkButton(frame: .zero)
        button.title = title
        button.setVoiceOverLabel(title)
        button.font = style.font(ActivityFilterLook.headingSize)
        button.isBordered = false
        button.alignment = .natural
        button.image = NSImage(systemSymbolName: seeksScopes ? "chevron.backward" : "number", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: ActivityFilterLook.glyphSize, weight: .regular))
        button.imagePosition = .imageLeading
        button.imageHugsTitle = true
        button.contentTintColor = rowStyle.ink
        let attributes: [NSAttributedString.Key: Any] = [.font: style.font(ActivityFilterLook.headingSize), .foregroundColor: rowStyle.ink]
        let text = NSMutableAttributedString(string: " " + title, attributes: attributes)
        if !seeksScopes {
            // Slack's label sits further from its # than the space alone puts it.
            text.addAttribute(.kern, value: ActivityFilterLook.scopeLabelGap, range: NSRange(location: 0, length: 1))
        }
        button.attributedTitle = text
        button.reach = .local
        button.target = self
        button.action = #selector(changePicker)
        return button
    }

    /// Reconciles both groups and sender selection without replacing the controls being tracked.
    func show(_ values: [ActivityFacetOption], extras: [ActivityFacetOption] = [], senders: Int = 0, canCreate: Bool = false, emptyMessage: String = "") {
        _ = view
        checklist.show(values, style: rowStyle)
        additional.show(extras, style: rowStyle)
        create.isEnabled = canCreate
        source.selectItem(at: senders)
        explanation.stringValue = emptyMessage
        explanation.isHidden = emptyMessage.isEmpty
        resizeDocument()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        resizeDocument()
    }

    /// Measures the content and bounds its visible height to the presenting display.
    private func resizeDocument() {
        let width = scroll.contentSize.width
        guard width > 0 else { return }
        if seeksScopes {
            let natural = checklist.intrinsicContentSize.height
            let emptyHeight = explanation.isHidden ? 0 : ceil(explanation.fittingSize.height) + 12
            scopeCapacity = min(max(0, maximumHeight - 150), 205, max(scopeCapacity, natural, emptyHeight))
            if scopeListHeight?.constant != scopeCapacity { scopeListHeight?.constant = scopeCapacity }
            let size = CGSize(width: scopeList.contentSize.width, height: natural)
            if checklist.frame.size != size { checklist.setFrameSize(size) }
        }
        let height = document.fit(width: width)
        let size = CGSize(width: preferredContentSize.width, height: min(maximumHeight, height))
        if size != preferredContentSize {
            preferredContentSize = size
            onResize(size)
        }
    }

    /// Refreshes matching scopes while the search field keeps its editor.
    func controlTextDidChange(_ notification: Notification) {
        checklist.resetChoice()
        searchChanged()
    }

    /// Moves and checks scope results from the field, leaving marked text to the input method.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard control === search, !textView.hasMarkedText() else { return false }
        switch command {
        case #selector(NSResponder.moveDown(_:)): checklist.stepChoice(by: 1)
        case #selector(NSResponder.moveUp(_:)): checklist.stepChoice(by: -1)
        case #selector(NSResponder.insertNewline(_:)): checklist.checkChoice()
        default: return false
        }
        return true
    }

    /// Leaves the scope picker on Escape and reports whether that consumed the key.
    func returnToFilters() -> Bool {
        guard seeksScopes else { return false }
        onChangePicker()
        return true
    }

    /// Commits the selected sender group after menu tracking ends.
    @objc private func senderChanged() { onSender(source.indexOfSelectedItem) }

    /// Drops the sender choices under the field as Slack's select list: wider than the field, the chosen one checked
    /// in link ink, the field keeping its focus.
    private func showSenders() {
        guard let window = FormKit.window(of: source) else { return }
        window.makeFirstResponder(source)
        let menu = NSMenu()
        for (index, title) in source.itemTitles.enumerated() {
            let item = NSMenuItem(title: title, action: #selector(senderPicked(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            item.identifier = MenuCard.option
            item.state = index == source.indexOfSelectedItem ? .on : .off
            menu.addItem(item)
        }
        let room = source.alignmentRectInsets
        let field = source.convert(source.bounds, to: nil).insetBy(dx: room.left, dy: room.top)
        let corner = NSPoint(x: field.minX - ActivityFilterLook.senderListOverhang, y: field.minY - ActivityFilterLook.senderListGap)
        let card = MenuCard.show(menu, from: source, placement: .at(corner), least: field.width + ActivityFilterLook.senderListExtra)
        card?.view.fillRole = .selectListFill
        card?.view.highlightRole = .selectListHighlight
    }

    /// One of the sender choices was picked from the list.
    @objc private func senderPicked(_ item: NSMenuItem) {
        source.selectItem(at: item.tag)
        senderChanged()
    }
    @objc private func searchChanged() { onSearch(search.stringValue) }
    @objc private func changePicker() { onChangePicker() }
    /// Handles the heading’s close button.
    @objc private func closeMenu() { onClose() }
    /// Starts naming the currently displayed filter combination.
    @objc private func createView() { onCreate() }
    /// Gives the scope page its own editor after presentation.
    func focusSearch() { FormKit.window(of: search)?.makeFirstResponder(search) }
}

/// A flipped scrolling document whose own constraints supply both the menu height and all of its hit regions.
private final class FilterDocument: NSView {
    /// The preceding row anchors the next row and the document’s bottom edge.
    private var previous: NSView?
    /// Rows descend from the top of the scroll view.
    override var isFlipped: Bool { true }

    /// Connects an item to the previous row and to the document’s horizontal margins.
    func append(_ item: NSView, inset: CGFloat = 0, gap: CGFloat = 0, height: CGFloat? = nil) {
        item.translatesAutoresizingMaskIntoConstraints = false
        addSubview(item)
        NSLayoutConstraint.activate([
            item.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            item.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
            item.topAnchor.constraint(equalTo: previous?.bottomAnchor ?? topAnchor, constant: gap),
        ])
        if let height { item.heightAnchor.constraint(equalToConstant: height).isActive = true }
        item.setContentCompressionResistancePriority(.required, for: .vertical)
        previous = item
    }

    /// Closes the chain of constraints so fitting height includes the footer inset.
    func finish(bottom: CGFloat) { previous?.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -bottom).isActive = true }

    /// Sizes the scrollable document to its contents at the viewport width.
    func fit(width: CGFloat) -> CGFloat {
        let height = ceil(fittingSize.height)
        let size = CGSize(width: width, height: height)
        if frame.size != size { setFrameSize(size) }
        return height
    }
}

/// The scope link remains one native button for its glyph and localized label.
private final class ScopeLinkButton: ActionButtonView {
    /// Draws the link at the same apparent weight as the checkboxes next to it.
    override func draw(_ dirtyRect: NSRect) { ActivityFilterLabel.drawMenuText { super.draw(dirtyRect) } }
}
