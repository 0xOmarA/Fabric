package import AppKit
internal import FabricMedia

/// The setup window's content (DESIGN 3.22.1, 3.22.2): one `cardBackground` page under the transparent title bar, a
/// 360 pt column centred in the space between the title bar and the footer, and the footer's hairline and 64 pt bar
/// with the outlined leading button and the green primary. It draws exactly what its `SetupPage` holds; the column
/// scrolls only when the page is taller than its space. Nothing in it is glass. The main window's list pane shows the
/// same pages at 200 to 420 pt, where the column narrows to keep 20 pt on each side.
///
/// A page change keeps the text fields and the region pop-up the window made: the one being edited stays in the window
/// with its text, caret and selection, and a page with another title moves focus to its first empty field or method
/// button when the focus was on the page. A busy state disables the fields, which ends the editing; when it ends on a
/// page that keeps its title, the focus goes back: to the refused field with its text selected after a refusal of input
/// (3.22.13), otherwise to the field that was being edited, with its caret and selection, so the user types again
/// without clicking.
///
/// ```swift
/// let view = SetupPageView(page: SetupPages.page(for: model.state, context: context), appIcon: NSApp.applicationIconImage)
/// view.onAction = { action in flow.perform(action) }
/// ```
package final class SetupPageView: NSView {
    /// The window's content size.
    package static let contentSize = NSSize(width: 560, height: 720)
    /// The transparent title bar over the page.
    package static let titleBarHeight: CGFloat = 28
    /// The footer bar under its hairline.
    package static let footerHeight: CGFloat = 64
    /// The column's width.
    package static let columnWidth: CGFloat = 360
    /// The least space above and below the column.
    package static let columnMargin: CGFloat = 24
    /// The least space beside the column on a page narrower than the column and these margins (the list pane).
    package static let sideMargin: CGFloat = 20
    /// The space between the footer's two buttons when the page is too narrow for their 96 pt.
    static let footerGap: CGFloat = 8

    /// The page drawn.
    package private(set) var page: SetupPage
    /// What a control asks for.
    package var onAction: (SetupAction) -> Void = { _ in }
    /// What a field now holds, after each edit.
    package var onEdit: (SetupFieldID, String) -> Void = { _, _ in }
    /// The display options' contrast, which Fabric's own colours follow.
    package var contrast: ContrastSetting = .standard {
        didSet { rebuild() }
    }
    /// The app icon step 1 shows.
    private let appIcon: NSImage?
    /// The column's views, centred or in the scroll view.
    let column = SetupColumnView()
    /// The scroll view, present only while the page overflows its space.
    private(set) var scrollView: NSScrollView?
    /// The footer's hairline.
    let footerLine = NSView()
    /// The footer's leading button.
    private(set) var leadingButton: ContentButton?
    /// The footer's primary.
    private(set) var trailingButton: ContentButton?
    /// The text fields, kept while the window is open so typed text survives a page change.
    private var fields: [SetupFieldID: NSTextField] = [:]
    /// The region pop-up, made once like the fields, with its target.
    private var regionPopUpView: (popUp: NSPopUpButton, target: ClosureButtonTarget)?
    /// The column's rows, top to bottom, from the last build.
    private var rows: [SetupRow] = []
    /// The width the rows were built at: the column's width at the page's width then.
    private(set) var rowWidth: CGFloat = SetupPageView.columnWidth
    /// The plain views whose layer fill follows a colour role.
    private var fills: [(view: NSView, role: ColourRole)] = []
    /// Keeps the controls' targets alive.
    private var targets: [ClosureButtonTarget] = []
    /// Whether the column is the scroll view's document rather than a subview of the page.
    private var columnScrolls = false
    /// Whether the next layout moves focus to the page's first empty field or method button: a page with another
    /// title is shown, or the page is new.
    private var focusesPage = true
    /// The window the page is in, as `viewWillMove(toWindow:)` last said.
    private weak var hostWindow: NSWindow?
    /// The field being edited when a busy state began, and its selection, which the focus goes back to when it ends.
    private var editedBeforeBusy: (id: SetupFieldID, selection: NSRange)?
    /// Whether the next layout gives the focus back: a busy state ended, or a refusal of input appeared, on a page that
    /// kept its title.
    private var returnsFocus = false

    /// A page view drawing `page`, with `appIcon` as step 1's header.
    package init(page: SetupPage, appIcon: NSImage?) {
        self.page = page
        self.appIcon = appIcon
        super.init(frame: NSRect(origin: .zero, size: Self.contentSize))
        wantsLayer = true
        footerLine.wantsLayer = true
        addSubview(column)
        addSubview(footerLine)
        rebuild()
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-down coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// The window's content size, which a hosting window or container fits.
    override package var intrinsicContentSize: NSSize {
        Self.contentSize
    }

    /// Draws `page` in place of the one shown; typed text stays in its fields, and the field being edited keeps its
    /// editing. A page with another title takes the focus at its first empty field or method button at the next layout.
    package func show(_ page: SetupPage) {
        guard page != self.page else {
            return
        }
        let shown = self.page
        if !shown.isBusy, page.isBusy {
            editedBeforeBusy = editingField().flatMap { editing in
                fields.first { $0.value === editing.field }.map { ($0.key, editing.selection) }
            }
        }
        if page.title != shown.title {
            focusesPage = true
            returnsFocus = false
        } else if !page.isBusy, shown.isBusy || (page.refusedField != nil && page.notice != shown.notice) {
            returnsFocus = true
        }
        if !page.isBusy, !returnsFocus {
            editedBeforeBusy = nil
        }
        self.page = page
        rebuild()
    }

    /// Puts `values` into the fields that hold something else, as when the window opens again on a page the user had
    /// typed into.
    package func apply(_ values: [SetupFieldID: String]) {
        for (id, text) in values {
            guard let view = fields[id], view.stringValue != text else {
                continue
            }
            view.stringValue = text
        }
    }

    /// The field `id` of the page, when the page shows it.
    package func field(_ id: SetupFieldID) -> NSTextField? {
        page.fields.contains { $0.id == id } ? fields[id] : nil
    }

    /// The view that takes focus when the page appears: its first empty field, else its first method button.
    package var initialFocus: NSView? {
        for field in page.fields {
            if let view = fields[field.id], view.stringValue.isEmpty {
                return view
            }
        }
        return column.subviews.first { $0 is SetupMethodButton } ?? page.fields.first.flatMap { fields[$0.id] }
    }

    // MARK: Building

    /// Rebuilds the column and the footer from `page` at the column's width now. The fields and the region pop-up the
    /// page still shows stay where they are in the view tree, so the one being edited never leaves the window; only
    /// the views the page no longer shows are removed.
    private func rebuild(marksLayout: Bool = true) {
        let appearance = DesignAppearance(effectiveAppearance, contrast: contrast)
        targets = []
        fills = [(footerLine, .hairline)]
        rowWidth = fittedColumnWidth
        let builder = SetupRowBuilder(page: page, width: rowWidth, appearance: appearance, contrast: contrast, appIcon: appIcon, host: self)
        rows = builder.rows()
        let shown = rows.flatMap(\.views)
        let kept = Set(shown.map(ObjectIdentifier.init))
        let present = Set(column.subviews.map(ObjectIdentifier.init))
        for view in column.subviews where !kept.contains(ObjectIdentifier(view)) {
            view.removeFromSuperview()
        }
        for view in shown where !present.contains(ObjectIdentifier(view)) {
            column.addSubview(view)
        }
        leadingButton?.removeFromSuperview()
        trailingButton?.removeFromSuperview()
        leadingButton = page.footer.leading.map { footerButton($0, style: .outlined) }
        trailingButton = page.footer.trailing.map { footerButton($0, style: .green) }
        leadingButton?.keyEquivalent = "\u{1b}"
        if marksLayout {
            needsLayout = true
        }
        applyColours()
    }

    /// A footer button for `button`.
    private func footerButton(_ button: SetupFooterButton, style: ContentButtonStyle) -> ContentButton {
        let view = ContentButton(title: button.title, style: style)
        view.contrast = contrast
        view.isEnabled = button.isEnabled
        view.alphaValue = button.isEnabled ? 1 : 0.45
        bind(view, to: button.action)
        addSubview(view)
        return view
    }

    /// Makes `control` perform `action`.
    func bind(_ control: NSControl, to action: SetupAction) {
        let target = ClosureButtonTarget { [weak self] in
            self?.onAction(action)
        }
        targets.append(target)
        control.target = target
        control.action = #selector(ClosureButtonTarget.run(_:))
    }

    /// Makes `button` pop `menu` up under itself.
    func bindMenu(_ button: NSButton, menu: NSMenu) {
        let target = ClosureButtonTarget { [weak button] in
            guard let button else {
                return
            }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
        }
        targets.append(target)
        button.target = target
        button.action = #selector(ClosureButtonTarget.run(_:))
    }

    /// Makes `item` perform `action`.
    func bind(_ item: NSMenuItem, to action: SetupAction) {
        let target = ClosureButtonTarget { [weak self] in
            self?.onAction(action)
        }
        targets.append(target)
        item.target = target
        item.action = #selector(ClosureButtonTarget.run(_:))
    }

    /// Registers `view` as a plain view filled with `role`.
    func fill(_ view: NSView, with role: ColourRole) {
        view.wantsLayer = true
        fills.append((view, role))
    }

    /// The region pop-up showing `region`, made once and kept so its menu of every region is built once and the pop-up
    /// keeps its focus across page changes (DESIGN 3.22.2): each country by name, sorted, with "Choose a Country or
    /// Region" over them while none is chosen. Choosing one asks for `.chooseRegion`.
    func regionPopUp(showing region: PhoneRegion?) -> NSPopUpButton {
        let popUp = regionPopUpView?.popUp ?? makeRegionPopUp()
        SetupRegions.select(region, in: popUp)
        return popUp
    }

    /// The region pop-up, its menu and its target.
    private func makeRegionPopUp() -> NSPopUpButton {
        let popUp = NSPopUpButton(frame: .zero, pullsDown: false)
        popUp.controlSize = .extraLarge
        popUp.font = SetupText.fieldFont
        for (code, name) in SetupRegions.all() {
            popUp.addItem(withTitle: name)
            popUp.lastItem?.representedObject = code
        }
        popUp.setAccessibilityLabel(SetupCopy.regionLabel)
        popUp.cell?.setAccessibilityLabel(SetupCopy.regionLabel)
        let target = ClosureButtonTarget { [weak self, weak popUp] in
            guard let code = popUp?.selectedItem?.representedObject as? String, let region = PhoneRegion(code: code) else {
                return
            }
            self?.onAction(.chooseRegion(region))
        }
        popUp.target = target
        popUp.action = #selector(ClosureButtonTarget.run(_:))
        regionPopUpView = (popUp, target)
        return popUp
    }

    /// The text field `field` stands for, made once and kept so its text survives page changes.
    func textField(for field: SetupField) -> NSTextField {
        if let existing = fields[field.id] {
            return existing
        }
        let view: NSTextField
        if field.kind == .secure {
            view = NSSecureTextField()
            view.cell = SetupSecureFieldCell(textCell: "")
        } else {
            view = NSTextField()
            view.cell = SetupFieldCell(textCell: "")
        }
        view.isEditable = true
        view.isSelectable = true
        view.isBezeled = true
        view.usesSingleLineMode = true
        view.cell?.isScrollable = true
        view.cell?.wraps = false
        view.delegate = self
        fields[field.id] = view
        return view
    }

    // MARK: Layout

    /// The space between the title bar and the footer's hairline.
    private var columnSpace: CGRect {
        CGRect(
            x: 0, y: Self.titleBarHeight, width: bounds.width, height: bounds.height - Self.titleBarHeight - Self.footerHeight - 1)
    }

    /// The column's height: its rows and the gaps between them.
    var columnHeight: CGFloat {
        rows.reduce(0) { $0 + $1.gap + $1.height }
    }

    /// The column's width at the page's width: 360 pt, or the page's width less 20 pt on each side when that is less.
    package var fittedColumnWidth: CGFloat {
        min(Self.columnWidth, max(0, bounds.width - 2 * Self.sideMargin))
    }

    /// Frames the footer and the column, centring the column vertically or scrolling it when it overflows; rebuilds
    /// the rows first when the page's width changed the column's.
    override package func layout() {
        super.layout()
        if fittedColumnWidth != rowWidth {
            rebuild(marksLayout: false)
        }
        layoutFooter()
        let space = columnSpace
        let height = columnHeight
        let overflows = height + 2 * Self.columnMargin > space.height
        if overflows != columnScrolls {
            let editing = editingField()
            moveColumn(scrolling: overflows)
            restoreEditing(editing)
        }
        if overflows, let scrollView {
            scrollView.frame = space
            column.frame = CGRect(x: 0, y: 0, width: bounds.width, height: height + 2 * Self.columnMargin)
            column.contentTop = Self.columnMargin
        } else {
            column.contentTop = 0
            column.frame = CGRect(x: 0, y: (space.minY + (space.height - height) / 2).rounded(), width: bounds.width, height: height)
        }
        placeRows(originX: ((bounds.width - rowWidth) / 2).rounded())
        focusIfPending()
        returnFocusIfPending()
    }

    /// Gives the focus back after a busy state or with a new refusal of input, when it is on the page or nowhere (a
    /// disabled field leaves it on the window): the refused field takes it with its text selected; otherwise the field
    /// edited before the busy state takes it with its selection; otherwise, with the focus nowhere, the page's first
    /// empty field or method button does.
    private func returnFocusIfPending() {
        guard returnsFocus, let hostWindow else {
            return
        }
        returnsFocus = false
        let edited = editedBeforeBusy
        editedBeforeBusy = nil
        let responder = hostWindow.firstResponder
        let nowhere = responder == nil || responder === hostWindow
        guard nowhere || (responder as? NSView)?.isDescendant(of: self) == true else {
            return
        }
        if let id = page.refusedField, let view = field(id), view.isEnabled {
            if view.currentEditor() == nil {
                hostWindow.makeFirstResponder(view)
            }
            view.currentEditor()?.selectAll(nil)
        } else if let edited, let view = field(edited.id), view.isEnabled {
            if view.currentEditor() == nil {
                hostWindow.makeFirstResponder(view)
            }
            let length = (view.stringValue as NSString).length
            let location = min(edited.selection.location, length)
            view.currentEditor()?.selectedRange = NSRange(location: location, length: min(edited.selection.length, length - location))
        } else if nowhere, let target = initialFocus {
            hostWindow.makeFirstResponder(target)
        }
    }

    /// Moves focus to the page's first empty field or method button when a new page asked for it and the window is on
    /// screen; a window not shown yet keeps the request for when it is (`SetupWindowController.showWindow(_:)`, or the
    /// next layout after the window appears).
    package func focusIfPending() {
        guard focusesPage, let hostWindow, hostWindow.isVisible else {
            return
        }
        focusesPage = false
        focusPage(in: hostWindow)
    }

    /// Keeps the window the page goes into, for focus.
    override package func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        hostWindow = newWindow
    }

    /// Frames the footer's buttons 20 pt from the page's edges, each at least 96 pt wide where the page has room, and
    /// sharing the width between the margins with an 8 pt gap where it does not.
    private func layoutFooter() {
        let footerTop = bounds.height - Self.footerHeight
        footerLine.frame = CGRect(x: 0, y: footerTop - 1, width: bounds.width, height: 1)
        let buttons = [leadingButton, trailingButton].compactMap(\.self)
        let room = bounds.width - 2 * Self.sideMargin - CGFloat(buttons.count - 1) * Self.footerGap
        let widest = buttons.isEmpty ? 0 : max(0, room / CGFloat(buttons.count)).rounded(.down)
        if let leadingButton {
            let width = min(max(96, leadingButton.intrinsicContentSize.width), widest)
            leadingButton.frame = CGRect(
                x: Self.sideMargin, y: footerTop + (Self.footerHeight - leadingButton.style.height) / 2, width: width, height: leadingButton.style.height)
        }
        if let trailingButton {
            let width = min(max(96, trailingButton.intrinsicContentSize.width), widest)
            trailingButton.frame = CGRect(
                x: bounds.width - Self.sideMargin - width, y: footerTop + (Self.footerHeight - trailingButton.style.height) / 2, width: width,
                height: trailingButton.style.height)
        }
    }

    /// Moves the column into the scroll view of an overflowing page, or back onto the page.
    private func moveColumn(scrolling: Bool) {
        column.removeFromSuperview()
        if scrolling {
            let scroll = scrollView ?? makeScrollView()
            scroll.documentView = column
        } else {
            if let scrollView {
                scrollView.documentView = nil
                scrollView.removeFromSuperview()
                self.scrollView = nil
            }
            addSubview(column, positioned: .below, relativeTo: footerLine)
        }
        columnScrolls = scrolling
    }

    /// The field being edited and its selection, with what was typed committed to the field, before the column moves.
    private func editingField() -> (field: NSTextField, selection: NSRange)? {
        guard let editor = hostWindow?.firstResponder as? NSText, let field = fields.values.first(where: { $0.currentEditor() === editor }) else {
            return nil
        }
        let selection = editor.selectedRange
        field.validateEditing()
        return (field, selection)
    }

    /// Puts the editing of a field the column's move ended back, with its selection.
    private func restoreEditing(_ editing: (field: NSTextField, selection: NSRange)?) {
        guard let editing, let hostWindow, editing.field.isDescendant(of: self), editing.field.currentEditor() == nil else {
            return
        }
        hostWindow.makeFirstResponder(editing.field)
        editing.field.currentEditor()?.selectedRange = editing.selection
    }

    /// Moves focus to the page's first empty field or method button (DESIGN 3.22.1) when the focus is on the page or
    /// nowhere, so a page change never takes it from another part of the window.
    private func focusPage(in window: NSWindow) {
        guard let target = initialFocus else {
            return
        }
        let responder = window.firstResponder
        let onPage = responder == nil || responder === window || (responder as? NSView)?.isDescendant(of: self) == true
        let editingTarget = (target as? NSTextField)?.currentEditor() != nil
        guard onPage, responder !== target, !editingTarget else {
            return
        }
        window.makeFirstResponder(target)
    }

    /// Places each row at its offset in the column.
    private func placeRows(originX: CGFloat) {
        var y = column.contentTop
        for row in rows {
            y += row.gap
            row.place(CGRect(x: originX, y: y, width: rowWidth, height: row.height))
            y += row.height
        }
    }

    /// The scroll view of an overflowing page, with the system's overlay scroller and no background of its own.
    private func makeScrollView() -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        addSubview(scroll, positioned: .below, relativeTo: footerLine)
        scrollView = scroll
        return scroll
    }

    // MARK: Colours

    /// Re-resolves the page's fills in the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColours()
    }

    /// The page's `cardBackground` and every registered fill in the current appearance.
    private func applyColours() {
        let appearance = DesignAppearance(effectiveAppearance, contrast: contrast)
        layer?.backgroundColor = FabricColor.resolved(.cardBackground, in: appearance).color.cgColor
        for (view, role) in fills {
            view.layer?.backgroundColor = FabricColor.resolved(role, in: appearance).color.cgColor
        }
    }
}

