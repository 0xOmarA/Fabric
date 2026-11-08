package import AppKit
internal import FabricMedia

/// The setup window's type (DESIGN 3.22.2, 3.23): `setupTitle` and `setupBody`, the kicker, the links and lines, and
/// the attributed strings built from them in their colour roles, which resolve where they draw.
enum SetupText {
    /// The kicker over a first-run title: 12 pt Semibold (`setupKicker`).
    static let kickerFont = FabricFont.font(size: 12, weight: .semibold, design: .standard)
    /// Text fields: the system's font at the extra-large control size.
    static let fieldFont = FabricFont.font(size: 14, weight: .regular, design: .standard)
    /// The server inside the user name field's trailing end, Semibold.
    static let fieldSuffixFont = FabricFont.font(size: 14, weight: .semibold, design: .standard)
    /// Link buttons: 13 pt.
    static let linkFont = FabricFont.font(size: 13, weight: .regular, design: .standard)
    /// Create Account…: 13 pt Semibold.
    static let linkEmphasisFont = FabricFont.font(size: 13, weight: .semibold, design: .standard)
    /// Lines, notices and the divider's word: 13 pt Regular.
    static let lineFont = FabricFont.font(size: 13, weight: .regular, design: .standard)
    /// The device grant's code: 28 pt Semibold monospaced digits (`deviceGrantCode`).
    static let grantCodeFont = FabricFont.font(size: 28, weight: .semibold, design: .monospacedDigits)
    /// The line height of 13 pt lines.
    static let lineHeight: CGFloat = 18

    /// The header symbol's point size: `fullPageSymbol`'s 48 pt (3.23).
    static let headerSymbolSize: CGFloat = MetricToken.fullPageSymbol.numbers.last ?? 48
    /// The square the header symbol is centred in.
    static let headerSymbolSide: CGFloat = 56

    /// A header symbol at `fullPageSymbol`'s size, hierarchical in `colour`.
    @MainActor
    static func headerSymbol(_ name: SymbolName, colour: NSColor) -> NSImage? {
        let configuration = NSImage.SymbolConfiguration(pointSize: headerSymbolSize, weight: .regular)
            .applying(NSImage.SymbolConfiguration(hierarchicalColor: colour))
        return FabricSymbol.image(SymbolUse(name, headerSymbolSize, rendering: .hierarchical))?.withSymbolConfiguration(configuration)
    }

    /// `text` in `font` and `colour`, aligned.
    static func plain(_ text: String, font: NSFont, colour: ColourRole, alignment: NSTextAlignment, lineHeight: CGFloat? = nil) -> NSAttributedString {
        NSAttributedString(string: text, attributes: attributes(font: font, colour: colour, alignment: alignment, lineHeight: lineHeight))
    }

