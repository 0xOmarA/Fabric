public import AppKit

/// The cell geometry for the C50 reaction picker, from the scroll viewport's actual width.
nonisolated package struct ReactionEmojiGridLayout: Equatable {
    /// Eight cells fit across the reaction picker.
    package static let columns = 8
    /// The pitch also bounds the hit target and the accessibility button.
    package static let side: CGFloat = 36
    /// The emoji's point size within each cell.
    package static let glyphPointSize: CGFloat = 28
    /// The point size of the reaction picker's semibold section title.
    package static let titlePointSize: CGFloat = 12
    /// The heading above each section of cells.
    package static let titleHeight: CGFloat = 28
    /// The space after the last row.
    private static let bottomInset: CGFloat = 8

    /// The leading edge of a centred row of cells.
    package let leading: CGFloat
    /// The top of each section.
    package let tops: [CGFloat]
    /// The height of the scroll document.
    package let height: CGFloat
    /// The number of cells in each section.
    private let counts: [Int]

    /// Measures each section for the current clip width.
    package init(counts: [Int], width: CGFloat) {
        self.counts = counts
        leading = max((width - CGFloat(Self.columns) * Self.side) / 2, 0)
        var cursor: CGFloat = 0
        tops = counts.map { count in
            let top = cursor
            cursor += Self.titleHeight + CGFloat((count + Self.columns - 1) / Self.columns) * Self.side
            return top
        }
        height = cursor + Self.bottomInset
    }

    /// Identifies a slot even if its emoji repeats in Frequently Used and another section.
    nonisolated package struct Slot: Equatable {
        /// The section index.
        package let section: Int
        /// The emoji's index within that section.
        package let index: Int

        /// A slot in the displayed sections.
        package init(section: Int, index: Int) {
            self.section = section
            self.index = index
        }
    }

    /// The one rectangle used to draw, hit and speak a slot.
    package func frame(of slot: Slot) -> CGRect {
        CGRect(
            x: leading + CGFloat(slot.index % Self.columns) * Self.side,
            y: tops[slot.section] + Self.titleHeight + CGFloat(slot.index / Self.columns) * Self.side,
            width: Self.side, height: Self.side)
    }

    /// The emoji slot at a point, excluding the empty spaces on either side of the grid.
    package func slot(at point: CGPoint) -> Slot? {
        guard point.x >= leading, point.x < leading + CGFloat(Self.columns) * Self.side,
            let section = tops.lastIndex(where: { $0 <= point.y }) else { return nil }
        let y = point.y - tops[section] - Self.titleHeight
        guard y >= 0, y < height else { return nil }
        let column = Int((point.x - leading) / Self.side)
        let row = Int(y / Self.side)
        let index = row * Self.columns + column
        guard index < counts[section] else { return nil }
        return Slot(section: section, index: index)
    }

    /// The first section whose title fits in the clip, or the section continuing through its top.
    package func section(in clip: CGRect) -> Int? {
        tops.firstIndex(where: { $0 >= clip.minY && $0 + Self.titleHeight <= clip.maxY })
            ?? tops.lastIndex(where: { $0 <= clip.minY })
    }
}

/// The complete reaction grid. Its caller provides display facts, appearance and the selection action.
open class ReactionEmojiGrid: NSView {
    /// One reaction offered in the grid.
    nonisolated package struct Emoji: Hashable, Sendable {
        /// The key used for the actual reaction.
        package let key: String
        /// The readable name.
        package let name: String

        /// Creates a displayable reaction from its key and display name.
        package init(key: String, name: String) {
            self.key = key
            self.name = name
        }
    }

    /// One heading followed by reaction cells.
    nonisolated package struct Section: Equatable, Sendable {
        /// The heading and section identity.
        package let title: String
        /// The reactions in reading order.
        package let emoji: [Emoji]

        /// Presents the offered reactions under a heading.
        package init(title: String, emoji: [Emoji]) {
            self.title = title
            self.emoji = emoji
        }
    }

    /// The hover or keyboard result gets a 32 pt face with 6 pt corners.
    private static let selectionInset: CGFloat = 2
    /// Radius of the highlighted cell inside its 36 pt target.
    private static let selectionRadius: CGFloat = 6
    /// The title's inset from the first cell.
    private static let titleInset: CGFloat = 2
    /// The section title's position below the section top.
    private static let titleTop: CGFloat = 7

