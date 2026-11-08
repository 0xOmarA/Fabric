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
        var attributes = FabricFont.attributes(.setupTitle)
        attributes[.foregroundColor] = FabricColor.color(.nameText)
        let paragraph = (attributes[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping
        attributes[.paragraphStyle] = paragraph
        return NSAttributedString(string: text, attributes: attributes)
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
    static func row(_ notice: SetupNotice, appearance: DesignAppearance, contrast: ContrastSetting, host: SetupPageView) -> SetupRow {
        switch notice {
        case .status(let text):
            return statusRow(text)
        case .refusal(let text):
            return glyphLineRow(text, colour: .inputError, links: [], host: host)
        case .weather(let text, let links):
            return glyphLineRow(text, colour: .metaText, links: links, host: host)
        case .callout(let text, let links):
            let actions = links.map { link in
                StateAction(title: link.title) { [weak host] in
                    host?.onAction(link.action)
                }
            }
            let banner = BannerCardView(kind: .warning, text: BannerText(title: text, body: ""), actions: actions, close: nil, contrast: contrast, appearance: appearance)
            let height = banner.height(forWidth: SetupPageView.columnWidth)
            return SetupRow(kind: .notice, height: height, views: [banner]) { frame in
                banner.frame = frame
            }
        }
    }

    /// A 12 pt spinning indicator, 6 pt, then the words in 13 pt `metaText`, at the column's leading edge.
    @MainActor
    private static func statusRow(_ text: String) -> SetupRow {
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isIndeterminate = true
        spinner.startAnimation(nil)
        let label = SetupLabel(SetupText.plain(text, font: SetupText.lineFont, colour: .metaText, alignment: .left, lineHeight: SetupText.lineHeight), lines: 2)
        label.setAccessibilityRole(.staticText)
        let textWidth = SetupPageView.columnWidth - 18
        let height = max(SetupText.lineHeight, label.height(forWidth: textWidth))
        return SetupRow(kind: .notice, height: height, views: [spinner, label]) { frame in
            spinner.frame = CGRect(x: frame.minX, y: frame.minY + 3, width: 12, height: 12)
            label.frame = CGRect(x: frame.minX + 18, y: frame.minY, width: textWidth, height: height)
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
        let textWidth = SetupPageView.columnWidth - textX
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
        let buttonHeight = buttons.map(\.frame.height).max() ?? 0
        let height = textHeight + (buttons.isEmpty ? 0 : 8 + buttonHeight)
        return SetupRow(kind: .notice, height: height, views: [glyph, label] + buttons) { frame in
            let size = glyph.image?.size ?? CGSize(width: 13, height: 13)
            glyph.frame = CGRect(x: frame.minX, y: frame.minY + (SetupText.lineHeight - size.height) / 2, width: size.width, height: size.height)
            label.frame = CGRect(x: frame.minX + textX, y: frame.minY, width: textWidth, height: textHeight)
            var x = frame.minX + textX
            for button in buttons {
                button.frame.origin = CGPoint(x: x, y: frame.minY + textHeight + 8)
                x += button.frame.width + 8
            }
        }
    }
}

/// A method button of the setup window (DESIGN 3.22.2, registered with `CustomViewAudit`): 36 pt, the column's width,
/// outlined as Slack's provider buttons are (8 pt radius, 1 pt `controlEdge`, `cardBackground`, `rowHover` on hover and
/// while pressed), or in the prominent form filled `primaryGreen` with its label in `onPrimary`; its image at 16 pt, 8
/// pt, then the label in Semibold, the pair centred. Never glass.
package final class SetupMethodButton: NSButton {
    /// The button's height.
    static let height: CGFloat = 36
    /// The corner radius.
    static let radius: CGFloat = 8
    /// What the button offers.
    let method: SetupMethod
    /// The display options' contrast.
    let contrast: ContrastSetting
    /// The 1 pt `controlEdge`, inside the bounds.
    private let edge = InsideEdgeLayer()
    /// Whether the pointer is over the button.
    private var isHovered = false {
        didSet { applyLook() }
    }

    /// A button for `method`.
    init(method: SetupMethod, contrast: ContrastSetting) {
        self.method = method
        self.contrast = contrast
        super.init(frame: .zero)
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryChange)
        wantsLayer = true
        layer?.addSublayer(edge)
        title = method.title
        imagePosition = method.image == .none ? .noImage : .imageLeading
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
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        attributedTitle = NSAttributedString(
            string: method.title,
            attributes: [.font: FabricFont.font(size: 14, weight: .semibold, design: .standard), .foregroundColor: inkColour, .paragraphStyle: paragraph])
        contentTintColor = inkColour
        image = methodImage(in: appearance)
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
