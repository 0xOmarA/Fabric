package import AppKit
internal import FabricMedia

/// The setup window's content (DESIGN 3.22.1, 3.22.2): one `cardBackground` page under the transparent title bar, a
/// 360 pt column centred in the space between the title bar and the footer, and the footer's hairline and 64 pt bar
/// with the outlined leading button and the green primary. It draws exactly what its `SetupPage` holds; the column
/// scrolls only when the page is taller than its space. Nothing in it is glass.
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
    /// The column's rows, top to bottom, from the last build.
    private var rows: [SetupRow] = []
    /// The plain views whose layer fill follows a colour role.
    private var fills: [(view: NSView, role: ColourRole)] = []
    /// Keeps the controls' targets alive.
    private var targets: [ClosureButtonTarget] = []
    /// Whether the column is the scroll view's document rather than a subview of the page.
    private var columnScrolls = false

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

    /// Draws `page` in place of the one shown; typed text stays in its fields.
    package func show(_ page: SetupPage) {
        guard page != self.page else {
            return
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

    /// Rebuilds the column and the footer from `page`.
    private func rebuild() {
        let appearance = DesignAppearance(effectiveAppearance, contrast: contrast)
        column.subviews.forEach { $0.removeFromSuperview() }
        targets = []
        fills = [(footerLine, .hairline)]
        let builder = SetupRowBuilder(page: page, appearance: appearance, contrast: contrast, appIcon: appIcon, host: self)
        rows = builder.rows()
        rows.flatMap(\.views).forEach(column.addSubview)
        leadingButton?.removeFromSuperview()
        trailingButton?.removeFromSuperview()
        leadingButton = page.footer.leading.map { footerButton($0, style: .outlined) }
        trailingButton = page.footer.trailing.map { footerButton($0, style: .green) }
        leadingButton?.keyEquivalent = "\u{1b}"
        needsLayout = true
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

    /// Frames the footer and the column, centring the column vertically or scrolling it when it overflows.
    override package func layout() {
        super.layout()
        let footerTop = bounds.height - Self.footerHeight
        footerLine.frame = CGRect(x: 0, y: footerTop - 1, width: bounds.width, height: 1)
        if let leadingButton {
            let width = max(96, leadingButton.intrinsicContentSize.width)
            leadingButton.frame = CGRect(x: 20, y: footerTop + (Self.footerHeight - leadingButton.style.height) / 2, width: width, height: leadingButton.style.height)
        }
        if let trailingButton {
            let width = max(96, trailingButton.intrinsicContentSize.width)
            trailingButton.frame = CGRect(
                x: bounds.width - 20 - width, y: footerTop + (Self.footerHeight - trailingButton.style.height) / 2, width: width,
                height: trailingButton.style.height)
        }
        let space = columnSpace
        let height = columnHeight
        let overflows = height + 2 * Self.columnMargin > space.height
        placeRows(originX: ((bounds.width - Self.columnWidth) / 2).rounded())
        if overflows {
            let scroll = scrollView ?? makeScrollView()
            scroll.frame = space
            column.frame = CGRect(x: 0, y: 0, width: bounds.width, height: height + 2 * Self.columnMargin)
            column.contentTop = Self.columnMargin
            if !columnScrolls {
                column.removeFromSuperview()
                scroll.documentView = column
                columnScrolls = true
            }
        } else {
            if let scrollView {
                scrollView.documentView = nil
                scrollView.removeFromSuperview()
                self.scrollView = nil
            }
            if columnScrolls {
                column.removeFromSuperview()
                addSubview(column)
                columnScrolls = false
            }
            column.contentTop = 0
            column.frame = CGRect(x: 0, y: (space.minY + (space.height - height) / 2).rounded(), width: bounds.width, height: height)
        }
        placeRows(originX: ((bounds.width - Self.columnWidth) / 2).rounded())
    }

    /// Places each row at its offset in the column.
    private func placeRows(originX: CGFloat) {
        var y = column.contentTop
        for row in rows {
            y += row.gap
            row.place(CGRect(x: originX, y: y, width: Self.columnWidth, height: row.height))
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