    /// The current sections.
    package private(set) var sections: [Section] = []
    /// The measured highlight drawn inside the selected cell.
    package var selectedHighlight: CGRect? { selectedFrame?.insetBy(dx: Self.selectionInset, dy: Self.selectionInset) }
    /// The current measured cells and section headings.
    package private(set) var measurement = ReactionEmojiGridLayout(counts: [], width: 0)
    /// The grid's VoiceOver name, supplied by the host.
    private let spokenName: String
    /// The font for the 28 pt native glyph.
    package let glyphFont: NSFont
    /// The host's attributed title style.
    private let titleAttributes: () -> [NSAttributedString.Key: Any]
    /// The colour of a hover or keyboard result.
    private let selectionInk: () -> NSColor
    /// Converts an accessibility cell to screen coordinates through the bridge that owns the window.
    private let screenFrame: (NSView, CGRect) -> CGRect
    /// The same accessibility cells held for the current layout.
    private var elements: [ReactionEmojiCellElement] = []
    /// The pointer's slot.
    private var pointer: ReactionEmojiGridLayout.Slot?
    /// The first result Return chooses without pointer input.
    private var keyboard: ReactionEmojiGridLayout.Slot?
    /// The grid's tracking area.
    private var tracking: NSTrackingArea?
    /// Receives the chosen key.
    package var onChoose: (String) -> Void = { _ in }
    /// Presents the currently hovered or keyboard-selected reaction in the footer.
    package var onPreview: (Emoji?) -> Void = { _ in }

    /// Builds the grid with the appearance and window geometry supplied by its presenter.
    package init(
        label: String, font: (CGFloat) -> NSFont, titleAttributes: @escaping () -> [NSAttributedString.Key: Any],
        selectionInk: @escaping () -> NSColor, screenFrame: @escaping (NSView, CGRect) -> CGRect
    ) {
        spokenName = label
        glyphFont = font(ReactionEmojiGridLayout.glyphPointSize)
        self.titleAttributes = titleAttributes
        self.selectionInk = selectionInk
        self.screenFrame = screenFrame
        super.init(frame: .zero)
    }

    /// The picker constructs the grid directly.
    public required init?(coder: NSCoder) { nil }

    /// Sections lay out from the top.
    public override var isFlipped: Bool { true }

    /// The reaction shown in the footer.
    package var preview: Emoji? { (pointer ?? keyboard).map(emoji(in:)) }

    /// The slot whose highlight matches the footer.
    package var selectedFrame: CGRect? { (pointer ?? keyboard).map(measurement.frame(of:)) }

    /// Replaces the available entries and selects exactly the initial Return result.
    package func show(_ sections: [Section], previewsFirst: Bool = false) {
        self.sections = sections
        pointer = nil
        keyboard = previewsFirst ? sections.firstIndex(where: { !$0.emoji.isEmpty }).map { .init(section: $0, index: 0) } : nil
        relayout(replacingEntries: true)
        onPreview(preview)
    }

    /// Updates the frames, drawing and accessibility children from a new clip width.
    package func relayout(replacingEntries: Bool = false) {
        let layout = ReactionEmojiGridLayout(counts: sections.map { $0.emoji.count }, width: frame.width)
        guard replacingEntries || layout != measurement else { return }
        measurement = layout
        setFrameSize(CGSize(width: frame.width, height: measurement.height))
        elements = sections.enumerated().flatMap { section, value in
            value.emoji.enumerated().map { index, item in
                ReactionEmojiCellElement(
                    grid: self, key: item.key, label: item.name, frame: measurement.frame(of: .init(section: section, index: index)))
            }
        }
        needsDisplay = true
    }

    /// The top of a section the category strip can reveal.
    package func top(of title: String) -> CGFloat? {
        sections.firstIndex(where: { $0.title == title }).map { measurement.tops[$0] }
    }

    /// The first complete section heading in the viewport.
    package func visibleSection(in clip: CGRect) -> String? {
        measurement.section(in: clip).map { sections[$0].title }
    }

    /// The emoji at a point inside one of the measured cells.
    package func emoji(at point: NSPoint) -> Emoji? {
        measurement.slot(at: point).map(emoji(in:))
    }

    /// The hovered entry, useful to previews which track the grid independently.
    package var hovered: Emoji? { pointer.map(emoji(in:)) }

    /// Highlights the reaction under the pointer at the current scroll offset.
    package func pointerIsAt(_ point: CGPoint?) {
        let slot = point.map { convert($0, from: nil) }
            .flatMap { visibleRect.contains($0) ? measurement.slot(at: $0) : nil }
        guard slot != pointer else { return }
        pointer = slot
        needsDisplay = true
        onPreview(preview)
    }

