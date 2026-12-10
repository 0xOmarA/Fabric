package import AppKit
internal import FabricComponents
internal import FabricStrings

/// What an expanded Favourites with no conversation shows under its header (DESIGN.md 3.4.3), Slack's empty Starred's
/// "Drag and drop important stuff here" (the reference Slack, 2026-12-05): a 44 pt row whose words start 32 pt in and
/// 4 pt down, in 13 pt Regular `listText` on 19.5 pt lines, wrapping to two lines at most and ending in an ellipsis past
/// them, 20 pt clear of the pane's trailing edge. A room dropped on it becomes a favourite, as one dropped on the
/// section's header does; it takes no hover, no click and no keyboard cursor, and VoiceOver reads it as text.
package final class SidebarHintRowView: NSTableRowView {
    var sidebarPalette = SidebarPalette.workspace {
        didSet { if sidebarPalette != oldValue { needsDisplay = true } }
    }
    /// The reuse identifier of hint rows.
    package static let reuseIdentifier = NSUserInterfaceItemIdentifier("roomList.hint")

    /// The section the hint is under.
    package private(set) var section: SidebarSectionID?
    /// The list size.
    private var listSize = ListSize.medium
    /// The element VoiceOver reads for the row: the hint, as text.
    package let readTarget = RowPressTarget()

    /// An empty row.
    package override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.reuseIdentifier
        readTarget.install(in: self)
        readTarget.role = .staticText
        readTarget.read = { [weak self] in self?.section == nil ? nil : self?.words }
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Drawn from the top.
    package override var isFlipped: Bool {
        true
    }

    /// The hint's words.
    package var words: String {
        L10n.sidebarFavouritesHint()
    }

    /// Shows the hint of `section`.
    package func configure(_ section: SidebarSectionID, listSize: ListSize = .medium) {
        self.section = section
        self.listSize = listSize
        needsDisplay = true
    }

    /// The box the words are set in (tests read it back): from 32 pt in and 4 pt down to 20 pt from the trailing edge, two
    /// lines high; mirrored in a right-to-left language.
    package var textRect: NSRect {
        let x = SidebarRowMetrics.hintX
        let lines: CGFloat = if case .atMost(let count) = TextRole.listHint.style.lines { CGFloat(count) } else { 1 }
        let frame = NSRect(
            x: x, y: SidebarRowMetrics.hintTop, width: max(bounds.width - x - SidebarRowMetrics.hintTrailing, 0),
            height: lines * (TextRole.listHint.style.lineHeight(at: .standard) ?? 0))
        return LayoutMirror(self)(frame)
    }

    /// The words as set: the hint's 13 pt on its 19.5 pt lines, each line's glyphs centred on it as Slack's are, in
    /// `listText`, wrapping by words and aligned to the leading edge.
    package var styledWords: NSAttributedString {
        var attributes = FabricFont.attributes(.listHint, list: listSize)
        let font = attributes[.font] as? NSFont ?? FabricFont.font(.listHint, list: listSize)
        let paragraph = (attributes[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.alignment = .natural
        attributes[.paragraphStyle] = paragraph
        let pitch = paragraph.minimumLineHeight
        attributes[.baselineOffset] = max((pitch - (font.ascender - font.descender)) / 2, 0)
        attributes[.foregroundColor] = sidebarPalette.color(.listText, in: sidebarPalette.appearance(effectiveAppearance))
        return NSAttributedString(string: words, attributes: attributes)
    }

    /// The words.
    package override func drawBackground(in dirtyRect: NSRect) {
        guard section != nil else {
            return
        }
        styledWords.draw(with: textRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    /// Never selected.
    package override func drawSelection(in dirtyRect: NSRect) {}

    /// No separators.
    package override func drawSeparator(in dirtyRect: NSRect) {}

    /// Redraws the words in the new appearance.
    package override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// The direction changed: the words take the mirrored place.
    package override var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            needsDisplay = true
        }
    }

    /// Forgets the section before reuse.
    package override func prepareForReuse() {
        super.prepareForReuse()
        section = nil
    }
}