extension SetupPageView: NSTextFieldDelegate {
    /// Reports each edit of a field.
    package func controlTextDidChange(_ notification: Notification) {
        guard let view = notification.object as? NSTextField, let id = fields.first(where: { $0.value === view })?.key else {
            return
        }
        onEdit(id, view.stringValue)
    }
}

/// The column's container: top-down, transparent, as wide as the window so its rows centre in it.
package final class SetupColumnView: NSView {
    /// Where the first row starts: the margin inside the scroll view, zero when the column is centred.
    var contentTop: CGFloat = 0

    /// Top-down coordinates.
    override package var isFlipped: Bool {
        true
    }
}

/// A static text of the page (title, body, lines, notices): a wrapping label that never takes focus.
package final class SetupLabel: NSTextField {
    /// A label of `text`, wrapping at word boundaries, at most `lines` lines (0: any number).
    init(_ text: NSAttributedString, lines: Int = 0) {
        super.init(frame: .zero)
        isEditable = false
        isSelectable = false
        isBordered = false
        drawsBackground = false
        lineBreakMode = .byWordWrapping
        maximumNumberOfLines = lines
        cell?.wraps = true
        cell?.truncatesLastVisibleLine = true
        attributedStringValue = text
    }

    /// Labels are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Never in the key view loop.
    override package var acceptsFirstResponder: Bool {
        false
    }

    /// The width the label takes on one line.
    var fittingWidth: CGFloat {
        cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)).width.rounded(.up) ?? 0
    }

    /// The label's height at `width`.
    func height(forWidth width: CGFloat) -> CGFloat {
        cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)).height.rounded(.up) ?? 0
    }
}

