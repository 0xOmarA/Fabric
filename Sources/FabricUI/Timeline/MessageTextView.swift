package import AppKit
package import FabricComponents
package import FabricTextLayout
package import FabricCore
package import FabricRichText
internal import FabricPresentation
internal import FabricPlatform
internal import FabricStrings

/// Draws one message's prepared Core Text lines and lets the user select, copy and follow what they show (ES 1.8.5,
/// 1.7.8): text selection within the message, copy as plain text and RTF, Look Up, Services, link and pill clicks,
/// spoiler reveal, and the images of inline pictures and custom emotes with their tooltips (`image_packs.md`).
///
/// The view only draws what `PreparedText` computed off the main actor: lines with `CTLineDraw`, decorations behind
/// and over them, and selection rectangles; every range it uses comes from that one prepared text and lies on
/// grapheme boundaries, so no text API ever receives a range that splits a cluster (C97). It is not an accessibility
/// element of its own: its links and pills are children of the row's element (`regionElements`), so VoiceOver reads
/// the message once and can still activate each link.
///
/// ```swift
/// textView.show(prepared)
/// textView.onActivate = { target in handler.open(target) }
/// ```
package final class MessageTextView: FlippedProgrammaticView, NSServicesMenuRequestor {
    /// What activating a link, pill or disclosure does; spoilers are revealed in place.
    package var onActivate: (RegionTarget) -> Void = { _ in }
    /// The person or room mention under the pointer, anchored to the hit fragment of its text.
    var onMentionHover: ((MessageTextView, (target: MentionTarget, anchor: CGRect)?) -> Void)?
    /// The drawing role for plain runs, including a notice's body or the `metaText` of a pending echo (DESIGN 3.12.1).
    package var textRole = ColourRole.bodyText {
        didSet {
            if textRole != oldValue {
                needsDisplay = true
            }
        }
    }
    /// The pill target that names the account's user on another person's message, which draws amber (DESIGN C41); nil
    /// on the account's own messages and where no pill names it.
    package var ownMention: MentionTarget? {
        didSet {
            if ownMention != oldValue {
                needsDisplay = true
            }
        }
    }
    /// The lines drawn, once prepared.
    private var prepared: PreparedText?
    /// The accessibility elements of the shown text's links and pills, kept while it shows (`regionElements`).
    private var regions: (text: PreparedText, revealed: Set<SpoilerID>, elements: [(InteractiveRegion, TextRegionElement)])?
    /// The selected text.
    private var selection = TextSelection.none
    private var revealed: Set<SpoilerID> = []
    /// What the current mouse press started.
    private var press = PressState.idle
    /// The index in the shown text's `interactiveRegions` of the link the pointer is on, drawn underlined (C41); nil
    /// when the pointer is on none.
    private var hoveredLink: Int?
    /// Where the pointer was last followed, so an enter and the move AppKit sends with it at the same point cost one hit
    /// test, not two.
    private var followed: CGPoint?
    /// The one text in the app that shows a link underlined: one pointer lights at most one link, so a text that lights
    /// one turns off the link another text still shows.
    private static weak var lit: MessageTextView?
    /// The inline images of the shown text: their interests, the images delivered and the tooltip views.
    private var inline = ShownInlineImages()
    /// The tooltip views over the shown text's formulas, each with its LaTeX source (C41).
    private var mathsTips: [PassThroughView] = []
    /// The tooltip views over the shown text's web links, each with the address the link really goes to (ES 1.7.4), so
    /// hovering a link whose text shows another address tells the truth before any click.
    private var linkTips: [PassThroughView] = []
    /// The copy buttons over the shown text's code blocks with the code each copies; the one under the pointer shows,
    /// as Slack's does on a hovered block.
    private var codeCopies: [(button: IconButton, box: CGRect, code: String)] = []
    /// Where inline pictures and custom emotes get their images; nil when the timeline shows no media, and their slots
    /// keep the placeholder. Changing it moves the shown text's interest to the new source.
    package var inlineImages: TimelineInlineImages? {
        didSet {
            guard inlineImages !== oldValue else {
                return
            }
            releaseInlineImages(from: oldValue)
            requestInlineImages()
        }
    }

    /// A message inside a navigation card draws the same lines but the card owns the whole click.
    private let displayOnly: Bool

    package override init(frame frameRect: NSRect) {
        displayOnly = false
        super.init(frame: frameRect)
        setAccessibilityElement(false)
    }

    package init(displayOnly: Bool) {
        self.displayOnly = displayOnly
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    package override func hitTest(_ point: NSPoint) -> NSView? {
        displayOnly ? nil : super.hitTest(point)
    }

    /// The pointer's shape over the text: the pointing hand over a link or pill, as Slack shows it.
    package let pointerCursor = PointerCursor()
    /// The tracking area that follows the pointer for its shape.
    private var cursorTracking: NSTrackingArea?

    /// Tracks the pointer for its shape over links and pills.
    package override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard !displayOnly else { return }
        if let cursorTracking {
            removeTrackingArea(cursorTracking)
        }
        let area = NSTrackingArea(
            rect: .zero, options: [.cursorUpdate, .mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        cursorTracking = area
    }

    /// The shape for the pointer at `point` (window coordinates): the pointing hand over a link, a mention pill or a
    /// room pill where a click would reach it (not over a spoiler already revealed, whose click selects, nor under
    /// something lying over the text), the arrow elsewhere. The window's hit test runs only over a region.
    package func cursor(at point: CGPoint) -> PointerShape {
        reachableRegion(at: point) == nil ? .arrow : .pointingHand
    }

    /// The link or pill under `point` (window coordinates), if any: a message's context menu opened there leads with it.
    /// One under a covered spoiler is none, so the menu offers nothing the person has not seen.
    package func linkTarget(at point: CGPoint) -> RegionTarget? {
        let local = convert(point, from: nil)
        guard let prepared, let region = prepared.region(at: LayoutPoint(x: local.x, y: local.y), revealed: revealed) else {
            return nil
        }
        switch region.target {
        case .mention(.roomNotification, _), .spoiler, .disclosure: return nil
        case .link, .mention: return region.target
        }
    }

    /// The pointer came over the text: its shape and the underline follow.
    package override func cursorUpdate(with event: NSEvent) {
        follow(event.locationInWindow)
    }

    /// The pointer entered the text.
    package override func mouseEntered(with event: NSEvent) {
        follow(event.locationInWindow)
    }

    /// The pointer moved over the text, onto or off a link.
    package override func mouseMoved(with event: NSEvent) {
        let point = event.locationInWindow
        follow(point)
        // A link can arrive under the pointer while reading or typing. Only
        // movement within the text asks for an interactive preview.
        guard let onMentionHover, let index = hoveredLink, let region = prepared?.interactiveRegions[index],
            case .mention(let target, _) = region.target else { return }
        switch target {
        case .user, .room:
            let local = convert(point, from: nil)
            let anchor = region.rects.lazy.map(\.cgRect).first { $0.contains(local) }
            onMentionHover(self, anchor.map { (target, $0) })
        case .event, .roomNotification:
            break
        }
    }

    /// The pointer left the text.
    package override func mouseExited(with event: NSEvent) {
        followed = nil
        pointerCursor.leave()
        pointerIsAt(nil)
    }

    /// The pointer is at `point` (window coordinates): the shape is the hand over a region a click reaches, and a link
    /// there is underlined. One window hit test, and only over a region.
    private func follow(_ point: CGPoint) {
        guard point != followed else {
            return
        }
        followed = point
        showCodeCopy(at: point)
        let region = reachableRegion(at: point)
        if !codeCopies.contains(where: { !$0.button.isHidden && $0.button.frame.contains(convert(point, from: nil)) }) {
            pointerCursor.follow(region == nil ? .arrow : .pointingHand)
        }
        underline(region.flatMap(linkIndex(of:)))
    }

    /// Shows the copy button of the code block under `point` (window coordinates) and hides the others.
    private func showCodeCopy(at point: CGPoint?) {
        let local = point.map { convert($0, from: nil) }
        for copy in codeCopies {
            let shows = local.map(copy.box.contains) ?? false
            if copy.button.isHidden == shows {
                copy.button.isHidden = !shows
            }
        }
    }

    /// Places a hidden copy button in each code block's top trailing corner of the shown text, in place of those of the
    /// text shown before: Slack's 28 pt icon button, inset from the box's edges.
    private func placeCodeCopies() {
        codeCopies.forEach { $0.button.removeFromSuperview() }
        let side = IconButtonShape.header.side
        codeCopies = (prepared?.codeBlocks ?? []).enumerated().map { index, block in
            let button = IconButton(image: IconOutline.codeCopy.image(side: Self.codeCopyGlyph), label: L10n.actionCopy(), shape: .header)
            let box = block.box.cgRect
            button.frame = NSRect(x: box.maxX - Self.codeCopyInset - side, y: box.minY + Self.codeCopyInset, width: side, height: side)
            button.tag = index
            button.target = self
            button.action = #selector(copyCode(_:))
            button.isHidden = true
            addSubview(button)
            return (button, box, block.code)
        }
    }

    /// A code block's copy button's inset from the block's top and trailing edges.
    private static let codeCopyInset: CGFloat = 5
    /// The copy glyph's canvas, Slack's small icon button's.
    private static let codeCopyGlyph: CGFloat = 15

    /// Copies the code of the block whose button was clicked.
    @objc private func copyCode(_ sender: NSButton) {
        guard codeCopies.indices.contains(sender.tag) else {
            return
        }
        copyPasteboard.clearContents()
        copyPasteboard.setString(codeCopies[sender.tag].code, forType: .string)
    }

    /// The pointer is at `point` (window coordinates), or nowhere over the text: the link under it is drawn underlined
    /// and every other link is not. Only links and clickable pills, only where a
    /// click there would reach it (the rule of the hover); none while a press is selecting text. A change redraws the
    /// two links' rectangles and nothing else, and nothing is laid out again.
    package func pointerIsAt(_ point: CGPoint?) {
        showCodeCopy(at: point)
        underline(point.flatMap(reachableRegion(at:)).flatMap(linkIndex(of:)))
    }

    /// The rows moved under a pointer that may not have (a scroll, the rows changing): `text`, the message text under
    /// the pointer at `point` if any, decides its underline again, and a link lit in another text of `container` goes.
    package static func pointerRested(at point: CGPoint?, over text: MessageTextView?, in container: NSView) {
        if let lit, lit !== text, lit.isDescendant(of: container) {
            lit.pointerIsAt(nil)
        }
        if let owner = TimelineHoverPreview.shared.owner as? MessageTextView, owner !== text, owner.isDescendant(of: container) {
            TimelineHoverPreview.shared.leave(owner)
        }
        text?.pointerIsAt(point)
    }

    /// The link drawn underlined, if any (tests read it).
    package var underlinedLink: RegionTarget? {
        guard let prepared, let hoveredLink, prepared.interactiveRegions.indices.contains(hoveredLink) else {
            return nil
        }
        return prepared.interactiveRegions[hoveredLink].target
    }

    /// Where the underline of the hovered link is drawn, one rectangle per line of the link, in the view's coordinates
    /// (tests read them).
    package var underlineFrames: [CGRect] {
        guard let prepared, let hoveredLink, prepared.interactiveRegions.indices.contains(hoveredLink) else {
            return []
        }
        return prepared.underline(of: prepared.interactiveRegions[hoveredLink]).map(\.cgRect)
    }

    /// The region under `point` (window coordinates) that a click there reaches, if any (`PreparedText.region(at:revealed:)`):
    /// a covered spoiler before the link inside it, never a spoiler already revealed (its click selects), not under
    /// something lying over the text.
    private func reachableRegion(at point: CGPoint) -> Int? {
        let local = convert(point, from: nil)
        guard let prepared, let index = prepared.regionIndex(at: LayoutPoint(x: local.x, y: local.y), revealed: revealed),
            prepared.interactiveRegions[index].target != .mention(.roomNotification), receivesClick(at: point)
        else {
            return nil
        }
        return index
    }

    /// `index` when the region there is a link or an interactive mention, which underlines on hover.
    private func linkIndex(of index: Int) -> Int? {
        switch prepared?.interactiveRegions[index].target {
        case .link, .mention(.user, _), .mention(.room, _): index
        default: nil
        }
    }

    /// Shows the link at `index` underlined, none when nil, and lights it in no other text.
    private func underline(_ index: Int?) {
        let next: Int? = if case .selecting = press { nil } else { index }
        guard next != hoveredLink else {
            return
        }
        if hoveredLink != nil { onMentionHover?(self, nil) }
        let before = underlineFrames
        hoveredLink = next
        for rect in before + underlineFrames {
            setNeedsDisplay(rect.insetBy(dx: -1, dy: -1))
        }
        HoverWork.lookChanges += 1
        if next != nil {
            if let other = Self.lit, other !== self {
                other.pointerIsAt(nil)
            }
            Self.lit = self
        } else if Self.lit === self {
            Self.lit = nil
        }
    }

    /// Each link's and pill's rectangles in the view's coordinates, with what activating it does (tests read them).
    package var regionFrames: [(target: RegionTarget, rects: [CGRect])] {
        (prepared?.interactiveRegions ?? []).map { region in
            (region.target, region.rects.map { CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) })
        }
    }

    /// The view takes key status to copy its selection.
    package override var acceptsFirstResponder: Bool {
        true
    }

    /// The prepared text shown, if any.
    package var text: PreparedText? {
        prepared
    }

    /// The words a search result marks in this message (3.6.5): drawn on `searchMatchFill` behind the text while the
    /// result is the one chosen.
    package var matches: [String] = [] {
        didSet {
            if matches != oldValue {
                needsDisplay = true
            }
        }
    }

    /// The words of a message the account's keyword rules highlighted (`MentionsOfYou.keywords`): drawn on
    /// `mentionSelfFill` behind the text, as Slack marks a keyword alert's words pale yellow (`messages/025`).
    package var keywords: [String] = [] {
        didSet {
            if keywords != oldValue {
                needsDisplay = true
            }
        }
    }

    /// The ranges of the shown text `keywords` marks: each keyword wherever it stands as whole words, whatever its case,
    /// on grapheme boundaries.
    package var keywordRanges: [FabricTextLayout.TextRange] {
        guard let prepared, !keywords.isEmpty else {
            return []
        }
        let string = prepared.attributedString.string as NSString
        var ranges: [FabricTextLayout.TextRange] = []
        for keyword in keywords where !keyword.isEmpty {
            var search = NSRange(location: 0, length: string.length)
            while search.length > 0 {
                let found = string.range(of: keyword, options: [.caseInsensitive], range: search)
                guard found.location != NSNotFound else {
                    break
                }
                if Self.isWordBoundary(before: found.location, in: string) && Self.isWordBoundary(before: found.location + found.length, in: string) {
                    ranges.append(prepared.snapped(found.location..<(found.location + found.length)))
                }
                let next = found.location + max(found.length, 1)
                search = NSRange(location: next, length: string.length - next)
            }
        }
        return ranges
    }

    /// Whether the position `index` of `string` lies between a word character (`[A-Za-z0-9_]`) and a character that is
    /// not one, or at an end: the push rules' word boundary (`push_rules.md`).
    private static func isWordBoundary(before index: Int, in string: NSString) -> Bool {
        func isWord(_ at: Int) -> Bool {
            guard at >= 0, at < string.length, let scalar = Unicode.Scalar(string.character(at: at)) else {
                return false
            }
            return scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || scalar == "_")
        }
        return !(isWord(index - 1) && isWord(index))
    }

    /// The ranges of the shown text `matches` marks, on grapheme boundaries: only those on the lines shown, so a match
    /// in the part of a message folded behind Show More draws no mark beside it (the owner's report 10 of 2026-11-22:
    /// a highlight is never drawn without its word), and none above them when a search result shows the lines around
    /// its match (`PreparedText.window`).
    package var matchedRanges: [FabricTextLayout.TextRange] {
        guard let prepared, !matches.isEmpty, let shownStart = prepared.lines.first?.range.lowerBound.utf16Offset,
            let shownEnd = prepared.lines.last?.range.upperBound.utf16Offset
        else {
            return []
        }
        let string = prepared.attributedString.string
        return SearchSuggestionRules.matchedRanges(in: string, query: matches.joined(separator: " ")).compactMap { range in
            let utf16 = NSRange(range, in: string)
            guard utf16.location >= shownStart, NSMaxRange(utf16) <= shownEnd else {
                return nil
            }
            return prepared.snapped(utf16.location..<(utf16.location + utf16.length))
        }
    }

    /// The text the in-app marks read (`SuiteMarkedText`): the prepared text.
    package var suiteText: String {
        prepared?.attributedString.string ?? ""
    }

    /// The marked ranges the in-app marks read (`SuiteMarkedText`), in UTF-16 units of `suiteText`.
    package var suiteMarkedRanges: [NSRange] {
        matchedRanges.map { NSRange(location: $0.lowerBound.utf16Offset, length: $0.upperBound.utf16Offset - $0.lowerBound.utf16Offset) }
    }

    /// The selected range, if any.
    package var selectedRange: FabricTextLayout.TextRange? {
        switch selection {
        case .none: nil
        case .range(let range): range
        }
    }

    /// The quiet mark after the last word ("(edited)"), its glyphs' box, in the view's coordinates.
    package var metaFrames: [CGRect] {
        guard let prepared else { return [] }
        return zip(prepared.lines, prepared.lineInks).flatMap { line, ink in
            ink.filter { $0.role == .meta }.map { segment in
                CGRect(x: line.origin.x + segment.start, y: line.glyphTop, width: segment.end - segment.start,
                       height: line.metrics.ascent + line.metrics.descent)
            }
        }
    }

    /// Reserve Copy before the pointer enters the block so the message bar never moves
    /// into the path to the button while it is appearing.
    var codeCopyFrames: [CGRect] { codeCopies.map { $0.button.frame } }

    /// Each line's words, as wide as they are, in the view's coordinates.
    package var lineFrames: [CGRect] {
        prepared?.lines.map { CGRect(x: $0.origin.x, y: $0.top, width: $0.metrics.width, height: $0.bottom - $0.top) } ?? []
    }

    /// Shows `text`, or nothing while it is being prepared; a new text clears the selection and the revealed spoilers,
    /// releases the inline images of the old text and asks for those of the new one (ES 1.8.5: a reused row holds no
    /// interest of the text it showed before). Showing the same text again asks again for its inline images if they
    /// were suspended.
    package func show(_ text: PreparedText?) {
        guard text !== prepared else {
            resumeInlineImages()
            return
        }
        TimelineHoverPreview.shared.discard(self)
        releaseInlineImages(from: inlineImages)
        prepared = text
        selection = .none
        revealed = []
        hoveredLink = nil
        followed = nil
        if Self.lit === self {
            Self.lit = nil
        }
        requestInlineImages()
        if !displayOnly {
            placeMathsTips()
            placeLinkTips()
            placeCodeCopies()
        }
        needsDisplay = true
    }

    /// Shows `text`, the same words laid out again at another width (the window or the thread panel resized): the
    /// selection, the revealed spoilers and the inline images, delivered or on their way, stay, and only the tooltip
    /// views move to where the new lines put their words. Showing a new text at every frame of a drag cleared the
    /// selection and asked for every emote again, which drew its placeholder until the image came back (2026-11-17).
    /// The words are compared as characters: a text typeset at another width carries other paragraph attributes. Other
    /// words, or no words, are shown as `show(_:)` shows them.
    package func reflow(_ text: PreparedText?) {
        guard let text, let shown = prepared, text !== shown, shown.attributedString.string == text.attributedString.string else {
            show(text)
            return
        }
        TimelineHoverPreview.shared.discard(self)
        prepared = text
        for tip in inline.tips {
            tip.removeFromSuperview()
        }
        inline.tips = placeInlineTips()
        if !displayOnly {
            placeMathsTips()
            placeLinkTips()
            placeCodeCopies()
        }
        needsDisplay = true
    }

    /// Places a tooltip view over each rectangle of each web link of the shown text, showing the address it goes to
    /// (`LinkURL.shownAddress`), in place of those of the text shown before.
    private func placeLinkTips() {
        linkTips.forEach { $0.removeFromSuperview() }
        linkTips = (prepared?.interactiveRegions ?? []).flatMap { region -> [PassThroughView] in
            guard case .link(let link) = region.target else {
                return []
            }
            return region.rects.map { rect in
                let tip = PassThroughView.tooltip(frame: rect.cgRect)
                tip.toolTip = link.url.shownAddress
                addSubview(tip)
                return tip
            }
        }
    }

    /// Places a tooltip view over each rectangle of each formula of the shown text, showing its LaTeX source as a
    /// standard tooltip (DESIGN C41: hovering a formula shows its source, typeset or shown as its fallback), in place of
    /// those of the text shown before. Their geometry comes from the prepared text; nothing is laid out.
    private func placeMathsTips() {
        mathsTips.forEach { $0.removeFromSuperview() }
        mathsTips = (prepared?.maths ?? []).flatMap { formula in
            formula.rects.map { rect in
                let tip = PassThroughView.tooltip(frame: rect.cgRect)
                tip.toolTip = formula.source.revealForDisplay()
                addSubview(tip)
                return tip
            }
        }
    }

    /// Releases the inline image interest of the shown text and forgets its images and tooltips, keeping the text: the
    /// row view left the table and waits in AppKit's reuse queue, where it must hold no interest (ES 1.8.5, C78).
    package func suspendInlineImages() {
        releaseInlineImages(from: inlineImages)
        inline.interest = .suspended
    }

    /// Asks again for the inline images of the shown text after `suspendInlineImages` (the row view is back in the
    /// table); a view whose interest was never suspended keeps what it holds.
    package func resumeInlineImages() {
        guard case .suspended = inline.interest else {
            return
        }
        inline.interest = .held
        requestInlineImages()
        needsDisplay = true
    }

    /// What hovering `point` (the view's coordinates) shows: the tooltip of the inline image under it (an emote's title,
    /// else the alt text), of the formula under it (its LaTeX source), or of the web link under it (the address it goes
    /// to).
    package func toolTip(at point: CGPoint) -> String? {
        (inline.tips + mathsTips + linkTips).first { $0.frame.contains(point) }?.toolTip
    }

    /// Whether the inline image of `source` has arrived (tests and diagnostics).
    package func hasInlineImage(_ source: MxcUri) -> Bool {
        inline.images[source] != nil
    }

    /// Selects every character.
    package override func selectAll(_ sender: Any?) {
        guard let prepared else {
            return
        }
        select(prepared.fullRange)
    }

    package func select(_ range: FabricTextLayout.TextRange) {
        selection = range.isEmpty ? .none : .range(range)
        needsDisplay = true
    }

    /// Reveals a spoiler in place.
    package func reveal(_ spoiler: SpoilerID) {
        guard revealed.insert(spoiler).inserted else {
            return
        }
        needsDisplay = true
    }

    /// Whether the shown text holds a spoiler not revealed yet: VoiceOver hears it as hidden and the message offers
    /// Reveal Spoiler.
    package var hasCoveredSpoiler: Bool {
        prepared?.interactiveRegions.contains { region in
            guard case .spoiler(let spoiler) = region.target else {
                return false
            }
            return !revealed.contains(spoiler)
        } ?? false
    }

    /// Reveals every spoiler of the shown text (VoiceOver's Reveal Spoiler, Space on the message the arrows chose); its
    /// words and links are read and reachable from then on.
    package func revealAllSpoilers() {
        for region in prepared?.interactiveRegions ?? [] {
            if case .spoiler(let spoiler) = region.target {
                reveal(spoiler)
            }
        }
    }

    package func isRevealed(_ spoiler: SpoilerID) -> Bool {
        revealed.contains(spoiler)
    }

    /// Activates the region `target`: reveals a spoiler; opens or closes a `details` block through the responder chain,
    /// where the timeline that shows the message lays it out again with the block toggled; hands anything else (and a
    /// block no timeline takes) to `onActivate`.
    package func activate(_ target: RegionTarget) {
        switch target {
        case .spoiler(let spoiler):
            reveal(spoiler)
        case .disclosure(let block) where tryToPerform(#selector(TimelineViewController.toggleDetailsBlock(_:)), with: DetailsBlockClick(block: block, text: self)):
            return
        case .link, .mention, .disclosure:
            onActivate(target)
        }
    }

    /// Redraws ink and decorations when the window appearance changes or a theme is applied in place.
    package override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// Draws the selection, the decorations behind the text, the lines, the typeset formulas (W12.6), and the
    /// decorations over them, so a spoiler still covers a formula inside it.
    package override func draw(_ dirtyRect: NSRect) {
        guard let prepared, let context = NSGraphicsContext.current?.cgContext else {
            return
        }
        draw(prepared, in: dirtyRect, context: context)
    }

    /// Paints exactly the lines passed by the layout engine, in the component's current clip.
    private func draw(_ prepared: PreparedText, in dirtyRect: NSRect, context: CGContext) {
        if case .range(let range) = selection {
            // Slack's selection fills the whole line box, not the glyphs' height.
            let fill = FabricColor.color(.textSelection)
            for rect in prepared.selectionRects(for: range) {
                var band = rect.cgRect
                if let line = prepared.lines.first(where: { band.midY >= $0.top && band.midY <= $0.bottom }) {
                    band.origin.y = line.top
                    band.size.height = line.bottom - line.top
                }
                MessageBodyInk.Decoration.plain.draw(in: band, fill: fill)
            }
        }
        let highlighted = keywordRanges
        if !highlighted.isEmpty {
            let fill = FabricColor.color(.mentionSelfFill)
            for range in highlighted {
                for rect in prepared.selectionRects(for: range) {
                    MessageBodyInk.Decoration.inlinePlate.draw(in: rect.cgRect, fill: fill)
                }
            }
        }
        var matchBoxes: [CGFloat: [CGRect]] = [:]
        let marked = matchedRanges
        if !marked.isEmpty {
            let fill = FabricColor.color(.searchMatchFill)
            for range in marked {
                for rect in prepared.selectionRects(for: range) {
                    // Slack's match box is the font's height on the line, square-cornered.
                    var box = rect.cgRect
                    if let line = prepared.lines.first(where: { $0.top <= box.midY && box.midY < $0.bottom }) {
                        box.origin.y = line.glyphTop
                        box.size.height = line.metrics.ascent + line.metrics.descent
                        matchBoxes[line.origin.y, default: []].append(box)
                    }
                    MessageBodyInk.Decoration.plain.draw(in: box, fill: fill)
                }
            }
        }
        for decoration in prepared.decorations where TextDecorationStyle.isBehindText(decoration.kind) {
            draw(decoration, in: context)
        }
        // Every run takes the context's fill (`kCTForegroundColorFromContextAttributeName`), so Core Text never sets a
        // colour of its own and none leaks from a link into the words after it. Plain runs draw in the body text role,
        // resolved now in the view's appearance, as are links, pills and inline code. A sender's explicit colour stays
        // on its runs. Each stretch draws the line clipped to those runs. CTLineDraw draws their underlines too.
        let ink = FabricColor.color(textRole).cgColor
        let ownPills = TextDecorationStyle.ownPillRects(in: prepared, ownMention: ownMention)
        let ownInk = FabricColor.color(.mentionSelfText).cgColor
        let roomPills = TextDecorationStyle.roomPillRects(in: prepared)
        func colour(of segment: LineInkSegment, in line: PreparedLine) -> CGColor {
            switch segment.role {
            case .link: return FabricColor.color(.link).cgColor
            case .mention:
                if TextDecorationStyle.ink(of: segment, in: line, ownPills: ownPills) == .ownMention {
                    return ownInk
                }
                return TextDecorationStyle.ink(of: segment, in: line, ownPills: roomPills) == .ownMention
                    ? FabricColor.color(.link).cgColor : FabricColor.color(.mentionOtherText).cgColor
            case .roomMention: return FabricColor.color(.bodyText).cgColor
            case .inlineCode: return FabricColor.color(.inlineCodeText).cgColor
            case .codeBlock: return FabricColor.color(.codeText).cgColor
            case .searchMatch: return FabricColor.color(.searchMatchText).cgColor
            case .meta: return FabricColor.color(.editedMarkText).cgColor
            case nil: break
            }
            return switch TextDecorationStyle.ink(of: segment, in: line, ownPills: ownPills) {
            case .body: ink
            case .ownMention: ownInk
            case .named(let named): named
            }
        }
        for (line, lineInks) in zip(prepared.lines, prepared.lineInks) where line.bottom >= dirtyRect.minY && line.top <= dirtyRect.maxY {
            let segments = lineInks.map { segment in
                MessageBodyInk.Segment(start: segment.start, colour: colour(of: segment, in: line))
            }
            let baseline = CGPoint(x: line.origin.x, y: line.origin.y)
            MessageBodyInk.draw(line.line, baseline: baseline, segments: segments, fallback: ink, bounds: bounds, in: context)
            // Search cards already shape the match with its own ink. In the conversation
            // keep the existing line breaks and use that ink only within the marked words.
            if !matchBoxes.isEmpty, let boxes = matchBoxes[baseline.y], !lineInks.contains(where: { $0.role == .searchMatch }) {
                context.saveGState()
                context.clip(to: boxes)
                MessageBodyInk.draw(line.line, baseline: baseline, segments: [], fallback: FabricColor.color(.searchMatchText).cgColor, bounds: bounds, in: context)
                context.restoreGState()
            }
        }
        // A formula without a colour of its own takes the body's ink, as the words around it do.
        MessageBodyInk.drawMaths(with: ink, in: context) { prepared.drawMaths(in: context) }
        if case .mention(let target, _) = underlinedLink {
            let colour: ColourRole
            switch target {
            case .user: colour = target == ownMention ? .mentionSelfText : .mentionOtherText
            case .room: colour = .link
            case .event, .roomNotification: colour = .link
            }
            context.setFillColor(FabricColor.color(colour).cgColor)
            for frame in underlineFrames where frame.intersects(dirtyRect) { context.fill(frame) }
        }
        for decoration in prepared.decorations where !TextDecorationStyle.isBehindText(decoration.kind) {
            draw(decoration, in: context)
        }
    }

    /// Draws one decoration in its system colour, skipping revealed spoilers; an inline image that has arrived is
    /// drawn instead of its placeholder.
    private func draw(_ decoration: TextDecoration, in context: CGContext) {
        if case .spoiler(let spoiler) = decoration.kind, revealed.contains(spoiler) {
            return
        }
        if case .inlineImage(let image) = decoration.kind, let decoded = inline.images[image.source] {
            for rect in decoration.rects {
                MessageBodyInk.drawInlineImage(decoded, in: rect.cgRect, context: context)
            }
            return
        }
        let fill = TextDecorationStyle.color(of: decoration.kind, ownMention: ownMention)
        let plate: MessageBodyInk.Decoration =
            switch decoration.kind {
            case .codeBlock: .codeBlock(edge: FabricColor.color(.codeBlockEdge))
            case .inlineCode: .inlineCode(edge: FabricColor.color(.inlineCodeEdge), width: InlineCodeLayout.border, radius: InlineCodeLayout.radius)
            case .pill: .mention
            case .spoiler: .spoiler(surface: FabricColor.color(.cardBackground))
            case .highlight, .inlineImage: .inlinePlate
            case .quoteBar: .quote
            case .strikethrough, .rule: .plain
            case .listBullet(.disc): .disc
            case .listBullet(.circle): .ring(width: CGFloat(InlineCodeLayout.bulletStroke))
            case .listBullet(.square): .plain
            }
        for rect in decoration.rects {
            plate.draw(in: rect.cgRect, fill: fill)
        }
    }

    /// Asks `inlineImages` for each distinct inline image of the shown text, at the largest slot it fills, and places a
    /// tooltip view over every slot whose image has a tooltip.
    private func requestInlineImages() {
        guard let prepared else {
            return
        }
        var slots: [InlineImageSlot] = []
        for decoration in prepared.decorations {
            guard case .inlineImage(let image) = decoration.kind else {
                continue
            }
            let side = decoration.rects.map { max($0.width, $0.height) }.max() ?? 0
            if let index = slots.firstIndex(where: { $0.image.source == image.source }) {
                slots[index].side = max(slots[index].side, side)
            } else {
                slots.append(InlineImageSlot(image: image, side: side))
            }
        }
        inline.tips = placeInlineTips()
        guard let inlineImages else {
            return
        }
        for slot in slots {
            let source = slot.image.source
            let token = inlineImages.subscribe(slot.image, points: slot.side) { [weak self] decoded in
                self?.inlineImageArrived(decoded, for: source)
            }
            inline.tokens.append(token)
        }
    }

    /// Places a tooltip view over every slot of the shown text whose inline image has a tooltip; the views placed.
    private func placeInlineTips() -> [PassThroughView] {
        (prepared?.decorations ?? []).flatMap { decoration -> [PassThroughView] in
            guard case .inlineImage(let image) = decoration.kind, let tooltip = image.tooltip else {
                return []
            }
            return decoration.rects.map { rect in
                let tip = PassThroughView.tooltip(frame: rect.cgRect)
                tip.toolTip = tooltip.revealForDisplay()
                addSubview(tip)
                return tip
            }
        }
    }

    /// Releases the shown text's inline image interests with `source`, forgets the images and removes the tooltips.
    private func releaseInlineImages(from source: TimelineInlineImages?) {
        for token in inline.tokens {
            source?.release(token)
        }
        for tip in inline.tips {
            tip.removeFromSuperview()
        }
        inline = ShownInlineImages()
    }

    /// Keeps an image that arrived and redraws its slots.
    private func inlineImageArrived(_ image: CGImage, for source: MxcUri) {
        inline.images[source] = image
        needsDisplay = true
    }

    /// Starts a click on a region or a selection.
    package override func mouseDown(with event: NSEvent) {
        // A control-click is a secondary click: it opens the message's context menu, never a selection or a link.
        guard let prepared, !event.modifierFlags.contains(.control) else {
            super.mouseDown(with: event)
            return
        }
        let point = layoutPoint(of: event)
        if let region = prepared.region(at: point, revealed: revealed), region.target != .mention(.roomNotification) {
            press = .region(region.target, start: point)
            return
        }
        let byWord = event.clickCount == 2
        press = .selecting(start: point, byWord: byWord)
        underline(nil)
        onSelectionBegan?()
        select(selectionRange(at: point, in: prepared, byWord: byWord))
    }

    /// Uses AppKit's double-click boundaries and limits them to the part of the message that is shown.
    private func selectionRange(at point: LayoutPoint, in text: PreparedText, byWord: Bool) -> FabricTextLayout.TextRange {
        if byWord, let index = text.glyphIndex(at: point), let first = text.lines.first, let last = text.lines.last {
            let plain = NSAttributedString(string: text.attributedString.string)
            let word = plain.doubleClick(at: index.utf16Offset)
            let start = max(word.location, first.range.lowerBound.utf16Offset)
            let end = min(NSMaxRange(word), last.range.upperBound.utf16Offset)
            return text.snapped(start..<end)
        }
        return text.range(from: point, to: point)
    }

    /// A drag selection that leaves this message: the transcript extends it through the messages the pointer reaches,
    /// given the pointer in window coordinates; true while it does (B-130). Nil where the text stands alone.
    package var onDragAcross: ((NSPoint) -> Bool)?
    /// The drag that `onDragAcross` heard ended.
    package var onDragEnded: (() -> Void)?
    /// Copy while the selection spans messages: the transcript writes the passage; true when it did.
    package var onCopySpan: (() -> Bool)?

    /// Selects from where the drag started to this text's end (`towardEnd`) or its start, as the first message of a
    /// selection that goes on through the next messages (B-130).
    package func selectFromPress(towardEnd: Bool) {
        guard let prepared, case .selecting(let start, let byWord) = press else {
            return
        }
        let anchor = selectionRange(at: start, in: prepared, byWord: byWord)
        let range = towardEnd
            ? anchor.lowerBound.utf16Offset..<prepared.fullRange.upperBound.utf16Offset
            : prepared.fullRange.lowerBound.utf16Offset..<anchor.upperBound.utf16Offset
        select(prepared.snapped(range))
    }

    /// Selects from this text's start (`fromStart`) or its end to the pointer at `windowPoint`, as the message a drag
    /// from another message reached.
    package func select(reaching windowPoint: NSPoint, fromStart: Bool) {
        guard let prepared else {
            return
        }
        let point = convert(windowPoint, from: nil)
        select(prepared.range(from: LayoutPoint(x: point.x, y: point.y), towardEnd: !fromStart))
    }

    /// A press began a selection here: a selection that spanned messages ends.
    package var onSelectionBegan: (() -> Void)?

    package func clearSelection() {
        guard case .range = selection else {
            return
        }
        selection = .none
        needsDisplay = true
    }

    /// The selected text, as Copy writes it.
    package var selectedText: String? {
        guard let prepared, case .range(let range) = selection else {
            return nil
        }
        return prepared.text(in: range)
    }

    /// Extends the selection while the mouse is dragged.
    package override func mouseDragged(with event: NSEvent) {
        guard let prepared else {
            return
        }
        let point = layoutPoint(of: event)
        switch press {
        case .selecting(let start, let byWord):
            dragSelection(from: start, to: point, in: prepared, byWord: byWord, windowPoint: event.locationInWindow)
        case .region(_, let start):
            press = .selecting(start: start, byWord: false)
            dragSelection(from: start, to: point, in: prepared, byWord: false, windowPoint: event.locationInWindow)
        case .idle:
            return
        }
    }

    private func dragSelection(from start: LayoutPoint, to point: LayoutPoint, in text: PreparedText, byWord: Bool, windowPoint: NSPoint) {
        underline(nil)
        guard onDragAcross?(windowPoint) != true else {
            return
        }
        let anchor = selectionRange(at: start, in: text, byWord: byWord)
        let end = selectionRange(at: point, in: text, byWord: byWord)
        let lower = min(anchor.lowerBound, end.lowerBound)
        let upper = max(anchor.upperBound, end.upperBound)
        select(text.snapped(lower.utf16Offset..<upper.utf16Offset))
    }

    /// Ends a press: a click on a region activates it; a click that selected nothing (it ended where it began, on no
    /// region) is a plain click on the message, which `onPlainClick` hears.
    package override func mouseUp(with event: NSEvent) {
        let ended = press
        press = .idle
        if case .selecting = ended {
            onDragEnded?()
        }
        // A drag that selected text showed no underline; the link under the pointer where it ends shows it again.
        pointerIsAt(event.locationInWindow)
        switch ended {
        case .region(let target, _):
            activate(target)
        case .selecting(let start, let byWord):
            let end = layoutPoint(of: event)
            if !byWord, event.clickCount == 1, abs(end.x - start.x) < Self.clickSlop, abs(end.y - start.y) < Self.clickSlop {
                onPlainClick?()
            }
        case .idle:
            return
        }
    }

    /// How far a press may move and still be a click, not a selection drag.
    static let clickSlop: Double = 3
    /// A plain click on the message: no drag, no region (a link, a pill, a picture) under it.
    package var onPlainClick: (() -> Void)?

    /// Where Copy writes: the general pasteboard; tests give one of their own and never touch the person's clipboard.
    package var copyPasteboard = NSPasteboard.general

    /// The message's rich text, which a copy of the whole text carries as HTML so a paste keeps its formatting.
    package var copyDocument: RichDocument?

    /// Copies the selection as plain text.
    @objc package func copy(_ sender: Any?) {
        if onCopySpan?() == true {
            return
        }
        guard let prepared, case .range(let range) = selection else {
            return
        }
        copyPasteboard.clearContents()
        _ = writeSelection(of: prepared, range: range, to: copyPasteboard)
    }

    /// Shows the dictionary definition of the selection (Look Up, force click or Control-Command-D).
    package override func quickLook(with event: NSEvent) {
        guard let prepared, case .range(let range) = selection, let first = prepared.selectionRects(for: range).first else {
            return
        }
        showDefinition(for: lookUpText(of: prepared, range: range), at: CGPoint(x: first.x, y: first.maxY))
    }

    /// The text Look Up is handed for `range`: its plain text with no attribute of Core Text's, which AppKit's text system
    /// cannot read (a `CTParagraphStyle` under the paragraph style key ended the app on Copy, owner 2026-11-14).
    package func lookUpText(of prepared: PreparedText, range: FabricTextLayout.TextRange) -> NSAttributedString {
        .init(string: prepared.text(in: range))
    }

    /// The text Look Up is handed for the current selection, if there is one (tests).
    package var lookUpTextOfSelection: NSAttributedString? {
        guard let prepared, case .range(let range) = selection else {
            return nil
        }
        return lookUpText(of: prepared, range: range)
    }

    /// Offers the selection to the Services menu as text.
    package override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Any? {
        if returnType == nil, sendType == .string, case .range = selection {
            return self
        }
        return super.validRequestor(forSendType: sendType, returnType: returnType)
    }

    /// Writes the selection for a service.
    package func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard let prepared, case .range(let range) = selection else {
            return false
        }
        return writeSelection(of: prepared, range: range, to: pboard)
    }

    /// The message's text is never replaced by a service.
    package func readSelection(from pboard: NSPasteboard) -> Bool {
        false
    }

    /// Accessibility elements for the message's links and pills, children of `parent` (the message's element) and
    /// framed in it. The same elements come back for as long as the text shows: an assistive application in another
    /// process asks for their role, label and frame after this call returned, and an element made anew on each call
    /// would be gone by then (it reads as an element with no role and no name).
    package func regionElements(parent: NSView) -> [NSAccessibilityElement] {
        guard let prepared else {
            regions = nil
            return []
        }
        if regions?.text !== prepared || regions?.revealed != revealed {
            let shown = revealed
            let made = prepared.interactiveRegions.compactMap { region -> (InteractiveRegion, TextRegionElement)? in
                switch region.target {
                case .mention(.roomNotification, _):
                    return nil
                case .link, .mention:
                    // A link or pill under a covered spoiler is no element: VoiceOver would read and press what the
                    // person has not chosen to see.
                    guard !Self.isCovered(region, in: prepared, revealed: shown) else {
                        return nil
                    }
                    let rect = region.rects.reduce(NSRect.null) { $0.union($1.cgRect) }
                    return (region, TextRegionElement(label: prepared.text(in: region.range), target: region.target, rect: rect, view: self))
                case .spoiler, .disclosure:
                    return nil
                }
            }
            regions = (prepared, revealed, made)
        }
        let elements = regions?.elements.map(\.1) ?? []
        for element in elements {
            element.setAccessibilityParent(parent)
        }
        return elements
    }

    /// Writes the plain text of `range` to `pasteboard`, with the message's HTML when `range` is the whole text.
    ///
    /// The prepared text is Core Text's: its paragraph styles are `CTParagraphStyle`s under the key AppKit reads as
    /// `NSParagraphStyle`, and it carries colours as `CGColor`s and run delegates. AppKit's RTF writer, handed it, threw on
    /// the paragraph style and ended the app on every Copy of a selection (owner, 2026-11-14). A rich form needs a string
    /// built afresh from AppKit's own attributes; until then a copy is its plain text.
    private func writeSelection(of prepared: PreparedText, range: FabricTextLayout.TextRange, to pasteboard: NSPasteboard) -> Bool {
        if range == prepared.fullRange, let copyDocument {
            pasteboard.setString(HTMLSerializer.html(copyDocument), forType: .html)
        }
        return pasteboard.setString(prepared.text(in: range), forType: .string)
    }

    /// Whether `region` lies under a spoiler `revealed` does not hold: a press at the middle of its first rectangle
    /// reaches a covered spoiler.
    private static func isCovered(_ region: InteractiveRegion, in prepared: PreparedText, revealed: Set<SpoilerID>) -> Bool {
        guard let rect = region.rects.first,
            let reached = prepared.region(at: LayoutPoint(x: rect.x + rect.width / 2, y: rect.y + rect.height / 2), revealed: revealed)
        else {
            return false
        }
        if case .spoiler = reached.target {
            return true
        }
        return false
    }

    /// The event's location in the text's coordinates.
    private func layoutPoint(of event: NSEvent) -> LayoutPoint {
        let point = convert(event.locationInWindow, from: nil)
        return LayoutPoint(x: point.x, y: point.y)
    }

    /// Whether a click at `point`, in this view's coordinates, would activate a link, a pill, a spoiler or a disclosure:
    /// a surface that shows the message as one target (a search result) lets those clicks through to the text and takes
    /// every other one itself.
    package func activatesRegion(at point: CGPoint) -> Bool {
        guard let region = prepared?.region(at: LayoutPoint(x: point.x, y: point.y), revealed: revealed) else { return false }
        return region.target != .mention(.roomNotification)
    }
}