    /// Draws visible titles and glyphs inside their measured cells.
    public override func draw(_ dirtyRect: NSRect) {
        let titleInk = titleAttributes()
        let highlight = selectedHighlight
        for (section, value) in sections.enumerated() {
            let top = measurement.tops[section]
            let end = measurement.tops.dropFirst(section + 1).first ?? measurement.height
            guard top <= dirtyRect.maxY, end >= dirtyRect.minY else { continue }
            NSAttributedString(string: value.title, attributes: titleInk)
                .draw(at: CGPoint(x: measurement.leading + Self.titleInset, y: top + Self.titleTop))
            for (index, item) in value.emoji.enumerated() {
                let slot = ReactionEmojiGridLayout.Slot(section: section, index: index)
                let cell = measurement.frame(of: slot)
                guard cell.intersects(dirtyRect) else { continue }
                if slot == (pointer ?? keyboard), let highlight {
                    selectionInk().setFill()
                    NSBezierPath(roundedRect: highlight, xRadius: Self.selectionRadius, yRadius: Self.selectionRadius).fill()
                }
                let glyph = NSAttributedString(string: item.key, attributes: [.font: glyphFont])
                let size = glyph.size()
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(rect: cell).addClip()
                glyph.draw(at: CGPoint(x: cell.midX - size.width / 2, y: cell.midY - size.height / 2))
                NSGraphicsContext.restoreGraphicsState()
            }
        }
    }

    /// Tracks the visible part of the scroll document.
    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    /// Entering a cell updates the preview at once.
    public override func mouseEntered(with event: NSEvent) {
        pointerIsAt(event.locationInWindow)
    }

    /// Moving within the grid updates the hovered result.
    public override func mouseMoved(with event: NSEvent) {
        pointerIsAt(event.locationInWindow)
    }

    /// Leaving the grid restores the keyboard preview.
    public override func mouseExited(with event: NSEvent) {
        pointerIsAt(nil)
    }

    /// A press within the grid belongs to the grid.
    public override func mouseDown(with event: NSEvent) {}

    /// The picker accepts the first click on its available emoji.
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    /// The release chooses the measured emoji under it.
    public override func mouseUp(with event: NSEvent) {
        if let chosen = emoji(at: convert(event.locationInWindow, from: nil)) {
            onChoose(chosen.key)
        }
    }

    /// The grid's native accessibility children retain identity until the current layout changes.
    public override func accessibilityChildren() -> [Any]? { elements }

    /// The element is a named group containing the available reactions.
    public override func isAccessibilityElement() -> Bool { true }

    /// The group's AppKit role.
    public override func accessibilityRole() -> NSAccessibility.Role? { .group }

    /// The accessible name of the group.
    public override func accessibilityLabel() -> String? { spokenName }

    /// The values at the measured section and slot.
    private func emoji(in slot: ReactionEmojiGridLayout.Slot) -> Emoji {
        sections[slot.section].emoji[slot.index]
    }

    /// Fetches the viewport's conversion of a measured cell.
    fileprivate func accessibleFrame(of rect: CGRect) -> CGRect { screenFrame(self, rect) }
}

/// A native accessibility button for the same measured cell the grid draws.
package nonisolated final class ReactionEmojiCellElement: NSAccessibilityElement {
    /// The grid supplying the current viewport transform and action.
    private weak var grid: ReactionEmojiGrid?
    /// The reaction chosen by this element.
    private let key: String
    /// The same rectangle used to paint the cell.
    package let rect: CGRect

    /// Binds the measured cell to its name and current action.
    init(grid: ReactionEmojiGrid, key: String, label: String, frame: CGRect) {
        self.grid = grid
        self.key = key
        rect = frame
        super.init()
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(label)
        setAccessibilityParent(grid)
    }

    /// Converts the measured cell from the flipped scroll document.
    package override func accessibilityFrame() -> NSRect {
        let grid = grid
        let rect = rect
        return MainActor.assumeIsolated { grid?.accessibleFrame(of: rect) ?? .zero }
    }

    /// A displayed choice is available.
    package override func isAccessibilityEnabled() -> Bool { true }

    /// Chooses the same cell as a mouse release.
    package override func accessibilityPerformPress() -> Bool {
        let grid = grid
        let key = key
        return MainActor.assumeIsolated {
            grid?.onChoose(key)
            return grid != nil
        }
    }
}