/// The setup window's text field cell: the system's rounded bezel at the field's 36 pt, with the text centred vertically
/// in it and 12 pt from the leading edge, as Slack's sign-in fields and Apple's account fields draw it.
final class SetupFieldCell: NSTextFieldCell {
    /// The text's rectangle: one line high, centred in the bezel.
    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        SetupFieldInset.centred(super.drawingRect(forBounds: rect), font: font)
    }
}

/// The secure counterpart of `SetupFieldCell`, for passwords.
final class SetupSecureFieldCell: NSSecureTextFieldCell {
    /// The text's rectangle: one line high, centred in the bezel.
    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        SetupFieldInset.centred(super.drawingRect(forBounds: rect), font: font)
    }
}

/// Where a setup field's text sits in its bezel.
enum SetupFieldInset {
    /// The extra leading and trailing inset beyond the system's, so the text starts 12 pt from the bezel's edge.
    static let horizontal: CGFloat = 5

    /// `rect` narrowed to one line of `font`, centred vertically and inset horizontally.
    static func centred(_ rect: NSRect, font: NSFont?) -> NSRect {
        guard let font else {
            return rect
        }
        let line = (font.ascender - font.descender + font.leading).rounded(.up)
        guard rect.height > line else {
            return rect.insetBy(dx: horizontal, dy: 0)
        }
        return NSRect(x: rect.minX + horizontal, y: rect.minY + ((rect.height - line) / 2).rounded(), width: rect.width - 2 * horizontal, height: line)
    }
}