/// A link or pill of a message as an accessibility element: role link, its visible text as label, and pressing it
/// activates the target as a click does.
///
/// `NSAccessibilityElement` is not main-actor isolated, so neither is this subclass; assistive applications call it
/// on the main thread, where pressing reaches the view.
package nonisolated final class TextRegionElement: NSAccessibilityElement {
    /// The target pressed.
    package let target: RegionTarget
    /// Where the text draws it, in the view's own coordinates.
    package let rect: NSRect
    /// The view that activates it.
    private weak var view: MessageTextView?

    /// An element for `target` showing `label`, drawn at `rect` of `view`; `regionElements` gives it its parent.
    init(label: String, target: RegionTarget, rect: NSRect, view: MessageTextView) {
        self.target = target
        self.rect = rect
        self.view = view
        super.init()
        setAccessibilityElement(true)
        setAccessibilityRole(.link)
        setAccessibilityLabel(label)
    }

    /// The link's frame on the screen, where the text draws it now (`ViewDrawnFrame`). A frame handed over in the
    /// parent's space when the parent's children were read stayed where the message was then, and was read from the
    /// flipped parent's bottom: a click at its middle after later messages pushed the message up met something else.
    override package func accessibilityFrame() -> NSRect {
        let view = view
        let rect = rect
        return MainActor.assumeIsolated {
            ViewDrawnFrame.onScreen(rect, of: view)
        }
    }

    /// Enabled: an element of the app's own (no view) answers false by default, which VoiceOver reads as "dimmed" and a
    /// strict client refuses to press; a link or pill always takes its press.
    override package func isAccessibilityEnabled() -> Bool {
        true
    }

    /// Activates the link or pill.
    package override func accessibilityPerformPress() -> Bool {
        let view = view
        let target = target
        return MainActor.assumeIsolated {
            guard let view else {
                return false
            }
            view.activate(target)
            return true
        }
    }
}

