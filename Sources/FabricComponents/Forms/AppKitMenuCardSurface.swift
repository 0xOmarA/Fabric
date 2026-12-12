package import AppKit

/// The C65 card surface draws compact menu rows, their clipped viewport and any pinned final action.
@MainActor
package enum AppKitMenuCardSurface {
    /// The card's width, and the least a submenu's takes.
    package static let width: CGFloat = 300
    /// The narrowest card, Slack's `.c-menu` min-width.
    package static let leastWidth: CGFloat = 200
    /// The least width of a submenu's card (the Seen by list) where the submenu sets no `minimumWidth` of its own.
    package static let submenuWidth: CGFloat = 220
    /// How far a submenu's card covers the edge of the card it opens from, as Slack's submenus do.
    package static let submenuOverlap: CGFloat = 2
    /// A row's height.
    package static let rowHeight: CGFloat = 28
    /// A row's height with a subtitle under its title.
    package static let subtitledRowHeight: CGFloat = 46
    /// The space above the first row and below the last.
    package static let padding: CGFloat = 12
    /// The space above the first row and below the last in Slack's filter menus.
    package static let filterPadding: CGFloat = 8
    /// How far above a row's usual line Slack's filter menus set its title.
    package static let filterTitleRise: CGFloat = 1
    /// A separator's height: 8 pt, the 1 pt line, 8 pt.
    package static let separatorHeight: CGFloat = 17
    /// The symbol's leading inset and side.
    package static let symbolInset: CGFloat = 24
    /// The symbol's side.
    package static let symbolSide: CGFloat = 20
    /// Where a title starts when the menu has symbols.
    package static let titleInset: CGFloat = 52
    /// Where a title starts when the menu has none.
    package static let plainTitleInset: CGFloat = 24
    /// The least width of a key hint's box, Slack's `.c-menu_item__shortcut` min-width.
    package static let hintBoxWidth: CGFloat = 13
    /// The key hint's trailing inset.
    package static let trailingInset: CGFloat = 24
    /// The card's corner radius: Slack's `--sk6-radius-base` on `.c-menu`, measured on the reference Slack (2026-12-05).
    package static let cornerRadius: CGFloat = 4
    /// A section heading's row, as Slack heads "Filter conversations by:".
    package static let headingHeight: CGFloat = 24
    /// How far a heading's words sit below the middle of its row, as Slack's do.
    private static let headingDrop: CGFloat = 1
    /// The square a chosen option's check is centred in, before the option's title.
    package static let checkSlot = CGRect(x: 4, y: 0, width: 16, height: 16)
    /// The side of the square a submenu's arrow is centred in, at the trailing inset, the row's hint ending where it
    /// starts, as Slack's 15 px submenu indicator.
    package static let submenuArrowSlot: CGFloat = 15

    /// A level row's height, and its height when its subtitle takes two lines, as Slack's notification levels.
    package static let levelRowHeight: CGFloat = 46.25
    package static let levelTallRowHeight: CGFloat = 62.5
    /// Where a level row's title starts, past its 20 pt glyph.
    package static let levelTitleInset: CGFloat = 60
    /// How far one step of an item's indentation moves its title.
    package static let indentStep: CGFloat = 8

    /// A recent conversation's row, as Slack's History card lists them.
    package static let recentRowHeight: CGFloat = 32
    /// Where a recent row's picture or glyph starts.
    private static let recentImageInset: CGFloat = 22
    /// A recent row's glyph, a room's mark; a picture takes `symbolSide`.
    private static let recentGlyphSide: CGFloat = 18
    /// The space between a recent row's picture or glyph and its name.
    private static let recentTitleGap: CGFloat = 8
    /// How far above the middle of its row a recent row's line sits, as Slack's does.
    private static let recentRise: CGFloat = 1

    /// Where a row's title starts: past the symbol column for a row with a symbol, else at the plain inset, as Slack
    /// starts a glyph-less row at 24 pt even in a menu with glyphs; each step of indentation further in.
    package static func titleLeading(hasImage: Bool, indent: Int) -> CGFloat {
        (hasImage ? titleInset : plainTitleInset) + CGFloat(indent) * indentStep
    }

    /// Whether a level row's subtitle takes two lines in the card `width` wide.
    package static func levelSubtitleWraps(_ subtitle: String?, width: CGFloat, hintFont: NSFont) -> Bool {
        guard let subtitle, !subtitle.isEmpty else { return false }
        let column = max(width - levelTitleInset - trailingInset, 1)
        return ceil((subtitle as NSString).size(withAttributes: [.font: hintFont]).width) > column
    }

    /// The side of the photo in Slack's account header.
    package static let personAvatar: CGFloat = 36
    /// The account header's space above the photo.
    private static let personTop: CGFloat = 8
    /// The account header's space under its last line or photo.
    private static let personBottom: CGFloat = 12
    /// The name's line in Slack's account header.
    private static let personNameLine: CGFloat = 22.5
    /// Each line under the name.
    private static let personLine: CGFloat = 18
    /// From the name's line top to the middle of the first line under it, as Slack's presence line.
    private static let personFirstLine: CGFloat = 33
    /// From the middle of the last line to the header's foot.
    private static let personFoot: CGFloat = 22.25
    /// From the name's line top to the middle of the address in Slack's workspace header.
    private static let workspaceFirstLine: CGFloat = 28
    /// The workspace header's space under its photo.
    private static let workspaceBottom: CGFloat = 8.75
    /// The height of Slack's workspace header: its photo, with the name and address beside it.
    package static let workspaceHeight: CGFloat = personTop + personAvatar + workspaceBottom
    /// From the card's edge to the name, past the photo.
    private static let personTextInset: CGFloat = 72
    /// The status field's inset from the card's sides.
    private static let fieldInset: CGFloat = 20
    /// The status field's height.
    private static let fieldHeight: CGFloat = 40.5
    /// The space under the status field.
    private static let fieldGap: CGFloat = 8
    /// The square the status field's glyph is centred in, after its border.
    private static let fieldGlyphSlot: CGFloat = 40

    /// The account header's presence is artwork, separate from the words read by VoiceOver.
    package enum Presence: Sendable {
        case active
        case away
    }

    /// The height of Slack's account header with `lines` lines under the name.
    package static func personHeight(lines: Int) -> CGFloat {
        let text = lines == 0 ? personNameLine + personBottom : personFirstLine + CGFloat(lines - 1) * personLine + personFoot
        return max(personTop + personAvatar + personBottom, personTop - 1 + text)
    }

    /// The height of Slack's status field row, its gap under it included.
    package static var fieldRowHeight: CGFloat { fieldHeight + fieldGap }

    /// The type and semantic ink for the current appearance.
    package struct Look {
        /// The primary title font.
        package let font: NSFont
        /// Secondary labels and keyboard equivalents.
        package let hintFont: NSFont
        /// The submenu disclosure.
        package let chevronFont: NSFont
        /// The menu's opaque fill.
        package let fill: NSColor
        /// Its border and separator ink.
        package let edge: NSColor
        /// The background of a highlighted row.
        package let highlight: NSColor
        /// Text and symbols over the highlighted background.
        package let selected: NSColor
        /// Unselected text and symbols.
        package let body: NSColor
        /// Disabled items and secondary labels.
        package let subtle: NSColor
        /// Destructive item text and symbols.
        package let destructive: NSColor
        /// A section heading's words.
        package let heading: NSColor
        /// A chosen option's title, subtitle and check.
        package let chosen: NSColor
        /// The template check a chosen option shows before its title, drawn at its own size.
        package let check: NSImage?
        /// The template arrow a row with a submenu shows at its trailing side, drawn at its own size in `heading` ink;
        /// without one the row shows `chevronFont`'s › in the hint's ink.
        package let submenuArrow: NSImage?
        /// The account header's name font; the title font without one.
        package let nameFont: NSFont?
        /// The account header's name ink; `body` without one.
        package let name: NSColor?
        /// The workspace header's name font, drawn in `body` ink; `nameFont` without one.
        package let workspaceNameFont: NSFont?
        /// The status field's fill; the card's without one.
        package let fieldFill: NSColor?
        /// The status field's words; `subtle` without one.
        package let placeholder: NSColor?
        /// The template glyph at the status field's start.
        package let fieldGlyph: NSImage?
        /// The status field's border; `edge` without one.
        package let fieldEdge: NSColor?
        /// The status field's border while lit; its rest border without one.
        package let fieldEdgeLit: NSColor?
        /// The account header's presence dot.
        package let presence: NSColor?

        /// Supplies the current type and colour roles when the card is drawn.
        package init(
            font: NSFont, hintFont: NSFont, chevronFont: NSFont, fill: NSColor, edge: NSColor,
            highlight: NSColor, selected: NSColor, body: NSColor, subtle: NSColor, destructive: NSColor,
            heading: NSColor, chosen: NSColor, check: NSImage?, submenuArrow: NSImage? = nil, nameFont: NSFont? = nil,
            name: NSColor? = nil, fieldFill: NSColor? = nil, placeholder: NSColor? = nil, fieldGlyph: NSImage? = nil,
            fieldEdge: NSColor? = nil, fieldEdgeLit: NSColor? = nil, presence: NSColor? = nil, workspaceNameFont: NSFont? = nil
        ) {
            self.workspaceNameFont = workspaceNameFont
            self.presence = presence
            self.fieldEdge = fieldEdge
            self.fieldEdgeLit = fieldEdgeLit
            self.nameFont = nameFont
            self.name = name
            self.fieldFill = fieldFill
            self.placeholder = placeholder
            self.fieldGlyph = fieldGlyph
            self.font = font
            self.hintFont = hintFont
            self.chevronFont = chevronFont
            self.fill = fill
            self.edge = edge
            self.highlight = highlight
            self.selected = selected
            self.body = body
            self.subtle = subtle
            self.destructive = destructive
            self.heading = heading
            self.chosen = chosen
            self.check = check
            self.submenuArrow = submenuArrow
        }
    }

    /// One action's content and visible state.
    package struct Item {
        /// Menu title, excluding any trailing column.
        package let title: String
        /// Secondary text under the title.
        package let subtitle: String?
        /// A shortcut or right-aligned detail.
        package let trailing: String?
        /// A portrait or a symbol at the start of the row.
        package let image: NSImage?
        /// Whether the row is able to act.
        package let isEnabled: Bool
        /// Whether the pointer or keyboard highlights it.
        package let isHighlighted: Bool
        /// Whether the action uses the destructive role.
        package let isDestructive: Bool
        /// Whether the row leads to another card.
        package let hasSubmenu: Bool
        /// Whether the row is there to be read, not chosen (why some people may not read a message): drawn in body ink,
        /// its title and subtitle wrapped over the lines they need (`informationHeight`), never dimmed as disabled.
        package let isInformation: Bool
        /// Whether the row heads the options under it: its words in `heading` ink and the hint font, never lit.
        package let isHeading: Bool
        /// Whether the row is the chosen one of its options: its words in `chosen` ink after Slack's check.
        package let isChosen: Bool
        /// In a card of tiles (`AppKitMenuCardTiles`), the colours of the round tile its image shows in; nil for a plain
        /// glyph in the titles' ink.
        package let tile: AppKitMenuCardTiles.Tile?
        /// Whether the row is Slack's account header: the photo, the name in the name font, the subtitle's lines under it.
        package let isPerson: Bool
        /// Whether the account header is Slack's workspace header, its address closer under the name.
        package let isWorkspace: Bool
        /// Presence displayed on the first line under an account name, when known.
        package let presence: Presence?
        /// Whether the row is Slack's status field: a bordered box with the field glyph before the title.
        package let isField: Bool
        /// Whether the row is one of Slack's notification levels: check, 20 pt glyph, title and wrapped subtitle.
        package let isLevel: Bool
        /// The steps of indentation before its title.
        package let indent: Int
        /// The part of the title drawn in bold.
        package let emphasis: String?
        /// Whether the row is one of Slack's recent conversations: its picture or glyph, then its name in bold.
        package let isRecent: Bool
        /// How far above the row's usual line its title and hint sit.
        package let titleRise: CGFloat

        /// Creates the visible part of a native menu item.
        package init(
            title: String, subtitle: String?, trailing: String?, image: NSImage?,
            isEnabled: Bool, isHighlighted: Bool, isDestructive: Bool, hasSubmenu: Bool, isInformation: Bool = false,
            isHeading: Bool = false, isChosen: Bool = false, tile: AppKitMenuCardTiles.Tile? = nil, isPerson: Bool = false,
            isWorkspace: Bool = false, isField: Bool = false, isLevel: Bool = false, indent: Int = 0, emphasis: String? = nil,
            isRecent: Bool = false, titleRise: CGFloat = 0, presence: Presence? = nil
        ) {
            self.presence = presence
            self.titleRise = titleRise
            self.isRecent = isRecent
            self.emphasis = emphasis
            self.isLevel = isLevel
            self.indent = indent
            self.isPerson = isPerson
            self.isWorkspace = isWorkspace
            self.isField = isField
            self.tile = tile
            self.isInformation = isInformation
            self.isHeading = isHeading
            self.isChosen = isChosen
            self.title = title
            self.subtitle = subtitle
            self.trailing = trailing
            self.image = image
            self.isEnabled = isEnabled
            self.isHighlighted = isHighlighted
            self.isDestructive = isDestructive
            self.hasSubmenu = hasSubmenu
        }
    }

    /// Applies the rounded surface shadow while letting it extend beyond the card, whose corners are `radius` round.
    package static func install(on view: NSView, radius: CGFloat = cornerRadius) {
        view.wantsLayer = true
        view.layer?.cornerRadius = radius
        view.layer?.masksToBounds = false
        view.shadow = shadow()
    }

    /// Slack's shadow under its menu card and emoji picker: black at 18 percent, 12 pt blur, 4 pt down.
    @MainActor
    package static func shadow() -> NSShadow {
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.18)
        shadow.shadowOffset = NSSize(width: 0, height: -4)
        shadow.shadowBlurRadius = 12
        return shadow
    }

    /// Draws the card, its rows, the highlight and the separators; with `tiles`, as Slack's Create menu
    /// (`AppKitMenuCardTiles`).
    package static func draw(
        frames: [CGRect], in viewport: MenuCardViewport, offset: CGFloat, symbols: Bool, look: Look, tiles: AppKitMenuCardTiles.Look? = nil,
        itemAt: (Int) -> Item?
    ) {
        let bounds = viewport.bounds
        let radius = tiles == nil ? cornerRadius : AppKitMenuCardTiles.cornerRadius
        let card = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        look.fill.setFill()
        card.fill()
        NSGraphicsContext.saveGraphicsState()
        card.addClip()
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: viewport.listClip).addClip()
        for (index, frame) in frames.enumerated() where !viewport.isPinned(frame) {
            draw(frame, in: viewport, offset: offset, symbols: symbols, look: look, tiles: tiles) { itemAt(index) }
        }
        drawScrollSigns(viewport, offset: offset, look: look)
        NSGraphicsContext.restoreGraphicsState()
        for (index, frame) in frames.enumerated() where viewport.isPinned(frame) {
            draw(frame, in: viewport, offset: offset, symbols: symbols, look: look, tiles: tiles) { itemAt(index) }
        }
        NSGraphicsContext.restoreGraphicsState()
        look.edge.setStroke()
        card.lineWidth = 1
        card.stroke()
    }

    /// The height of the fade at a scrolling edge.
    package static let scrollFade: CGFloat = 20
    /// The scroller knob's width and its inset from the card's trailing edge.
    package static let scrollerWidth: CGFloat = 4

    /// A list that scrolls says so (the lead's decision of 2026-11-24): the edge with more rows beyond it fades into the
    /// card's fill, and a knob at the trailing edge shows where the visible part lies in the whole list.
    private static func drawScrollSigns(_ viewport: MenuCardViewport, offset: CGFloat, look: Look) {
        guard viewport.scrolls else {
            return
        }
        let clip = viewport.listClip
        let clear = look.fill.withAlphaComponent(0)
        if viewport.hasMoreAbove(at: offset), let gradient = NSGradient(starting: look.fill, ending: clear) {
            let band = CGRect(x: clip.minX, y: clip.minY, width: clip.width, height: scrollFade)
            gradient.draw(from: CGPoint(x: band.midX, y: band.minY), to: CGPoint(x: band.midX, y: band.maxY), options: [])
        }
        if viewport.hasMoreBelow(at: offset), let gradient = NSGradient(starting: clear, ending: look.fill) {
            let band = CGRect(x: clip.minX, y: clip.maxY - scrollFade, width: clip.width, height: scrollFade)
            gradient.draw(from: CGPoint(x: band.midX, y: band.minY), to: CGPoint(x: band.midX, y: band.maxY), options: [])
        }
        if let knob = viewport.scrollerKnob(at: offset, width: scrollerWidth, inset: scrollerWidth) {
            look.subtle.withAlphaComponent(0.7).setFill()
            NSBezierPath(roundedRect: knob, xRadius: scrollerWidth / 2, yRadius: scrollerWidth / 2).fill()
        }
    }

    /// Draws a visible row without changing its text alignment when the viewport clips it.
    private static func draw(
        _ frame: CGRect, in viewport: MenuCardViewport, offset: CGFloat, symbols: Bool, look: Look, tiles: AppKitMenuCardTiles.Look?,
        itemAt: () -> Item?
    ) {
        guard !viewport.visible(frame, offset: offset).isEmpty else { return }
        let rect = viewport.drawn(frame, offset: offset)
        if let item = itemAt() {
            if let tiles, item.isHeading {
                AppKitMenuCardTiles.drawHeading(item.title, in: rect, look: tiles)
            } else if let tiles {
                AppKitMenuCardTiles.drawRow(item, in: rect, look: tiles)
            } else {
                draw(item, in: rect, symbols: symbols, look: look)
            }
        } else {
            look.edge.setFill()
            NSRect(x: rect.minX, y: rect.midY - 0.5, width: rect.width, height: 1).fill()
        }
    }

    /// Where an information row's title starts below the row's top: where a one-line row's title sits.
    private static func informationTitleTop(font: NSFont) -> CGFloat {
        (rowHeight - ceil(font.ascender - font.descender)) / 2
    }

    /// The heights of an information row's wrapped title and subtitle in a text column `width` wide.
    package static func informationLines(title: String, subtitle: String?, width: CGFloat, font: NSFont, hintFont: NSFont) -> (title: CGFloat, subtitle: CGFloat) {
        func height(_ text: String, _ font: NSFont) -> CGFloat {
            guard !text.isEmpty else { return 0 }
            let bounds = NSAttributedString(string: text, attributes: [.font: font]).boundingRect(
                with: NSSize(width: max(width, 1), height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin])
            return ceil(bounds.height)
        }
        return (height(title, font), height(subtitle ?? "", hintFont))
    }

    /// An information row's height in a text column `width` wide: its whole title and subtitle, at least a row's.
    package static func informationHeight(title: String, subtitle: String?, width: CGFloat, font: NSFont, hintFont: NSFont) -> CGFloat {
        let lines = informationLines(title: title, subtitle: subtitle, width: width, font: font, hintFont: hintFont)
        let top = informationTitleTop(font: font)
        let text = lines.title + (lines.subtitle > 0 ? informationGap + lines.subtitle : 0)
        return max(rowHeight, ceil(top + text + top))
    }

    /// The space between an information row's title and its subtitle.
    private static let informationGap: CGFloat = 2

    /// Draws an information row: its symbol, then its title and subtitle wrapped in body ink.
    private static func drawInformation(_ item: Item, in rect: NSRect, symbols: Bool, look: Look) {
        if let image = item.image {
            let slot = NSRect(x: symbolInset, y: rect.minY + (rowHeight - symbolSide) / 2, width: symbolSide, height: symbolSide)
            Self.draw(image, in: slot, tint: image.isTemplate ? look.body : nil)
        }
        let leading = symbols ? titleInset : plainTitleInset
        let width = max(rect.maxX - trailingInset - leading, 1)
        let lines = informationLines(title: item.title, subtitle: item.subtitle, width: width, font: look.font, hintFont: look.hintFont)
        let top = rect.minY + informationTitleTop(font: look.font)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        NSAttributedString(string: item.title, attributes: [.font: look.font, .foregroundColor: look.body, .paragraphStyle: paragraph])
            .draw(with: NSRect(x: leading, y: top, width: width, height: lines.title), options: [.usesLineFragmentOrigin])
        if let subtitle = item.subtitle, !subtitle.isEmpty {
            NSAttributedString(string: subtitle, attributes: [.font: look.hintFont, .foregroundColor: look.body, .paragraphStyle: paragraph])
                .draw(with: NSRect(x: leading, y: top + lines.title + informationGap, width: width, height: lines.subtitle), options: [.usesLineFragmentOrigin])
        }
    }

    /// Draws a section heading: its words in the hint font and `heading` ink where the titles start, a point below the
    /// middle of its row.
    private static func drawHeading(_ item: Item, in rect: NSRect, symbols: Bool, look: Look) {
        let leading = titleLeading(hasImage: false, indent: item.indent)
        let lineHeight = ceil(look.hintFont.ascender - look.hintFont.descender)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let words = NSAttributedString(string: item.title, attributes: [.font: look.hintFont, .foregroundColor: look.heading, .paragraphStyle: paragraph])
        let top = rect.minY + (rect.height - lineHeight) / 2 + headingDrop
        words.draw(with: NSRect(x: leading, y: top, width: max(rect.maxX - trailingInset - leading, 0), height: lineHeight + 1),
                   options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    /// Draws Slack's account header: the photo at the plain inset, the name beside it and each subtitle line under that.
    private static func drawPerson(_ item: Item, in rect: NSRect, look: Look) {
        if let image = item.image {
            Self.draw(image, in: NSRect(x: plainTitleInset, y: rect.minY + personTop, width: personAvatar, height: personAvatar), tint: nil)
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let width = max(rect.maxX - trailingInset - personTextInset, 1)
        let nameFont = (item.isWorkspace ? look.workspaceNameFont : nil) ?? look.nameFont ?? look.font
        let nameInk = item.isWorkspace ? look.body : look.name ?? look.body
        let top = rect.minY + personTop - 1
        let name = NSAttributedString(string: item.title, attributes: [.font: nameFont, .foregroundColor: nameInk, .paragraphStyle: paragraph])
        let nameText = ceil(nameFont.ascender - nameFont.descender)
        name.draw(with: NSRect(x: personTextInset, y: top + (personNameLine - nameText) / 2, width: width, height: nameText + 1),
                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        let lineText = ceil(look.hintFont.ascender - look.hintFont.descender)
        for (index, line) in (item.subtitle ?? "").split(separator: "\n").enumerated() {
            let middle = top + (item.isWorkspace ? workspaceFirstLine : personFirstLine) + CGFloat(index) * personLine
            var inset: CGFloat = 0
            if index == 0, let presence = item.presence {
                let dot = CGRect(x: personTextInset, y: middle - 4.5, width: 9, height: 9)
                switch presence {
                case .active:
                    (look.presence ?? look.heading).setFill()
                    NSBezierPath(ovalIn: dot).fill()
                case .away:
                    let ring = NSBezierPath(ovalIn: dot.insetBy(dx: 0.75, dy: 0.75))
                    ring.lineWidth = 1.5
                    look.heading.setStroke()
                    ring.stroke()
                }
                inset = 14
            }
            let text = NSAttributedString(string: String(line), attributes: [.font: look.hintFont, .foregroundColor: look.heading, .paragraphStyle: paragraph])
            text.draw(with: NSRect(x: personTextInset + inset, y: middle - lineText / 2, width: max(1, width - inset), height: lineText + 1),
                      options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }

    /// Draws Slack's status field: a bordered box, its glyph, the title as its prompt and any key hint; lit, border and words brighten.
    private static func drawField(_ item: Item, in rect: NSRect, look: Look) {
        let box = NSRect(x: fieldInset, y: rect.minY, width: rect.width - 2 * fieldInset, height: fieldHeight)
        let lit = item.isHighlighted && item.isEnabled
        let shape = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: cornerRadius, yRadius: cornerRadius)
        (look.fieldFill ?? look.fill).setFill()
        shape.fill()
        let rest = look.fieldEdge ?? look.edge
        (lit ? look.fieldEdgeLit ?? rest : rest).setStroke()
        shape.lineWidth = 1
        shape.stroke()
        let ink = lit ? look.name ?? look.body : item.isEnabled ? look.placeholder ?? look.subtle : look.subtle
        if let glyph = look.fieldGlyph {
            let size = glyph.size
            let slot = NSRect(x: box.minX + 1, y: box.minY, width: fieldGlyphSlot, height: box.height)
            Self.draw(glyph, in: NSRect(x: slot.midX - size.width / 2, y: slot.midY - size.height / 2, width: size.width, height: size.height), tint: ink)
        }
        let leading = box.minX + 1 + fieldGlyphSlot
        var right = box.maxX - 12
        if let trailing = item.trailing {
            let hint = NSAttributedString(string: trailing, attributes: [.font: look.hintFont, .foregroundColor: look.subtle])
            let size = hint.size()
            hint.draw(at: NSPoint(x: right - size.width, y: box.minY + (box.height - size.height) / 2))
            right -= size.width + 12
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let text = ceil(look.font.ascender - look.font.descender)
        NSAttributedString(string: item.title, attributes: [.font: look.font, .foregroundColor: ink, .paragraphStyle: paragraph])
            .draw(with: NSRect(x: leading, y: box.minY + (box.height - text) / 2, width: max(right - leading, 0), height: text + 1),
                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    /// Draws one item's row.
    private static func draw(_ item: Item, in rect: NSRect, symbols: Bool, look: Look) {
        if item.isPerson {
            drawPerson(item, in: rect, look: look)
            return
        }
        if item.isField {
            drawField(item, in: rect, look: look)
            return
        }
        if item.isInformation {
            drawInformation(item, in: rect, symbols: symbols, look: look)
            return
        }
        if item.isHeading {
            drawHeading(item, in: rect, symbols: symbols, look: look)
            return
        }
        if item.isLevel {
            drawLevel(item, in: rect, look: look)
            return
        }
        if item.isRecent {
            drawRecent(item, in: rect, look: look)
            return
        }
        let lit = item.isHighlighted && item.isEnabled
        if lit {
            look.highlight.setFill()
            rect.fill()
        }
        let ink: NSColor =
            if lit { look.selected } else if !item.isEnabled { look.subtle } else if item.isChosen { look.chosen } else if item.isDestructive {
                look.destructive
            } else { look.body }
        let quiet = lit ? look.selected : item.isChosen ? look.chosen : look.subtle
        let lineTop = rect.minY + (rowHeight - ceil(look.font.ascender - look.font.descender)) / 2 - item.titleRise
        if let image = item.image {
            let side = symbolSide
            let slot = NSRect(x: symbolInset, y: rect.minY + (rowHeight - side) / 2, width: side, height: side)
            Self.draw(image, in: slot, tint: image.isTemplate ? ink : nil)
        }
        if item.isChosen, let check = look.check {
            let size = check.size
            let frame = NSRect(x: checkSlot.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height)
            Self.draw(check, in: frame, tint: ink)
        }
        let leading = titleLeading(hasImage: item.image != nil, indent: item.indent)
        var titleRight = rect.maxX - trailingInset
        if item.hasSubmenu, let arrow = look.submenuArrow {
            let slot = NSRect(x: titleRight - submenuArrowSlot, y: rect.minY + (rowHeight - submenuArrowSlot) / 2, width: submenuArrowSlot, height: submenuArrowSlot)
            let size = arrow.size
            let tint = lit ? look.selected : item.isEnabled ? look.heading : look.subtle
            Self.draw(arrow, in: NSRect(x: slot.midX - size.width / 2, y: slot.midY - size.height / 2, width: size.width, height: size.height), tint: tint)
            titleRight = slot.minX
        } else if item.hasSubmenu {
            let chevron = NSAttributedString(string: "›", attributes: [.font: look.chevronFont, .foregroundColor: quiet])
            let size = chevron.size()
            chevron.draw(at: NSPoint(x: titleRight - size.width, y: rect.minY + (rowHeight - size.height) / 2 - 1))
            titleRight -= size.width + 12
        }
        if let trailing = item.trailing {
            let hint = NSAttributedString(string: trailing, attributes: [.font: look.hintFont, .foregroundColor: quiet])
            let size = hint.size()
            // A hint sits on the title's baseline; one narrower than Slack's hint box is centred in it.
            let box = max(size.width, hintBoxWidth)
            hint.draw(at: NSPoint(x: titleRight - box + (box - size.width) / 2, y: lineTop + look.font.ascender - look.hintFont.ascender))
            titleRight -= box + 12
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let title = NSMutableAttributedString(string: item.title, attributes: [.font: look.font, .foregroundColor: ink, .paragraphStyle: paragraph])
        if let emphasis = item.emphasis, let range = item.title.range(of: emphasis, options: .backwards) {
            title.addAttribute(.font, value: Self.bold(look.font), range: NSRange(range, in: item.title))
        }
        title.draw(with: NSRect(x: leading, y: lineTop, width: max(titleRight - leading, 0), height: ceil(look.font.ascender - look.font.descender) + 1), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        if let subtitle = item.subtitle, !subtitle.isEmpty {
            let under = NSAttributedString(string: subtitle, attributes: [.font: look.hintFont, .foregroundColor: quiet, .paragraphStyle: paragraph])
            under.draw(with: NSRect(x: leading, y: rect.minY + 24, width: max(rect.maxX - trailingInset - leading, 0), height: 18), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }

    /// `font` in its family's bold face.
    /// Draws one of Slack's recent conversations: the lit fill, a room's template glyph or a picture, then the name in bold,
    /// on a line a point above the row's middle.
    private static func drawRecent(_ item: Item, in rect: NSRect, look: Look) {
        let lit = item.isHighlighted && item.isEnabled
        if lit {
            look.highlight.setFill()
            rect.fill()
        }
        let ink = lit ? look.selected : look.body
        let centre = rect.midY - recentRise
        var leading = recentImageInset
        if let image = item.image {
            let side = image.isTemplate ? recentGlyphSide : symbolSide
            Self.draw(image, in: NSRect(x: recentImageInset, y: centre - side / 2, width: side, height: side), tint: image.isTemplate ? ink : nil)
            leading += side + recentTitleGap
        }
        let font = bold(look.font)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let lineHeight = ceil(font.ascender - font.descender)
        NSAttributedString(string: item.title, attributes: [.font: font, .foregroundColor: ink, .paragraphStyle: paragraph])
            .draw(with: NSRect(x: leading, y: centre - lineHeight / 2, width: max(rect.maxX - trailingInset - leading, 0), height: lineHeight + 1),
                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    private static func bold(_ font: NSFont) -> NSFont {
        if let family = font.familyName, let face = NSFont(name: family + "-Bold", size: font.pointSize) { return face }
        let descriptor = font.fontDescriptor.addingAttributes([.traits: [NSFontDescriptor.TraitKey.weight: NSFont.Weight.bold]])
        return NSFont(descriptor: descriptor, size: font.pointSize) ?? font
    }

    /// Draws a notification level: the check before a chosen one, its 20 pt glyph, its title and its subtitle wrapped
    /// under it, all in `chosen` ink when chosen; else the title in body ink and the subtitle in `heading` ink.
    private static func drawLevel(_ item: Item, in rect: NSRect, look: Look) {
        let lit = item.isHighlighted && item.isEnabled
        if lit {
            look.highlight.setFill()
            rect.fill()
        }
        let ink = lit ? look.selected : !item.isEnabled ? look.subtle : item.isChosen ? look.chosen : look.body
        let quiet = lit ? look.selected : item.isChosen ? look.chosen : look.heading
        if item.isChosen, let check = look.check {
            let size = check.size
            Self.draw(check, in: NSRect(x: checkSlot.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height), tint: ink)
        }
        if let image = item.image {
            let side = symbolSide
            Self.draw(image, in: NSRect(x: symbolInset, y: rect.midY - side / 2, width: side, height: side), tint: image.isTemplate ? ink : nil)
        }
        let subtitled = item.subtitle?.isEmpty == false
        // A level with no subtitle starts its title where the card's other rows with symbols do.
        let leading = subtitled ? levelTitleInset : titleInset
        let width = max(rect.maxX - trailingInset - leading, 1)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let titleLine = ceil(look.font.ascender - look.font.descender)
        NSAttributedString(string: item.title, attributes: [.font: look.font, .foregroundColor: ink, .paragraphStyle: paragraph])
            .draw(with: NSRect(x: leading, y: rect.minY - 1 + (rowHeight - titleLine) / 2, width: width, height: titleLine + 1),
                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        if subtitled, let subtitle = item.subtitle {
            let wrap = NSMutableParagraphStyle()
            wrap.lineBreakMode = .byWordWrapping
            wrap.minimumLineHeight = 16.25
            wrap.maximumLineHeight = 16.25
            NSAttributedString(string: subtitle, attributes: [.font: look.hintFont, .foregroundColor: quiet, .paragraphStyle: wrap])
                .draw(with: NSRect(x: levelTitleInset, y: rect.minY + 25, width: width, height: rect.maxY - rect.minY - 25),
                      options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }

    /// Draws `image` in `slot`, a template image in `tint`.
    private static func draw(_ image: NSImage, in slot: NSRect, tint: NSColor?) {
        let fit = min(slot.width / max(image.size.width, 1), slot.height / max(image.size.height, 1))
        let scale = image.isTemplate ? min(fit, max(slot.width, slot.height) / max(image.size.width, image.size.height, 1)) : fit
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        let frame = NSRect(x: slot.midX - size.width / 2, y: slot.midY - size.height / 2, width: size.width, height: size.height)
        guard let tint else {
            image.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            return
        }
        let tinted = NSImage(size: size, flipped: false) { @Sendable rect in
            image.draw(in: rect)
            tint.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        tinted.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}