    /// The attributes of text in `font` and `colour`, aligned, with an exact line height where given.
    static func attributes(font: NSFont, colour: ColourRole, alignment: NSTextAlignment, lineHeight: CGFloat? = nil) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        paragraph.lineBreakMode = .byWordWrapping
        if let lineHeight {
            paragraph.minimumLineHeight = lineHeight
            paragraph.maximumLineHeight = lineHeight
        }
        return [.font: font, .foregroundColor: FabricColor.color(colour), .paragraphStyle: paragraph]
    }

    /// The title: `setupTitle` (26 pt Bold) in `nameText`, centred.
    static func title(_ text: String) -> NSAttributedString {
        NSAttributedString(string: text, attributes: titleAttributes)
    }

    /// The title's attributes: `setupTitle` in `nameText`, centred, wrapping at word boundaries.
    private static var titleAttributes: [NSAttributedString.Key: Any] {
        var attributes = FabricFont.attributes(.setupTitle)
        attributes[.foregroundColor] = FabricColor.color(.nameText)
        let paragraph = (attributes[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping
        attributes[.paragraphStyle] = paragraph
        return attributes
    }

    /// The smallest size a title steps down to in the main window's narrow list pane.
    static let minimumTitleSize: CGFloat = 16

    /// The title at the largest size from `setupTitle`'s 26 pt down to 16 pt at which every word fits `width` and the
    /// whole fits two lines, so a long server name is never broken inside or cut off in the list pane; the 16 pt title
    /// when nothing larger fits. In the setup window's 360 pt column every title keeps its 26 pt.
    static func title(_ text: String, fitting width: CGFloat) -> NSAttributedString {
        let full = titleAttributes
        guard let font = full[.font] as? NSFont else {
            return title(text)
        }
        var size = font.pointSize.rounded(.down)
        var attributes = full
        while size > minimumTitleSize, !fits(text, attributes, width: width, lines: 2) {
            size -= 1
            attributes = scaled(full, by: size / font.pointSize)
        }
        return NSAttributedString(string: text, attributes: attributes)
    }

    /// Whether `text` in `attributes`, drawn as the title's label draws it (`SetupLabel`, whose cell pads the text),
    /// fits `width` in at most `lines` lines with no word wider than the width.
    private static func fits(_ text: String, _ attributes: [NSAttributedString.Key: Any], width: CGFloat, lines: Int) -> Bool {
        let words = text.split(whereSeparator: \.isWhitespace)
        guard words.allSatisfy({ SetupLabel(NSAttributedString(string: String($0), attributes: attributes), lines: 1).fittingWidth <= width }) else {
            return false
        }
        let line = SetupLabel(NSAttributedString(string: "X", attributes: attributes), lines: 1).height(forWidth: width)
        let whole = SetupLabel(NSAttributedString(string: text, attributes: attributes)).height(forWidth: width)
        return whole <= line * CGFloat(lines) + 0.5
    }

    /// `attributes` with the font, line height and tracking scaled by `factor`.
    private static func scaled(_ attributes: [NSAttributedString.Key: Any], by factor: CGFloat) -> [NSAttributedString.Key: Any] {
        var attributes = attributes
        if let font = attributes[.font] as? NSFont {
            attributes[.font] = NSFont(descriptor: font.fontDescriptor, size: (font.pointSize * factor).rounded()) ?? font
        }
        if let paragraph = (attributes[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle {
            paragraph.minimumLineHeight = (paragraph.minimumLineHeight * factor).rounded()
            paragraph.maximumLineHeight = (paragraph.maximumLineHeight * factor).rounded()
            attributes[.paragraphStyle] = paragraph
        }
        if let kern = attributes[.kern] as? NSNumber {
            attributes[.kern] = kern.doubleValue * Double(factor)
        }
        return attributes
    }

    /// The body: `setupBody` (13 pt) in `metaText`, centred, with emphasised runs in Semibold `nameText`; or the
    /// insecure-connection line with its outline triangle in `bannerWarningGlyph`.
    static func body(_ body: SetupBody) -> NSAttributedString {
        let regular = FabricFont.font(.setupBody)
        let emphasis = FabricFont.font(size: regular.pointSize, weight: .semibold, design: .standard)
        let text = NSMutableAttributedString()
        switch body {
        case .text(let runs):
            for run in runs {
                text.append(
                    plain(run.text, font: run.isEmphasised ? emphasis : regular, colour: run.isEmphasised ? .nameText : .metaText, alignment: .center, lineHeight: lineHeight))
            }
        case .insecureWarning(let sentence):
            if let glyph = FabricSymbol.image(SymbolUse(.exclamationmarkTriangle, 13)) {
                text.append(glyphString(glyph, colour: .bannerWarningGlyph, font: regular))
                text.append(plain(" ", font: regular, colour: .metaText, alignment: .center, lineHeight: lineHeight))
            }
            text.append(plain(sentence, font: regular, colour: .metaText, alignment: .center, lineHeight: lineHeight))
        }
        return text
    }

    /// The device grant's code, centred in `nameText`.
    static func grantCode(_ code: String) -> NSAttributedString {
        let text = NSMutableAttributedString(attributedString: plain(code, font: grantCodeFont, colour: .nameText, alignment: .center))
        text.addAttribute(.kern, value: 2, range: NSRange(location: 0, length: text.length))
        return text
    }

    /// A symbol as an inline glyph in `colour`, sitting on the text's baseline.
    static func glyphString(_ image: NSImage, colour: ColourRole, font: NSFont) -> NSAttributedString {
        let attachment = NSTextAttachment()
        let tinted = image.copy() as? NSImage ?? image
        tinted.isTemplate = true
        attachment.image = tinted
        attachment.bounds = CGRect(x: 0, y: (font.capHeight - image.size.height) / 2, width: image.size.width, height: image.size.height)
        let string = NSMutableAttributedString(attachment: attachment)
        string.addAttribute(.foregroundColor, value: FabricColor.color(colour), range: NSRange(location: 0, length: string.length))
        return string
    }
}

/// The notice slot's rows (DESIGN 3.22.2): the status line, the refusal of input in `inputError`, the weather line in
/// `metaText` (3.21.1) and the compact warning callout.
enum SetupNoticeRow {
    /// The row of `notice`.
    @MainActor
    static func row(_ notice: SetupNotice, centred: Bool, host: SetupPageView) -> SetupRow {
        switch notice {
        case .status(let text):
            return statusRow(text, centred: centred, host: host)
        case .refusal(let text):
            return glyphLineRow(text, colour: .inputError, links: [], host: host)
        case .weather(let text, let links):
            return glyphLineRow(text, colour: .metaText, links: links, host: host)
        case .callout(let text, let links):
            return calloutRow(text, links: links, host: host)
        }
    }

    /// The compact warning callout (a compact [C37]): `bannerWarningFill`, 8 pt radius, 12 pt padding, the 16 pt glyph in
    /// `bannerWarningGlyph`, the sentence in 13 pt `bodyText`, and its buttons as regular push buttons on a row under it.
    @MainActor
    private static func calloutRow(_ text: String, links: [SetupLink], host: SetupPageView) -> SetupRow {
        let plate = SetupColumnView()
        host.fill(plate, with: .bannerWarningFill)
        plate.layer?.cornerRadius = 8
        plate.layer?.cornerCurve = .continuous
        let glyph = NSImageView()
        glyph.image = FabricSymbol.image(SymbolUse(.exclamationmarkTriangleFill, 15))
        glyph.contentTintColor = FabricColor.color(.bannerWarningGlyph)
        glyph.imageScaling = .scaleNone
        let label = SetupLabel(SetupText.plain(text, font: SetupText.lineFont, colour: .bodyText, alignment: .left, lineHeight: SetupText.lineHeight))
        let buttons: [NSButton] = links.map { link in
            let button = NSButton(title: link.title, target: nil, action: nil)
            button.bezelStyle = .push
            button.controlSize = .regular
            host.bind(button, to: link.action)
            button.sizeToFit()
            return button
        }
        [glyph, label].forEach(plate.addSubview)
        buttons.forEach(plate.addSubview)
        let textX: CGFloat = 12 + 16 + 8
        let textWidth = host.rowWidth - textX - 12
        let textHeight = max(SetupText.lineHeight, label.height(forWidth: textWidth))
        let origins = SetupButtonFlow.origins(of: buttons, from: textX - 6, to: host.rowWidth - 6, gap: 4, rowGap: 4)
        let buttonsHeight = origins.height
        let height = 12 + textHeight + (buttons.isEmpty ? 0 : 8 + buttonsHeight) + 12
        return SetupRow(kind: .notice, height: height, views: [plate]) { frame in
            plate.frame = frame
            let size = glyph.image?.size ?? CGSize(width: 16, height: 16)
            glyph.frame = CGRect(x: 12 + (16 - size.width) / 2, y: 12 + (SetupText.lineHeight - size.height) / 2, width: size.width, height: size.height)
            label.frame = CGRect(x: textX, y: 12, width: textWidth, height: textHeight)
            for (button, origin) in zip(buttons, origins.points) {
                button.frame.origin = CGPoint(x: origin.x, y: 12 + textHeight + 8 + origin.y)
            }
        }
    }

    /// A 12 pt spinning indicator, 6 pt, then the words in 13 pt `metaText`, at the column's leading edge.
    @MainActor
    private static func statusRow(_ text: String, centred: Bool, host: SetupPageView) -> SetupRow {
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isIndeterminate = true
        spinner.startAnimation(nil)
        let label = SetupLabel(SetupText.plain(text, font: SetupText.lineFont, colour: .metaText, alignment: .left, lineHeight: SetupText.lineHeight), lines: 2)
        label.setAccessibilityRole(.staticText)
        let textWidth = host.rowWidth - 18
        let height = max(SetupText.lineHeight, label.height(forWidth: textWidth))
        let lineWidth = min(textWidth, label.fittingWidth)
        return SetupRow(kind: .notice, height: height, views: [spinner, label]) { frame in
            let x = centred ? (frame.midX - (18 + lineWidth) / 2).rounded() : frame.minX
            spinner.frame = CGRect(x: x, y: frame.minY + 3, width: 12, height: 12)
            label.frame = CGRect(x: x + 18, y: frame.minY, width: centred ? lineWidth : textWidth, height: height)
        }
    }

    /// The outline triangle at 13 pt, 6 pt, then the sentence wrapping under its own first character, both in
    /// `colour`; links follow under it: Try Again as a regular push button, others as link buttons.
    @MainActor
    private static func glyphLineRow(_ text: String, colour: ColourRole, links: [SetupLink], host: SetupPageView) -> SetupRow {
        let glyph = NSImageView()
        glyph.image = FabricSymbol.image(SymbolUse(.exclamationmarkTriangle, 13))
        glyph.contentTintColor = FabricColor.color(colour)
        glyph.imageScaling = .scaleNone
        let label = SetupLabel(SetupText.plain(text, font: SetupText.lineFont, colour: colour, alignment: .left, lineHeight: SetupText.lineHeight))
        let textX: CGFloat = 19
        let textWidth = host.rowWidth - textX
        let textHeight = max(SetupText.lineHeight, label.height(forWidth: textWidth))
        let buttons: [NSButton] = links.map { link in
            let button: NSButton
            if link.action == .tryAgain {
                button = NSButton(title: link.title, target: nil, action: nil)
                button.bezelStyle = .push
                button.controlSize = .regular
            } else {
                button = NSButton(title: link.title, target: nil, action: nil)
                button.isBordered = false
                button.attributedTitle = SetupText.plain(link.title, font: SetupText.lineFont, colour: .link, alignment: .left)
            }
            button.isEnabled = link.isEnabled
            host.bind(button, to: link.action)
            button.sizeToFit()
            return button
        }
        let origins = SetupButtonFlow.origins(of: buttons, from: textX, to: host.rowWidth, gap: 8, rowGap: 4)
        let height = textHeight + (buttons.isEmpty ? 0 : 8 + origins.height)
        return SetupRow(kind: .notice, height: height, views: [glyph, label] + buttons) { frame in
            let size = glyph.image?.size ?? CGSize(width: 13, height: 13)
            glyph.frame = CGRect(x: frame.minX, y: frame.minY + (SetupText.lineHeight - size.height) / 2, width: size.width, height: size.height)
            label.frame = CGRect(x: frame.minX + textX, y: frame.minY, width: textWidth, height: textHeight)
            for (button, origin) in zip(buttons, origins.points) {
                button.frame.origin = CGPoint(x: frame.minX + origin.x, y: frame.minY + textHeight + 8 + origin.y)
            }
        }
    }
}

/// Push buttons placed left to right on rows that wrap where the next one would pass the row's end, as a notice's buttons
/// do in a narrow column.
enum SetupButtonFlow {
    /// The origin of each of `buttons`, sized already, starting at `start` and wrapping before `end`, with the height of
    /// the rows they take.
    @MainActor
    static func origins(of buttons: [NSButton], from start: CGFloat, to end: CGFloat, gap: CGFloat, rowGap: CGFloat) -> (points: [CGPoint], height: CGFloat) {
        var points: [CGPoint] = []
        var x = start
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for button in buttons {
            let size = button.frame.size
            if x > start, x + size.width > end {
                x = start
                y += rowHeight + rowGap
                rowHeight = 0
            }
            points.append(CGPoint(x: x, y: y))
            x += size.width + gap
            rowHeight = max(rowHeight, size.height)
        }
        return (points, buttons.isEmpty ? 0 : y + rowHeight)
    }
}

/// A method button of the setup window (DESIGN 3.22.2, registered with `CustomViewAudit`): 36 pt, the column's width,
/// outlined as Slack's provider buttons are (8 pt radius, 1 pt `controlEdge`, `cardBackground`, `rowHover` on hover and
/// while pressed), or in the prominent form filled `primaryGreen` with its label in `onPrimary`; its image at 16 pt, 8
/// pt, then the label in Semibold, the pair centred on one line. In the main window's narrow list pane the page's
/// method titles step down together from 14 to 12 pt so they stay alike; a button whose image and title still do not
/// fit at 12 pt drops its image, and a title that does not fit alone wraps onto lines the button grows to hold, so no
/// label is ever cut or crowded into the 36 pt. Never glass.
package final class SetupMethodButton: NSButton {
    /// The button's height when its title takes one line.
    static let height: CGFloat = 36
    /// The corner radius.
    static let radius: CGFloat = 8
    /// The least space between the content and each side edge.
    static let inset: CGFloat = 10
    /// The space above and below a title that wraps.
    static let wrappedPadding: CGFloat = 9
    /// The side of the server's tile and of a picture before the title.
    static let imageSide: CGFloat = 16
    /// The gap between the image and the title.
    static let imageGap: CGFloat = 8
    /// The title's sizes, largest first: 14 pt in the setup window, down to 12 pt in the narrow list pane.
    static let titleSizes: [CGFloat] = [14, 13, 12]
    /// What the button offers.
    let method: SetupMethod
    /// The display options' contrast.
    let contrast: ContrastSetting
    /// The title's size, the same for every method button of the page.
    let titleSize: CGFloat
    /// Whether the image shows: dropped only when it and the title do not fit together at the smallest size.
    let showsImage: Bool
    /// Whether the title wraps onto more than one line, because it does not fit the width on its own.
    let wraps: Bool
    /// The height the button takes: 36 pt, or what its wrapped lines need.
    let fittedHeight: CGFloat
    /// The 1 pt `controlEdge`, inside the bounds.
    private let edge = InsideEdgeLayer()
    /// Whether the pointer is over the button.
    private var isHovered = false {
        didSet { applyLook() }
    }

    /// A button for `method`, `width` wide, its title at `titleSize` (`titleSize(for:width:)` of the page's methods).
    init(method: SetupMethod, contrast: ContrastSetting, titleSize: CGFloat = SetupMethodButton.titleSizes[0], width: CGFloat = .greatestFiniteMagnitude) {
        self.method = method
        self.contrast = contrast
        self.titleSize = titleSize
        let room = width - 2 * Self.inset
        showsImage = method.image != .none && Self.contentWidth(of: method, size: titleSize, image: true) <= room
        wraps = Self.contentWidth(of: method, size: titleSize, image: showsImage) > room
        fittedHeight = wraps ? max(Self.height, Self.titleHeight(of: method, size: titleSize, width: room) + 2 * Self.wrappedPadding) : Self.height
        super.init(frame: .zero)
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryChange)
        wantsLayer = true
        layer?.addSublayer(edge)
        title = method.title
        imagePosition = showsImage ? .imageLeading : .noImage
        imageHugsTitle = true
        setAccessibilityLabel(method.title)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
        applyLook()
    }

    /// Buttons are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Hover starts.
    override package func mouseEntered(with event: NSEvent) {
        isHovered = true
    }

    /// Hover ends.
    override package func mouseExited(with event: NSEvent) {
        isHovered = false
    }

    /// Places the edge along the new bounds.
    override package func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        applyLook()
    }

    /// Re-resolves the colours.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyLook()
    }

    /// Dims the label while disabled.
    override package var isEnabled: Bool {
        didSet { applyLook() }
    }

    /// The fill, edge, image and label in the current appearance.
    private func applyLook() {
        let appearance = DesignAppearance(effectiveAppearance, contrast: contrast)
        let prominent = method.style == .prominent
        let fill: ColourRole = prominent ? .primaryGreen : isHovered ? .rowHover : .cardBackground
        layer?.cornerRadius = Self.radius
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = FabricColor.resolved(fill, in: appearance).color.cgColor
        if isHovered, !prominent {
            let base = FabricColor.resolved(.cardBackground, in: appearance).color
            layer?.backgroundColor = base.blended(withFraction: 1, of: FabricColor.resolved(.rowHover, in: appearance).color)?.cgColor
        }
        edge.place(
            in: bounds, radius: Self.radius, width: prominent ? 0 : 1, colour: FabricColor.resolved(.controlEdge, in: appearance).color.cgColor)
        let ink: ColourRole = prominent ? .onPrimary : .nameText
        let inkColour = FabricColor.resolved(ink, in: appearance).color.withAlphaComponent(isEnabled ? 1 : 0.45)
        attributedTitle = NSAttributedString(string: method.title, attributes: Self.titleAttributes(size: titleSize, colour: inkColour))
        contentTintColor = inkColour
        image = showsImage ? methodImage(in: appearance).map(Self.spaced) : nil
    }

    /// The title's attributes at `size`: Semibold, centred, wrapping at word boundaries, in `colour` where given (the
    /// measurements need none).
    static func titleAttributes(size: CGFloat, colour: NSColor? = nil) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping
        var attributes: [NSAttributedString.Key: Any] = [.font: FabricFont.font(size: size, weight: .semibold, design: .standard), .paragraphStyle: paragraph]
        attributes[.foregroundColor] = colour
        return attributes
    }

    /// The width `method`'s title takes on one line at `size`, with its image and the gap after it where `image` says.
    static func contentWidth(of method: SetupMethod, size: CGFloat, image: Bool) -> CGFloat {
        let text = (method.title as NSString).size(withAttributes: titleAttributes(size: size)).width.rounded(.up)
        return text + (image ? imageWidth(of: method).map { $0 + imageGap } ?? 0 : 0)
    }

    /// The width of `method`'s image: 16 pt for the server's tile and a picture, the symbol's own width at 15 pt.
    static func imageWidth(of method: SetupMethod) -> CGFloat? {
        switch method.image {
        case .none: nil
        case .symbol(let name): FabricSymbol.image(SymbolUse(name, 15))?.size.width.rounded(.up) ?? imageSide
        case .serverTile, .picture: imageSide
        }
    }

    /// The height `method`'s title takes wrapped at `width`.
    static func titleHeight(of method: SetupMethod, size: CGFloat, width: CGFloat) -> CGFloat {
        let text = NSAttributedString(string: method.title, attributes: titleAttributes(size: size))
        return text.boundingRect(with: NSSize(width: max(1, width), height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading])
            .height.rounded(.up)
    }

    /// The largest title size at which every one of `methods` fits a button `width` wide on one line with its image, so
    /// a page's method titles stay alike; the smallest size when one does not fit even then.
    static func titleSize(for methods: [SetupMethod], width: CGFloat) -> CGFloat {
        let room = width - 2 * inset
        return titleSizes.first { size in methods.allSatisfy { contentWidth(of: $0, size: size, image: true) <= room } } ?? titleSizes[titleSizes.count - 1]
    }

    /// `image` with 8 pt of clear space after it, the gap between a method's image and its label.
    private static func spaced(_ image: NSImage) -> NSImage {
        let size = NSSize(width: image.size.width + imageGap, height: image.size.height)
        let spaced = NSImage(size: size, flipped: false) { _ in
            image.draw(in: NSRect(origin: .zero, size: image.size))
            return true
        }
        spaced.isTemplate = image.isTemplate
        return spaced
    }

    /// The image before the label at 16 pt.
    private func methodImage(in appearance: DesignAppearance) -> NSImage? {
        switch method.image {
        case .none:
            return nil
        case .symbol(let name):
            return FabricSymbol.image(SymbolUse(name, 15))
        case .serverTile(let server):
            return SetupTileView.image(of: server, side: 16, appearance: appearance)
        case .picture(let picture):
            let image = NSImage(cgImage: picture.image, size: NSSize(width: 16, height: 16))
            return image
        }
    }
}