/// The ink a stretch of a line draws in.
nonisolated package enum SegmentInk: Equatable {
    /// The body's text role.
    case body
    /// `mentionSelfText`: the stretch is a pill naming the account's user.
    case ownMention
    /// The colour the layout baked into its runs (a link, a mention, a sender's colour).
    case named(CGColor)
}

/// The colours and layering of text decorations. Package access so tests can check that a pill draws behind its text
/// in a tint no link gets (`mentions.md`: mentions look different from other links).
package enum TextDecorationStyle {
    /// Whether a decoration sits behind the lines (backgrounds) rather than over them.
    package static func isBehindText(_ kind: DecorationKind) -> Bool {
        switch kind {
        case .pill, .inlineCode, .highlight, .codeBlock, .quoteBar, .rule, .inlineImage, .listBullet: true
        case .spoiler, .strikethrough: false
        }
    }

    /// The colour of a decoration, a design role resolved for the current appearance (DESIGN C41): a pill naming
    /// `ownMention`, the account's user on another person's message, and `@room`, which names everyone as Slack's @here
    /// does (`messages/024`), take the yellow fill; every other pill the blue one; code takes its fills, quotes their
    /// bar, rules the hairline.
    package static func color(of kind: DecorationKind, ownMention: MentionTarget? = nil) -> NSColor {
        switch kind {
        case .pill(let target) where target == ownMention || target == .roomNotification: FabricColor.color(.mentionSelfFill)
        // A room's pill is Slack's channel link: its highlight fill.
        case .pill(.room): FabricColor.color(.activityPillFill)
        case .pill: FabricColor.color(.mentionOtherFill)
        case .spoiler: FabricColor.color(.spoilerMask)
        case .inlineCode: FabricColor.color(.inlineCodeFill)
        case .codeBlock: FabricColor.color(.codeBlockFill)
        case .highlight(let color):
            NSColor(srgbRed: CGFloat(color.red) / 255, green: CGFloat(color.green) / 255, blue: CGFloat(color.blue) / 255, alpha: 1)
        case .strikethrough: FabricColor.color(.bodyText)
        case .inlineImage: SystemColour.tertiaryLabel.color
        case .quoteBar: FabricColor.color(.quoteBar)
        case .rule: FabricColor.color(.hairline)
        case .listBullet: FabricColor.color(.bodyText)
        }
    }

    /// The rectangles of the pills naming a room, whose words draw in the link ink as Slack's channel links do.
    package static func roomPillRects(in prepared: PreparedText) -> [CGRect] {
        prepared.decorations.filter { if case .pill(.room) = $0.kind { true } else { false } }.flatMap(\.rects).map(\.cgRect)
    }

    /// The rectangles of the pills naming `ownMention` (the account's user on another person's message), in the text's
    /// coordinates; none where nothing names it.
    package static func ownPillRects(in prepared: PreparedText, ownMention: MentionTarget?) -> [CGRect] {
        guard let ownMention else {
            return []
        }
        return prepared.decorations.filter { $0.kind == .pill(ownMention) }.flatMap(\.rects).map(\.cgRect)
    }

    /// The ink of `segment` of `line` (DESIGN C41): runs in the context's fill draw in the body's role; a stretch inside
    /// one of `ownPills` takes `mentionSelfText` over the mention ink the layout baked; any other keeps its baked colour
    /// (a link's and a pill's are the `link` and `mentionOtherText` roles', `TextInks.roles`).
    package static func ink(of segment: LineInkSegment, in line: PreparedLine, ownPills: [CGRect]) -> SegmentInk {
        guard let named = segment.colour else {
            return .body
        }
        let stretch = CGRect(x: line.origin.x + segment.start, y: line.top, width: segment.end - segment.start, height: line.bottom - line.top)
        return ownPills.contains { $0.insetBy(dx: 0.5, dy: 0.5).intersects(stretch) } ? .ownMention : .named(named)
    }
}

/// A click on a `details` block's summary in a message's text, sent up the responder chain to the timeline showing it.
package final class DetailsBlockClick: NSObject {
    /// The block clicked.
    package let block: DetailsID
    /// The text it was clicked in.
    package let text: MessageTextView

    init(block: DetailsID, text: MessageTextView) {
        self.block = block
        self.text = text
    }
}

/// The inline images of the text a view shows.
private struct ShownInlineImages {
    /// The interests asked for.
    var tokens: [MediaInterestToken] = []
    /// The images delivered, by source.
    var images: [MxcUri: CGImage] = [:]
    /// The tooltip views.
    var tips: [PassThroughView] = []
    /// Whether the interests are held or were suspended while the view is out of the table.
    var interest = InlineInterest.held
}

/// Whether a text view holds the interest of its text's inline images.
private enum InlineInterest {
    /// Held (or nothing to hold): the view is in the table.
    case held
    /// Released while the view is out of the table; asked for again when it comes back.
    case suspended
}

/// One distinct inline image of a text and the largest slot it fills, in points.
private struct InlineImageSlot {
    let image: InlineImage
    /// The longer side of its largest slot.
    var side: Double
}

/// What the text has selected.
nonisolated private enum TextSelection {
    /// Nothing.
    case none
    case range(FabricTextLayout.TextRange)
}

/// What a mouse press is doing.
nonisolated private enum PressState {
    /// No press.
    case idle
    /// A press on a region, which activates it if released without dragging.
    case region(RegionTarget, start: LayoutPoint)
    /// A selection from this point, by word after a double-click.
    case selecting(start: LayoutPoint, byWord: Bool)
}

/// A message's matched words, read by the in-app marks as a text field's marked runs are (H4).
extension MessageTextView: SuiteMarkedText, SuiteSelectableBody {
    /// Selects the same grapheme-aligned range as a drag in an isolated transcript.
    package func suiteSelect(_ range: NSRange) -> Bool {
        guard let prepared, range.location >= 0, range.length >= 0,
              NSMaxRange(range) <= prepared.fullRange.upperBound.utf16Offset else { return false }
        select(prepared.snapped(range.location..<NSMaxRange(range)))
        return true
    }
}