/// The server's tile (DESIGN 3.22.2, registered with `CustomViewAudit`): the rail's account tile scaled to 48 pt, radius
/// 13, its initial 25 pt Heavy, so the page names the server the way the rail will. On the white page the tile takes the
/// theme's aubergine with the account tile's light letter; on the graphite page, the theme's lighter selected plum with
/// its white letter, so the tile stands off the page in both modes.
package final class SetupTileView: NSView {
    /// The server.
    let server: SetupServer
    /// The tile's side.
    let side: CGFloat

    /// A tile of `side` points for `server`.
    init(server: SetupServer, side: CGFloat) {
        self.server = server
        self.side = side
        super.init(frame: NSRect(x: 0, y: 0, width: side, height: side))
    }

    /// Tiles are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Draws the tile in the current appearance.
    override package func draw(_ dirtyRect: NSRect) {
        Self.draw(server, in: bounds, appearance: DesignAppearance(effectiveAppearance))
    }

    /// The tile as an image of `side` points (the 16 pt tile on "Continue with example.org", radius 4).
    static func image(of server: SetupServer, side: CGFloat, appearance: DesignAppearance) -> NSImage {
        NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            draw(server, in: rect, appearance: appearance)
            return true
        }
    }

    /// Draws the tile of `server` in `rect`.
    private static func draw(_ server: SetupServer, in rect: CGRect, appearance: DesignAppearance) {
        let side = rect.width
        let radius = side * 13 / 48
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        let dark = appearance == .dark || appearance == .highContrastDark
        FabricColor.resolved(dark ? ThemeColourRole.listSelected : .accountTileText, in: appearance).color.setFill()
        path.fill()
        let font = FabricFont.font(size: (side * 25 / 48).rounded(), weight: .heavy, design: .standard)
        let ink = FabricColor.resolved(dark ? ThemeColourRole.listSelectedText : .accountTile, in: appearance).color
        let letter = NSAttributedString(string: server.initial, attributes: [.font: font, .foregroundColor: ink])
        let size = letter.size()
        letter.draw(at: CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
    }
}
