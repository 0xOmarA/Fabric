package import AppKit
internal import FabricComponents
internal import FabricMedia

/// The setup window's type (DESIGN 3.22.2, 3.23), measured on Slack's sign-in page (`states/002`, 2x): `setupTitle` and
/// `setupBody`, the kicker, the fields' 18 pt text, the 15 pt links and lines, and the attributed strings built from them
/// in their colour roles, which resolve where they draw.
enum SetupText {
    /// The kicker over a first-run title: 13 pt Regular in `metaText`, Slack's "Step 5 of 5" (gallery
    /// `03-more-web-flows-date-unknown/06-guided-tutorial/01`, 2x: 13 pt, #746E73).
    static let kickerFont = FabricFont.font(size: 13, weight: .regular, design: .standard)
    /// Text fields: Slack's 18 pt field text and placeholder.
    static let fieldFont = FabricFont.font(size: 18, weight: .regular, design: .standard)
    /// A secure field's content: the system font, whose bullets AppKit's resting cell and secure field editor draw on one
    /// line, centred in the box with the insertion point (Lato's sit 5 pt apart between the two); its placeholder is
    /// `fieldFont`, drawn by the field's own cell (`SetupSecureInputCell`).
    static let secureFieldFont = FabricFont.setupSecret
    /// The server inside the user name field's trailing end, Bold, as Slack's ".slack.com" suffix (`states/004`).
    static let fieldSuffixFont = FabricFont.font(size: 18, weight: .bold, design: .standard)
    /// Link buttons: 15 pt, Slack's helper links.
    static let linkFont = FabricFont.font(size: 15, weight: .regular, design: .standard)
    /// Create Account…: 15 pt Bold, as Slack's helper lines end in a bold link.
    static let linkEmphasisFont = FabricFont.font(size: 15, weight: .bold, design: .standard)
    /// Lines, notices and the divider's word: 15 pt Regular.
    static let lineFont = FabricFont.font(size: 15, weight: .regular, design: .standard)
    /// The divider's word: 16 pt Regular capitals, Slack's "OR" (`states/002`: 11.5 pt capitals).
    static let dividerFont = FabricFont.font(size: 16, weight: .regular, design: .standard)
    /// The primary button's and the method buttons' titles: 18 pt Bold (`states/002`: 13 pt capitals).
    static let buttonFont = FabricFont.font(size: 18, weight: .bold, design: .standard)
    /// The leading button of a sign-in page (Back, Cancel): 15 pt Bold.
    static let quietButtonFont = FabricFont.font(size: 15, weight: .bold, design: .standard)
    /// The leading button of an onboarding step (Skip for Now, Later, Not Now): Slack's "Skip this step" in 18 pt Bold, in
    /// `metaText` (#616061; Slack's core is #606060). Measured like for like in gallery `02-desktop-onboarding/05` at its 1.406 px
    /// per pt (1800 px for Slack's 1280 pt window): "Skip this step" is 150.5 px of ink, 107.0 pt, where Lato Bold 18
    /// sets the same words 105.6 pt; the step's other 18 pt Bold title runs past Fabric's by the same share ("Copy Invite
    /// Link" 182.7 px, 129.9 pt, against 128.3), which is the browser's rasteriser, not the size or the weight. "Skip for
    /// Now" is 103.5 pt only because its words are shorter.
    static let stepSkipFont = FabricFont.font(size: 18, weight: .bold, design: .standard)
    /// The device grant's code: 28 pt Semibold monospaced digits (`deviceGrantCode`).
    static let grantCodeFont = FabricFont.font(size: 28, weight: .semibold, design: .monospacedDigits)
    /// The line height of 15 pt lines.
    static let lineHeight: CGFloat = 22
    /// A field's error or weather line under it: 13 pt Regular, Slack's field error (`states/030` at 2x: 13 pt #B02B46).
    /// Measured like for like at 2x, the stems differ by the rasteriser, not the face: Slack's "h" stem is 2.2 px of ink
    /// (`.@@.`) and its "T" 2.55, and Lato Regular's own outline at 26 px, rasterised by plain coverage, gives the same
    /// 2.2 and 2.55; Fabric's render gives 3.1 for both, because CoreText's font smoothing thickens every stem by about
    /// 0.45 pt in all of Fabric's text, where the Chromium capture draws without it. Size, weight, colour and place match.
    static let fieldLineFont = FabricFont.font(size: 13, weight: .regular, design: .standard)
    /// The line height of a field's line.
    static let fieldLineHeight: CGFloat = 18
    /// An onboarding step's lead: 15 pt Regular on 22, Slack's step lead (`states/012` at 1x: 15 pt, 22 pt lines; gallery
    /// `06-guided-tutorial/01`).
    static let stepBodyFont = FabricFont.font(size: 15, weight: .regular, design: .standard)

    /// The success mark's point size: the height of Slack's brand mark, which the header stands in for.
    static let headerSymbolSize: CGFloat = 28
    /// The square the success mark is centred in.
    static let headerSymbolSide: CGFloat = 32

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

    /// The title: `setupTitle` (48 pt Black) in `nameText`, aligned as `alignment` says (centred on a sign-in page, at the
    /// leading edge on an onboarding step).
    static func title(_ text: String, alignment: NSTextAlignment = .center) -> NSAttributedString {
        NSAttributedString(string: text, attributes: titleAttributes(alignment))
    }

    /// The title's attributes: `setupTitle` in `nameText`, aligned, wrapping at word boundaries.
    private static func titleAttributes(_ alignment: NSTextAlignment) -> [NSAttributedString.Key: Any] {
        var attributes = FabricFont.attributes(.setupTitle)
        attributes[.foregroundColor] = FabricColor.color(.nameText)
        let paragraph = (attributes[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
        paragraph.alignment = alignment
        paragraph.lineBreakMode = .byWordWrapping
        attributes[.paragraphStyle] = paragraph
        return attributes
    }

    /// The smallest size a title steps down to in the main window's narrow list pane.
    static let minimumTitleSize: CGFloat = 16

    /// The title at the largest size from `setupTitle`'s 26 pt down to 16 pt at which every word fits `width` and the
    /// whole fits two lines, so a long server name is never broken inside or cut off in the list pane; the 16 pt title
    /// when nothing larger fits. In the setup window's 360 pt column every title keeps its 26 pt.
    static func title(_ text: String, fitting width: CGFloat, alignment: NSTextAlignment = .center) -> NSAttributedString {
        let full = titleAttributes(alignment)
        guard let font = full[.font] as? NSFont else {
            return title(text, alignment: alignment)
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

    /// The body: `setupBody` (18 pt on 26) in `signInSecondaryText`, Slack's #454245 sign-in lead (`states/002`), centred,
    /// with emphasised runs in Bold `nameText`, as Slack bolds "email address you use at work."; or the insecure-connection
    /// line with its outline triangle in `bannerWarningGlyph`.
    static func body(_ body: SetupBody) -> NSAttributedString {
        self.body(body, font: FabricFont.font(.setupBody), lineHeight: bodyLineHeight, alignment: .center)
    }

    /// An onboarding step's lead: 15 pt on 22 in `signInSecondaryText` at the leading edge, emphasised runs in Bold
    /// `nameText`, as Slack's step lead (`states/012`).
    static func stepBody(_ body: SetupBody) -> NSAttributedString {
        self.body(body, font: stepBodyFont, lineHeight: lineHeight, alignment: .left)
    }

    /// `body` in `font` on `lineHeight`, aligned.
    private static func body(_ body: SetupBody, font regular: NSFont, lineHeight: CGFloat, alignment: NSTextAlignment) -> NSAttributedString {
        let emphasis = FabricFont.font(size: regular.pointSize, weight: .bold, design: .standard)
        let text = NSMutableAttributedString()
        switch body {
        case .text(let runs):
            for run in runs {
                text.append(
                    plain(
                        run.text, font: run.isEmphasised ? emphasis : regular, colour: run.isEmphasised ? .nameText : .signInSecondaryText, alignment: alignment,
                        lineHeight: lineHeight))
            }
        case .insecureWarning(let sentence):
            if let glyph = FabricSymbol.image(SymbolUse(.exclamationmarkTriangle, 18)) {
                text.append(glyphString(glyph, colour: .bannerWarningGlyph, font: regular))
                text.append(plain(" ", font: regular, colour: .signInSecondaryText, alignment: alignment, lineHeight: lineHeight))
            }
            text.append(plain(sentence, font: regular, colour: .signInSecondaryText, alignment: alignment, lineHeight: lineHeight))
        }
        return text
    }

    /// The body's line height: `setupBody`'s 26 pt.
    static let bodyLineHeight: CGFloat = 26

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
    static func row(_ notice: SetupNotice, centred: Bool, spins: Bool = true, host: SetupPageView) -> SetupRow {
        switch notice {
        case .status(let text):
            return statusRow(text, centred: centred, spins: spins, host: host)
        case .refusal(let text):
            return glyphLineRow(text, colour: .inputError, links: [], host: host)
        case .weather(let text, let links):
            return glyphLineRow(text, colour: .metaText, links: links, host: host)
        case .callout(let text, let links):
            return calloutRow(text, links: links, host: host)
        case .done(let text):
            return statusRow(text, centred: centred, spins: false, host: host)
        }
    }

    /// The callout, Slack's yellow note under its email field (gallery `02-desktop-onboarding/01`, measured at the
    /// replica's scale): a `SetupCalloutPlate` in `signInNoteFill` with its pointer up toward the field, the sentence in
    /// 15 pt `bodyText` on 22 and its actions as Slack's links ("Change") in 15 pt `link` on the next line, 16 pt apart;
    /// the sentence and the first link both start at the plate's text inset, where Slack's start (27.5 px in at the
    /// capture's 1800 px).
    @MainActor
    private static func calloutRow(_ text: String, links: [SetupLink], host: SetupPageView) -> SetupRow {
        let plate = SetupCalloutPlate(contrast: host.contrast)
        let label = SetupLabel(SetupText.plain(text, font: SetupText.lineFont, colour: .bodyText, alignment: .left, lineHeight: SetupText.lineHeight))
        let buttons = calloutLinks(links, host: host)
        plate.addSubview(label)
        buttons.forEach(plate.addSubview)
        let inset = SetupCalloutPlate.textInset
        let top = SetupCalloutPlate.pointerHeight + SetupCalloutPlate.topPadding
        let textWidth = host.rowWidth - 2 * inset
        let textHeight = max(SetupText.lineHeight, label.height(forWidth: textWidth + 2 * label.textInset))
        let origins = SetupButtonFlow.origins(of: buttons, from: inset, to: host.rowWidth - inset, gap: 16, rowGap: 0)
        let linksHeight = buttons.isEmpty ? 0 : max(SetupText.lineHeight, origins.height)
        let height = top + textHeight + linksHeight + SetupCalloutPlate.bottomPadding
        let linksTop = top + textHeight
        return SetupRow(kind: .callout, height: height, views: [plate]) { frame in
            plate.frame = frame
            label.frame = CGRect(x: inset - label.textInset, y: top, width: textWidth + 2 * label.textInset, height: textHeight)
            place(buttons, at: origins.points, top: linksTop)
        }
    }

    /// The callout's links as Slack's: borderless 15 pt `link` buttons.
    @MainActor
    private static func calloutLinks(_ links: [SetupLink], host: SetupPageView) -> [NSButton] {
        var buttons: [NSButton] = []
        for item in links {
            let button = ContentLinkButton(title: item.title, font: SetupText.lineFont)
            button.contrast = host.contrast
            button.isEnabled = item.isEnabled
            host.bind(button, to: item.action)
            buttons.append(button)
        }
        return buttons
    }

    /// Places each link button, whose title starts at its leading edge, at its origin's x, its title on the 22 pt line
    /// its origin's y starts under `top`, `SetupCalloutPlate.linkDrop` under the frame's centred place so its baseline is
    /// a text line's.
    @MainActor
    private static func place(_ buttons: [NSButton], at origins: [CGPoint], top: CGFloat) {
        for (button, origin) in zip(buttons, origins) {
            let lineTop = top + origin.y
            button.frame.origin = CGPoint(x: origin.x, y: lineTop + ((SetupText.lineHeight - button.frame.height) / 2).rounded() + SetupCalloutPlate.linkDrop)
        }
    }

    /// Slack's 12 pt spinner (`SetupSpinner`, never AppKit's spoked wheel), 6 pt, then the words in 15 pt `metaText`, at
    /// the column's leading edge; the words alone when `spins` is false, because the page's primary carries the spinner
    /// of the request that runs.
    @MainActor
    private static func statusRow(_ text: String, centred: Bool, spins: Bool, host: SetupPageView) -> SetupRow {
        let side = SetupSpinner.statusSide
        let spinner = spins ? SetupSpinner(side: side, colour: .metaText, contrast: host.contrast, motion: host.motion) : nil
        let label = SetupLabel(SetupText.plain(text, font: SetupText.lineFont, colour: .metaText, alignment: .left, lineHeight: SetupText.lineHeight), lines: 2)
        label.setVoiceOverRole(.staticText)
        let indent: CGFloat = spinner == nil ? 0 : side + 6
        let textWidth = host.rowWidth - indent
        let height = max(SetupText.lineHeight, label.height(forWidth: textWidth))
        let lineWidth = min(textWidth, label.fittingWidth)
        return SetupRow(kind: .notice, height: height, views: (spinner.map { [$0] } ?? []) + [label]) { frame in
            let x = centred ? (frame.midX - (indent + lineWidth) / 2).rounded() : frame.minX
            spinner?.frame = CGRect(x: x, y: frame.minY + ((SetupText.lineHeight - side) / 2).rounded(), width: side, height: side)
            label.frame = CGRect(x: x + indent, y: frame.minY, width: centred ? lineWidth : textWidth, height: height)
        }
    }

    /// The outline triangle, then the sentence wrapping under its own first character, both in `colour`: Slack's field
    /// error line (`states/030` at 2x, measured from the box's edges): the triangle's ink 1.5 pt in from the box's leading
    /// edge and 12 × 10 pt (`RefusalTriangle`), sitting on the text's baseline; the sentence in 13 pt on 18 with its
    /// ink 17 pt in. Its links follow under it as 13 pt Lato link buttons in `link`, Try Again among them, as Slack's
    /// inline "Try again?" (`states/026`) and every other link of the page are: never a system push button.
    @MainActor
    private static func glyphLineRow(_ text: String, colour: ColourRole, links: [SetupLink], host: SetupPageView) -> SetupRow {
        let font = SetupText.fieldLineFont
        let glyph = NSImageView()
        glyph.image = RefusalTriangle.image()
        glyph.contentTintColor = FabricColor.color(colour)
        glyph.imageScaling = .scaleNone
        let label = SetupLabel(SetupText.plain(text, font: font, colour: colour, alignment: .left, lineHeight: SetupText.fieldLineHeight))
        let labelX = textInk - label.textInset
        let textWidth = host.rowWidth - labelX
        let textHeight = max(SetupText.fieldLineHeight, label.height(forWidth: textWidth))
        let buttons: [NSButton] = links.map { link in
            let button = ContentLinkButton(title: link.title, font: font)
            button.contrast = host.contrast
            button.isEnabled = link.isEnabled
            host.bind(button, to: link.action)
            return button
        }
        let origins = SetupButtonFlow.origins(of: buttons, from: labelX, to: host.rowWidth, gap: 8, rowGap: 4)
        let height = textHeight + (buttons.isEmpty ? 0 : 8 + origins.height)
        let baseline = baseline(of: font, lineHeight: SetupText.fieldLineHeight)
        return SetupRow(kind: .fieldLine, height: height, views: [glyph, label] + buttons) { frame in
            let size = RefusalTriangle.size
            glyph.frame = CGRect(x: frame.minX + glyphInk, y: (frame.minY + baseline - size.height).rounded(), width: size.width, height: size.height)
            label.frame = CGRect(x: frame.minX + labelX, y: frame.minY, width: textWidth, height: textHeight)
            for (button, origin) in zip(buttons, origins.points) {
                button.frame.origin = CGPoint(x: frame.minX + origin.x, y: frame.minY + textHeight + 8 + origin.y)
            }
        }
    }

    /// Where the triangle's ink starts, in from the box's leading edge.
    static let glyphInk: CGFloat = 1.5
    /// Where the sentence's ink starts, in from the box's leading edge.
    static let textInk: CGFloat = 17

    /// The first line's baseline under the top of a label of `font` on `lineHeight`: TextKit puts a fixed line's extra
    /// height above the font's ascender.
    static func baseline(of font: NSFont, lineHeight: CGFloat) -> CGFloat {
        lineHeight + font.descender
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

/// A method button of the setup window (DESIGN 3.22.2, registered with `CustomViewAudit`), Slack's provider button
/// (`states/002`, measured at 2x): 44 pt, the column's width, radius 12, a 2 pt `controlEdge` on `cardBackground`
/// (`rowHover` on hover and while pressed), or in the prominent form filled `signInPrimary` with its label in
/// `onPrimary`; its image at 18 pt, 10 pt, then the label in 18 pt Bold, the pair centred on one line. In a narrow page
/// the page's method titles step down together from 18 to 14 pt so they stay alike; a button whose image and title
/// still do not fit drops its image, and a title that does not fit alone wraps onto lines the button grows to hold, so
/// no label is ever cut. On an onboarding step it is Slack's step button ("Copy Invite Link", gallery
/// `02-desktop-onboarding/05`): as wide as its content and 16 pt on each side, radius 8, a 1 pt `controlEdge`. Never glass.
package final class SetupMethodButton: SetupPointerButton {
    /// The button's height when its title takes one line.
    static let height: CGFloat = 44
    /// The corner radius.
    static let radius: CGFloat = 12
    /// The outlined form's edge.
    static let edgeWidth: CGFloat = 2
    /// An onboarding step's button: its corner radius, its edge and the space beside its content.
    static let step = (radius: CGFloat(8), edge: CGFloat(1), padding: CGFloat(16))

    /// The width `method`'s step button takes: its image and title at 18 pt with 16 pt beside them.
    static func stepWidth(of method: SetupMethod) -> CGFloat {
        contentWidth(of: method, size: titleSizes[0], image: method.image != .none) + 2 * step.padding
    }
    /// The least space between the content and each side edge.
    static let inset: CGFloat = 12
    /// The space above and below a title that wraps.
    static let wrappedPadding: CGFloat = 11
    /// The side of the server's tile and of a picture before the title.
    static let imageSide: CGFloat = 18
    /// The gap between the image and the title.
    static let imageGap: CGFloat = 10
    /// The title's sizes, largest first: Slack's 18 pt, down to 14 pt in a narrow page.
    static let titleSizes: [CGFloat] = [18, 17, 16, 15, 14]
    /// What the button offers.
    private(set) var method: SetupMethod
    /// The display options' contrast.
    private(set) var contrast: ContrastSetting
    /// The title's size, the same for every method button of the page.
    private(set) var titleSize: CGFloat
    /// Whether the image shows: dropped only when it and the title do not fit together at the smallest size.
    private(set) var showsImage: Bool
    /// Whether the title wraps onto more than one line, because it does not fit the width on its own.
    private(set) var wraps: Bool
    /// The height the button takes: 36 pt, or what its wrapped lines need.
    private(set) var fittedHeight: CGFloat
    /// The corner radius drawn: 12 pt, or a step button's 8 pt.
    private(set) var cornerRadius: CGFloat
    /// The outlined form's edge drawn: 2 pt, or a step button's 1 pt.
    private(set) var edgeLine: CGFloat
    /// The `controlEdge`, inside the bounds.
    private let edge = InsideEdgeLayer()

    /// A button for `method`, `width` wide, its title at `titleSize` (`titleSize(for:width:)` of the page's methods),
    /// with `cornerRadius` and an outlined edge of `edgeLine`.
    init(
        method: SetupMethod, contrast: ContrastSetting, titleSize: CGFloat = SetupMethodButton.titleSizes[0], width: CGFloat = .greatestFiniteMagnitude,
        cornerRadius: CGFloat = SetupMethodButton.radius, edgeLine: CGFloat = SetupMethodButton.edgeWidth
    ) {
        self.method = method
        self.contrast = contrast
        self.titleSize = titleSize
        self.cornerRadius = cornerRadius
        self.edgeLine = edgeLine
        showsImage = false
        wraps = false
        fittedHeight = Self.height
        super.init(frame: .zero)
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryChange)
        wantsLayer = true
        layer?.addSublayer(edge)
        imageHugsTitle = true
        fit(to: width)
        updateTitle()
    }

    /// Updates the presentation of a retained control without changing its action or AppKit identity.
    func show(method: SetupMethod, contrast: ContrastSetting, titleSize: CGFloat, width: CGFloat, cornerRadius: CGFloat, edgeLine: CGFloat) {
        self.method = method
        self.contrast = contrast
        self.titleSize = titleSize
        self.cornerRadius = cornerRadius
        self.edgeLine = edgeLine
        fit(to: width)
        updateTitle()
    }

    /// Fits the current image and words to the available line.
    private func fit(to width: CGFloat) {
        let room = width - 2 * Self.inset
        showsImage = method.image != .none && Self.contentWidth(of: method, size: titleSize, image: true) <= room
        wraps = Self.contentWidth(of: method, size: titleSize, image: showsImage) > room
        fittedHeight = wraps ? max(Self.height, Self.titleHeight(of: method, size: titleSize, width: room) + 2 * Self.wrappedPadding) : Self.height
    }

    /// Keeps the visible title, image and spoken name in the same state.
    private func updateTitle() {
        title = method.title
        imagePosition = showsImage ? .imageLeading : .noImage
        setVoiceOverLabel(method.title)
        applyLook()
    }

    /// Buttons are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Redraws the fill for the hover or the press.
    override package func pointerStateChanged() {
        applyLook()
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
        let pointed = isHovered || isPressed
        let fill: ColourRole = prominent ? .signInPrimary : pointed ? .rowHover : .cardBackground
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = FabricColor.resolved(fill, in: appearance).color.cgColor
        if prominent {
            let aubergine = FabricColor.resolved(.signInPrimary, in: appearance)
            layer?.backgroundColor = SetupPrimaryButton.shaded(aubergine, hovered: isHovered, pressed: isPressed).color.cgColor
        } else if pointed {
            let base = FabricColor.resolved(.cardBackground, in: appearance).color
            layer?.backgroundColor = base.blended(withFraction: 1, of: FabricColor.resolved(.rowHover, in: appearance).color)?.cgColor
        }
        edge.place(
            in: bounds, radius: cornerRadius, width: prominent ? 0 : edgeLine, colour: FabricColor.resolved(.controlEdge, in: appearance).color.cgColor)
        let ink: ColourRole = prominent ? .onPrimary : .nameText
        let inkColour = FabricColor.resolved(ink, in: appearance).color.withAlphaComponent(isEnabled ? 1 : 0.45)
        attributedTitle = NSAttributedString(string: method.title, attributes: Self.titleAttributes(size: titleSize, colour: inkColour))
        contentTintColor = inkColour
        image = showsImage ? methodImage(in: appearance).map(Self.spaced) : nil
    }

    /// The title's attributes at `size`: Bold, centred, wrapping at word boundaries, in `colour` where given (the
    /// measurements need none).
    static func titleAttributes(size: CGFloat, colour: NSColor? = nil) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping
        var attributes: [NSAttributedString.Key: Any] = [.font: FabricFont.font(size: size, weight: .bold, design: .standard), .paragraphStyle: paragraph]
        attributes[.foregroundColor] = colour
        return attributes
    }

    /// The width `method`'s title takes on one line at `size`, with its image and the gap after it where `image` says.
    static func contentWidth(of method: SetupMethod, size: CGFloat, image: Bool) -> CGFloat {
        let text = (method.title as NSString).size(withAttributes: titleAttributes(size: size)).width.rounded(.up)
        return text + (image ? imageWidth(of: method).map { $0 + imageGap } ?? 0 : 0)
    }

    /// The width of `method`'s image: 18 pt for the server's tile and a picture, the symbol's own width at 17 pt.
    static func imageWidth(of method: SetupMethod) -> CGFloat? {
        switch method.image {
        case .none: nil
        case .symbol(let name): FabricSymbol.image(SymbolUse(name, 17))?.size.width.rounded(.up) ?? imageSide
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

    /// `image` with 10 pt of clear space after it, the gap between a method's image and its label.
    private static func spaced(_ image: NSImage) -> NSImage {
        let size = NSSize(width: image.size.width + imageGap, height: image.size.height)
        let spaced = NSImage(size: size, flipped: false) { _ in
            image.draw(in: NSRect(origin: .zero, size: image.size))
            return true
        }
        spaced.isTemplate = image.isTemplate
        return spaced
    }

    /// The image before the label at 18 pt.
    private func methodImage(in appearance: DesignAppearance) -> NSImage? {
        switch method.image {
        case .none:
            return nil
        case .symbol(let name):
            return FabricSymbol.image(SymbolUse(name, 17))
        case .serverTile(let server):
            return SetupTileView.image(of: server, side: Self.imageSide, appearance: appearance)
        case .picture(let picture):
            let image = NSImage(cgImage: picture.image, size: NSSize(width: Self.imageSide, height: Self.imageSide))
            return image
        }
    }
}

/// The server's tile (DESIGN 3.22.2, registered with `CustomViewAudit`): the rail's account tile at the page header's
/// 30 pt (Slack's brand mark's height), its radius and its Heavy initial scaled from the 48 pt tile's 13 and 25 pt, so the
/// page names the server the way the rail will. On the white page the tile takes the
/// theme's aubergine with the account tile's light letter; on the graphite page, the theme's lighter selected plum with
/// its white letter, so the tile stands off the page in both modes.
package final class SetupTileView: NSView {
    /// The tile's side in the page's header.
    static let headerSide: CGFloat = 30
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

/// The layers of Slack's bordered box (DESIGN 3.22.2; `states/002` at 2x, `states/030` for a refusal), which a field and
/// the region select share: the `cardBackground` fill, radius 12, a 1 pt edge and a 4 pt halo outside it. At rest the
/// edge is `controlEdge` with no halo; focused, Slack's blue `link` with a halo of it at 30 percent; refused, Slack's
/// error edge `inputErrorEdge` with a halo of it at 52 percent (`states/030`: #CE365C under #E598AB).
@MainActor
final class SetupBoxLayers {
    /// The halo around the box while focused or refused.
    let halo = CALayer()
    /// The box's fill.
    let plate = CALayer()
    /// The 1 pt edge, inside the box.
    let edge = InsideEdgeLayer()

    /// Adds the layers to `layer`, the halo under the fill under the edge.
    func install(in layer: CALayer?) {
        layer?.addSublayer(halo)
        layer?.addSublayer(plate)
        layer?.addSublayer(edge)
    }

    /// The colour the edge is stroked in now.
    var edgeColour: CGColor? {
        edge.isHidden ? nil : edge.strokeColor
    }

    /// The halo's colour now; nil while there is none.
    var haloColour: CGColor? {
        halo.isHidden || halo.borderWidth == 0 ? nil : halo.borderColor
    }

    /// Draws `look` for the box `box` of corner `radius` in a view of `bounds`, in `appearance`.
    func apply(_ look: SetupFieldBox.Look, box: CGRect, radius: CGFloat = SetupFieldBox.radius, bounds: CGRect, appearance: DesignAppearance) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        plate.frame = box
        plate.cornerRadius = radius
        plate.cornerCurve = .continuous
        plate.backgroundColor = FabricColor.resolved(.cardBackground, in: appearance).color.cgColor
        CATransaction.commit()
        let (role, opacity): (ColourRole, CGFloat) =
            switch look {
            case .rest: (.controlEdge, 0)
            case .focused: (.link, SetupFieldBox.haloOpacity)
            case .refused: (.inputErrorEdge, SetupFieldBox.refusedHaloOpacity)
            }
        let colour = FabricColor.resolved(role, in: appearance).color
        edge.place(in: box, radius: radius, width: 1, colour: colour.cgColor)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        halo.frame = bounds
        halo.cornerRadius = radius + SetupFieldBox.haloWidth
        halo.cornerCurve = .continuous
        halo.borderWidth = SetupFieldBox.haloWidth
        halo.borderColor = colour.withAlphaComponent(opacity).cgColor
        halo.isHidden = look == .rest
        CATransaction.commit()
    }
}

/// A text field in Slack's bordered box (DESIGN 3.22.2; `states/002` at 2x, `states/030` for a refusal): 46 pt with the
/// look of `SetupBoxLayers`. The view is the box with the halo's 4 pt around it (`outset`), so the halo is drawn inside
/// its bounds. The field itself is the page view's borderless `SetupTextInput` or `SetupSecureInput`, inset 12 pt from
/// each side of the box, as tall as the field editor's line, the line its insertion point spans, and placed so the box's
/// centre is midway between that line's centre and its capitals' centre, or on the line's centre for a secure field's
/// bullets (`SetupFieldLine.centre(of:secure:)`): those fields draw
/// their resting text and placeholder on the line the field editor draws while editing, so the text and the insertion
/// point sit where Slack's do (`states/002` at 2x: the capitals' top 16.5 pt below the top edge, the baseline 16.0 pt
/// above the bottom edge) at rest and while editing alike. Typed text survives a page change. A suffix (Create Account's ":example.org")
/// is drawn in Bold `nameText` straight after what the field holds, or after its placeholder while it is empty, in the
/// same line, so it moves as the user types, as Slack's ".slack.com" does (`states/004`); a text too long for the box
/// scrolls under the field and the suffix stays at the box's trailing end. The suffix takes at most half the box's text
/// room, cut in its middle beyond that, so a long server name never crowds out what the user types or runs past the
/// box. On an onboarding step the box takes Slack's step radius, 8 pt (gallery `02-desktop-onboarding/05`).
package final class SetupFieldBox: NSView {
    /// How the box is drawn.
    package enum Look: Sendable, Equatable {
        /// At rest.
        case rest
        /// The field is being edited.
        case focused
        /// The page refuses what was typed into the field.
        case refused
    }

    /// The box's height: `states/002` at 2x has its edge rows at 326-327 and 416-417, 92 px.
    static let height: CGFloat = 46
    /// The corner radius on a sign-in page.
    static let radius: CGFloat = 12
    /// The corner radius on an onboarding step: Slack's step field (gallery `02-desktop-onboarding/05` at its 1.39 px per
    /// pt: the corner's curve 11 px).
    static let stepRadius: CGFloat = 8
    /// The share of the box's text room the suffix may take at most.
    static let suffixShare: CGFloat = 0.5
    /// The space between each side edge and the text.
    static let textInset: CGFloat = 12
    /// The halo outside the edge while focused or refused.
    static let haloWidth: CGFloat = 4
    /// The room the view keeps around the box for the halo.
    static let outset: CGFloat = haloWidth
    /// The focus halo's opacity.
    static let haloOpacity: CGFloat = 0.3
    /// The refused halo's opacity: `inputErrorEdge` at 52 percent is Slack's #E598AB on white.
    static let refusedHaloOpacity: CGFloat = 0.52
    /// The field inside.
    package let field: NSTextField
    /// How the box is drawn now.
    package var look: Look = .rest {
        didSet {
            if look != oldValue {
                applyLook()
            }
        }
    }
    /// The display options' contrast.
    var contrast: ContrastSetting = .standard {
        didSet { applyLook() }
    }
    /// The corner radius drawn: `radius` on a sign-in page, `stepRadius` on an onboarding step.
    package var cornerRadius: CGFloat = SetupFieldBox.radius {
        didSet {
            if cornerRadius != oldValue {
                applyLook()
            }
        }
    }
    /// The text drawn after the field's text, when the field has one.
    var suffix: String? {
        didSet {
            if suffix != oldValue {
                showSuffix()
            }
        }
    }
    /// The suffix's label, while there is a suffix.
    package private(set) var suffixLabel: SetupLineLabel?
    /// The fill, edge and halo.
    private let layers = SetupBoxLayers()

    /// A box around `field`.
    init(field: NSTextField) {
        self.field = field
        super.init(frame: NSRect(x: 0, y: 0, width: 400 + 2 * Self.outset, height: Self.height + 2 * Self.outset))
        wantsLayer = true
        layers.install(in: layer)
        field.isBezeled = false
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        addSubview(field)
        applyLook()
    }

    /// Boxes are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-down coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// The box's rectangle in the view, inside the halo's room.
    var boxRect: CGRect {
        bounds.insetBy(dx: Self.outset, dy: Self.outset)
    }

    /// The text cursor over the whole box, not only over the field's line, as a click anywhere in it edits the field.
    override package func resetCursorRects() {
        addCursorRect(boxRect, cursor: .iBeam)
    }

    /// A click in the box around the field's line puts the focus in the field.
    override package func mouseDown(with event: NSEvent) {
        guard field.isEnabled, boxRect.contains(convert(event.locationInWindow, from: nil)) else {
            super.mouseDown(with: event)
            return
        }
        clickWindow?.makeFirstResponder(field)
    }

    /// The window the box is in, as AppKit hands it over (`viewWillMove(toWindow:)`), for a click's focus.
    private weak var clickWindow: NSWindow?

    /// Keeps the window the box is joining.
    override package func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        clickWindow = newWindow
    }

    /// The box's frame in the superview: the view's frame less the halo's room.
    package var boxFrame: CGRect {
        frame.insetBy(dx: Self.outset, dy: Self.outset)
    }

    /// The colour the edge is stroked in now.
    package var edgeColour: CGColor? {
        layers.edgeColour
    }

    /// The colour of the halo around the box now; nil while the box has none.
    package var haloColour: CGColor? {
        layers.haloColour
    }

    /// The corner radius the box's fill is drawn with now.
    package var plateRadius: CGFloat {
        layers.plate.cornerRadius
    }

    /// Centres the field's line in the box, keeping the suffix's width free at its trailing end, and puts the suffix
    /// straight after the field's text or placeholder.
    override package func layout() {
        super.layout()
        let box = boxRect
        let font = field.font ?? SetupText.fieldFont
        let height = SetupFieldLine.height(of: font)
        let room = max(0, box.width - 2 * Self.textInset)
        let suffixWidth = min(suffixLabel?.fittingWidth ?? 0, (room * Self.suffixShare).rounded(.down))
        field.frame = CGRect(
            x: box.minX + Self.textInset, y: SetupFieldLine.halfPoint(box.midY - SetupFieldLine.centre(of: font, secure: field is NSSecureTextField)),
            width: room - suffixWidth, height: height)
        if let suffixLabel {
            let ink = field.frame.minX + Self.fieldTextInset(field) + min(shownTextWidth, field.frame.width - 2 * Self.fieldTextInset(field))
            suffixLabel.frame = CGRect(x: (ink - suffixLabel.textInset).rounded(), y: field.frame.minY, width: suffixWidth, height: height)
        }
        applyLook()
    }

    /// The width of what the field shows on its line: its text, or its placeholder while it is empty.
    private var shownTextWidth: CGFloat {
        let text = field.stringValue
        if text.isEmpty {
            return field.placeholderAttributedString?.size().width ?? 0
        }
        return NSAttributedString(string: text, attributes: [.font: field.font ?? SetupText.fieldFont]).size().width
    }

    /// How far a field's text starts in from its leading edge: the cell's inset and the text container's 2 pt line
    /// fragment padding, as a label's.
    static func fieldTextInset(_ field: NSTextField) -> CGFloat {
        (field.cell?.drawingRect(forBounds: NSRect(x: 0, y: 0, width: 100, height: 100)).minX ?? 0) + 2
    }

    /// Makes, updates or removes the suffix's label: a single line drawn on the field's own line (`SetupLineLabel`),
    /// cut in its middle where the box gives it less than its width.
    private func showSuffix() {
        guard let suffix else {
            suffixLabel?.removeFromSuperview()
            suffixLabel = nil
            needsLayout = true
            return
        }
        let text = NSMutableAttributedString(attributedString: SetupText.plain(suffix, font: SetupText.fieldSuffixFont, colour: .nameText, alignment: .left))
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .left
        paragraph.lineBreakMode = .byTruncatingMiddle
        text.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: text.length))
        if let suffixLabel {
            suffixLabel.attributedStringValue = text
        } else {
            let label = SetupLineLabel(text)
            label.lineBreakMode = .byTruncatingMiddle
            addSubview(label)
            suffixLabel = label
        }
        needsLayout = true
    }

    /// Re-resolves the colours.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyLook()
    }

    /// The fill, the edge and the halo in the current appearance.
    private func applyLook() {
        guard layer != nil else {
            return
        }
        layers.apply(look, box: boxRect, radius: cornerRadius, bounds: bounds, appearance: DesignAppearance(effectiveAppearance, contrast: contrast))
    }
}

/// The region pop-up in Slack's select (DESIGN 3.22.2, 3.22.5; `preferences/007`, `preferences/010`, `preferences/026`):
/// a field's box (`SetupBoxLayers`, 46 pt, focused while the pop-up has the keyboard focus) holding the borderless
/// pop-up, the chosen country in 18 pt `nameText` where a field's text starts, and Slack's chevron in `nameText` at the
/// box's trailing end (`preferences/007` at 2x: its ink 9 pt wide and 10.5 pt in from the edge). A click anywhere in the
/// box opens the menu. The view is the box with the halo's 4 pt around it.
package final class SetupSelectBox: NSView {
    /// The chevron image's trailing edge from the box's: its ink ends 10.5 pt in, the image keeping 1.5 pt beside it.
    static let chevronInset: CGFloat = 9
    /// The chevron's point size, at which its ink is Slack's 9 pt wide.
    static let chevronSize: CGFloat = 11
    /// The pop-up inside.
    package let popUp: NSPopUpButton
    /// How the box is drawn now.
    package var look: SetupFieldBox.Look = .rest {
        didSet {
            if look != oldValue {
                applyLook()
            }
        }
    }
    /// The display options' contrast.
    var contrast: ContrastSetting = .standard {
        didSet { applyLook() }
    }
    /// The chevron.
    package let chevron = NSImageView()
    /// The fill, edge and halo.
    private let layers = SetupBoxLayers()

    /// A box around `popUp`.
    init(popUp: NSPopUpButton) {
        self.popUp = popUp
        super.init(frame: NSRect(x: 0, y: 0, width: 400 + 2 * SetupFieldBox.outset, height: SetupFieldBox.height + 2 * SetupFieldBox.outset))
        wantsLayer = true
        layers.install(in: layer)
        chevron.image = FabricSymbol.image(SymbolUse(.chevronDown, Self.chevronSize, .medium))
        chevron.contentTintColor = FabricColor.color(.nameText)
        chevron.imageScaling = .scaleNone
        chevron.hideFromVoiceOver()
        addSubview(chevron)
        addSubview(popUp)
        applyLook()
    }

    /// Boxes are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-down coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// The box's rectangle in the view, inside the halo's room.
    var boxRect: CGRect {
        bounds.insetBy(dx: SetupFieldBox.outset, dy: SetupFieldBox.outset)
    }

    /// The box's frame in the superview.
    package var boxFrame: CGRect {
        frame.insetBy(dx: SetupFieldBox.outset, dy: SetupFieldBox.outset)
    }

    /// The colour the edge is stroked in now.
    package var edgeColour: CGColor? {
        layers.edgeColour
    }

    /// Centres the pop-up's line in the box as a field's, its title where a field's text starts, and the chevron at the
    /// trailing end.
    override package func layout() {
        super.layout()
        let box = boxRect
        let height = ceil(popUp.fittingSize.height)
        let chevronSize = chevron.image?.size ?? CGSize(width: 12, height: 8)
        chevron.frame = CGRect(
            x: box.maxX - Self.chevronInset - chevronSize.width, y: (box.midY - chevronSize.height / 2).rounded(), width: chevronSize.width,
            height: chevronSize.height)
        popUp.frame = CGRect(
            x: box.minX + SetupFieldBox.textInset - SetupSelectCell.titleInset, y: (box.minY + (box.height - height) / 2).rounded(),
            width: max(0, chevron.frame.minX - 8 - box.minX - SetupFieldBox.textInset + SetupSelectCell.titleInset), height: height)
        applyLook()
    }

    /// The pointing hand over the box while a click opens its menu.
    override package func resetCursorRects() {
        if popUp.isEnabled {
            addCursorRect(boxRect, cursor: .pointingHand)
        }
    }

    /// A click in the box opens the pop-up's menu.
    override package func mouseDown(with event: NSEvent) {
        guard popUp.isEnabled else {
            return
        }
        popUp.performClick(nil)
    }

    /// Re-resolves the colours.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyLook()
    }

    /// The fill, the edge and the halo in the current appearance, the chevron dimmed with the pop-up.
    private func applyLook() {
        guard layer != nil else {
            return
        }
        chevron.alphaValue = popUp.isEnabled ? 1 : 0.45
        layers.apply(look, box: boxRect, bounds: bounds, appearance: DesignAppearance(effectiveAppearance, contrast: contrast))
    }
}

/// The region select's pop-up: borderless, with no arrows of its own, its title in the select's 18 pt `nameText`. It
/// takes the keyboard focus as the system's pop-up does, only with Keyboard Navigation on, so a click opens its menu
/// without taking the focus from the field being edited.
package final class SetupRegionPopUp: NSPopUpButton {
    /// Whether Keyboard Navigation (System Settings > Keyboard) is on; the page hands over its own reading.
    package var keyboardNavigation: () -> Bool = { NSApp.isFullKeyboardAccessEnabled }

    /// A pop-up of the select's look.
    init() {
        super.init(frame: .zero, pullsDown: false)
        isBordered = false
        (cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        focusRingType = .none
        font = SetupText.fieldFont
    }

    /// Pop-ups are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The cell that draws the title in `nameText`.
    override package class var cellClass: AnyClass? {
        get { SetupSelectCell.self }
        set {}
    }

    /// Takes the keyboard focus as a bordered pop-up does: only with Keyboard Navigation on, so a click never ends the
    /// editing of a field; the page decides when Tab stops here (`SetupPageView.moveFocus(from:forward:)`).
    override package var acceptsFirstResponder: Bool {
        isEnabled && keyboardNavigation()
    }

    /// Joins the window's key-view loop as a bordered pop-up does, which AppKit leaves a borderless one out of.
    override package var canBecomeKeyView: Bool {
        isEnabled && !isHiddenOrHasHiddenAncestor
    }

}

/// The select's cell: AppKit draws a pop-up's title in `controlTextColor`; Slack's select draws it in its field text's
/// ink, so the cell draws the title in `nameText` (dimmed while disabled).
final class SetupSelectCell: NSPopUpButtonCell {
    /// How far in from the cell's leading edge a borderless pop-up draws its title (measured on the renders at 2x), so
    /// the title's ink starts where a field's text does.
    static let titleInset: CGFloat = 7

    /// Draws the title in `nameText`.
    override func drawTitle(_ title: NSAttributedString, withFrame frame: NSRect, in controlView: NSView) -> NSRect {
        let ink = FabricColor.resolved(.nameText, in: DesignAppearance(controlView.effectiveAppearance)).color.withAlphaComponent(isEnabled ? 1 : 0.45)
        let drawn = NSMutableAttributedString(attributedString: title)
        drawn.addAttribute(.foregroundColor, value: ink, range: NSRange(location: 0, length: drawn.length))
        return super.drawTitle(drawn, withFrame: frame, in: controlView)
    }
}

/// A checkbox of the setup window in Slack's look (DESIGN 3.22.8; `states/030` at 2x): a 13 pt square of radius 2 with a
/// 1 pt `prefsChoiceEdge` edge (Slack's #767676) on `cardBackground`, filled `link` with an `onPrimary` tick while on,
/// then 12 pt, then its title in 15 pt Lato `bodyText`, the square centred on the title's capitals. The view draws both
/// from its state and its `attributedTitle`, so VoiceOver reads a checkbox with its title and value. Like the system's
/// checkbox it takes the keyboard focus, and draws the focus ring round its square, only with Keyboard Navigation on, so
/// a click toggles it without taking the focus.
package final class SetupCheckboxButton: SetupPointerButton {
    /// The square's side.
    static let side: CGFloat = 13
    /// The square's corner radius.
    static let radius: CGFloat = 2
    /// The space between the square and the title.
    static let gap: CGFloat = 12
    /// The row's height: a 15 pt line.
    static let rowHeight: CGFloat = SetupText.lineHeight
    /// The display options' contrast.
    let contrast: ContrastSetting
    /// Whether Keyboard Navigation (System Settings > Keyboard) is on; the page hands over its own reading.
    package var keyboardNavigation: () -> Bool = { NSApp.isFullKeyboardAccessEnabled }

    /// A checkbox titled `title`, ticked when `isOn`.
    init(title: String, isOn: Bool, contrast: ContrastSetting) {
        self.contrast = contrast
        super.init(frame: .zero)
        setButtonType(.switch)
        isBordered = false
        self.title = title
        attributedTitle = SetupText.plain(title, font: SetupText.lineFont, colour: .bodyText, alignment: .left)
        state = isOn ? .on : .off
        setVoiceOverLabel(title)
        frame.size = intrinsicContentSize
    }

    /// Buttons are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-down coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// The square, the gap and the title on one 22 pt line.
    override package var intrinsicContentSize: NSSize {
        NSSize(width: Self.side + Self.gap + attributedTitle.size().width.rounded(.up), height: Self.rowHeight)
    }

    /// Redraws on a change of state.
    override package var state: NSControl.StateValue {
        didSet { needsDisplay = true }
    }

    /// Dims while disabled.
    override package var isEnabled: Bool {
        didSet { alphaValue = isEnabled ? 1 : 0.45 }
    }

    /// Takes the keyboard focus as the system's checkbox does: only with Keyboard Navigation on, so a click never ends
    /// the editing of a field; the page decides when Tab stops here (`SetupPageView.moveFocus(from:forward:)`).
    override package var acceptsFirstResponder: Bool {
        isEnabled && keyboardNavigation()
    }

    /// The title's baseline under the view's top: the line centred in the row.
    var baseline: CGFloat {
        let font = SetupText.lineFont
        return ((Self.rowHeight - (font.ascender - font.descender)) / 2 + font.ascender).rounded()
    }

    /// The square, centred on the title's capitals.
    package var squareRect: CGRect {
        let capsMiddle = baseline - SetupText.lineFont.capHeight / 2
        return CGRect(x: 0, y: (capsMiddle - Self.side / 2).rounded(), width: Self.side, height: Self.side)
    }

    /// Draws the square, its tick and the title.
    override package func draw(_ dirtyRect: NSRect) {
        let appearance = DesignAppearance(effectiveAppearance, contrast: contrast)
        let square = squareRect
        if state == .on {
            FabricColor.resolved(.link, in: appearance).color.setFill()
            NSBezierPath(roundedRect: square, xRadius: Self.radius, yRadius: Self.radius).fill()
            let tick = NSBezierPath()
            tick.move(to: CGPoint(x: square.minX + 3, y: square.minY + 6.8))
            tick.line(to: CGPoint(x: square.minX + 5.4, y: square.minY + 9.2))
            tick.line(to: CGPoint(x: square.minX + 10, y: square.minY + 4))
            tick.lineWidth = 1.8
            tick.lineCapStyle = .round
            tick.lineJoinStyle = .round
            FabricColor.resolved(.onPrimary, in: appearance).color.setStroke()
            tick.stroke()
        } else {
            FabricColor.resolved(.cardBackground, in: appearance).color.setFill()
            let inside = square.insetBy(dx: 0.5, dy: 0.5)
            let path = NSBezierPath(roundedRect: inside, xRadius: Self.radius - 0.5, yRadius: Self.radius - 0.5)
            path.fill()
            path.lineWidth = 1
            FabricColor.resolved(.prefsChoiceEdge, in: appearance).color.setStroke()
            path.stroke()
        }
        let font = SetupText.lineFont
        let title = SetupText.plain(self.title, font: font, colour: .bodyText, alignment: .left)
            .withColour(FabricColor.resolved(.bodyText, in: appearance).color)
        title.draw(at: CGPoint(x: Self.side + Self.gap, y: baseline - font.ascender))
    }

    /// The focus ring follows the square.
    override package func drawFocusRingMask() {
        NSBezierPath(roundedRect: squareRect, xRadius: Self.radius, yRadius: Self.radius).fill()
    }

    /// The square's bounds, for the focus ring.
    override package var focusRingMaskBounds: NSRect {
        squareRect
    }
}

/// The page's primary button (DESIGN 3.22.1), Slack's sign-in button (`states/002` at 2x, gallery
/// `02-desktop-onboarding/01`): the column's width, 44 pt, radius 12, filled `signInPrimary` with its title in 18 pt Bold
/// `onPrimary`; while it waits for something only the user can do (the terms not all ticked), Slack's disabled button
/// (gallery `02-desktop-onboarding/04`): filled `signInPrimaryDisabled` with the title in `signInSecondaryText`, drawn as
/// it is rather than dimmed by AppKit. While a request of the page runs it keeps Slack's aubergine and cannot be pressed:
/// running its own request it draws Slack's spinner (`SetupSpinner`, 20 pt in `onPrimary`) in place of its title, as
/// Slack's sign-in button does while it signs in; held while another of the page's requests runs, its title stays at 60
/// percent. It never turns grey for a request. It sits under the page's fields, is the window's default button and
/// Return presses it. On an onboarding step it is Slack's step primary ("Next", `states/012` at 1x: 200 × 44 pt; gallery
/// `02-desktop-onboarding/05`: radius 8) at the leading edge, at least 200 pt wide and 30 pt beside a longer title.
/// Never glass.
package final class SetupPrimaryButton: SetupPointerButton {
    /// What the primary does while a request of its page runs.
    package enum Activity: Sendable, Equatable {
        /// No request runs: enabled or Slack's disabled button, as `isEnabled` says.
        case idle
        /// Its own request runs: the spinner in place of the title.
        case running
        /// Another request of the page runs: the title at 60 percent.
        case held
    }

    /// The spinner's side inside the button.
    static let spinnerSide: CGFloat = 20
    /// The button's height.
    static let height: CGFloat = 44
    /// The corner radius.
    static let radius: CGFloat = 12
    /// An onboarding step's primary: its least width, the space beside a longer title and its corner radius.
    static let step = (width: CGFloat(200), padding: CGFloat(30), radius: CGFloat(8))
    /// The black laid over the aubergine while hovered and while pressed (DESIGN 3.22.2, "Hover, press and pointer").
    static let shade = (hovered: CGFloat(0.12), pressed: CGFloat(0.24))

    /// `fill` darkened for the pointer: by `shade.pressed` while pressed, `shade.hovered` while hovered, as is at rest.
    static func shaded(_ fill: SRGBValue, hovered: Bool, pressed: Bool) -> SRGBValue {
        let black = pressed ? shade.pressed : hovered ? shade.hovered : 0
        return black == 0 ? fill : SRGBValue.black(alpha: black).over(fill)
    }
    /// The display options' contrast.
    private(set) var contrast: ContrastSetting
    /// The display options' motion, which the spinner follows.
    private(set) var motion: MotionSetting
    /// The corner radius drawn: 12 pt, or a step's 8 pt.
    var cornerRadius: CGFloat = SetupPrimaryButton.radius {
        didSet { applyLook() }
    }
    /// What the button does while a request of the page runs.
    package var activity = Activity.idle {
        didSet { applyLook() }
    }
    /// The spinner, while the button's own request runs.
    package private(set) var spinner: SetupSpinner?

    /// The width the button takes on an onboarding step.
    var stepWidth: CGFloat {
        max(Self.step.width, (attributedTitle.size().width + 2 * Self.step.padding).rounded(.up))
    }

    /// A primary titled `title`.
    init(title: String, contrast: ContrastSetting, motion: MotionSetting = .standard) {
        self.contrast = contrast
        self.motion = motion
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: Self.height))
        self.title = title
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryChange)
        wantsLayer = true
        keyEquivalent = "\r"
        setVoiceOverLabel(title)
        applyLook()
    }

    /// Applies the measured corner radius for the current page arrangement.
    func configurePlacement(isStep: Bool) {
        cornerRadius = isStep ? Self.step.radius : Self.radius
    }

    /// Updates the current title and appearance while preserving the native responder.
    func show(title: String, contrast: ContrastSetting, motion: MotionSetting) {
        if self.contrast != contrast || self.motion != motion {
            spinner?.removeFromSuperview()
            spinner = nil
        }
        self.contrast = contrast
        self.motion = motion
        self.title = title
        setVoiceOverLabel(title)
        applyLook()
    }

    /// Buttons are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The cell that draws the title as the button sets it, enabled or not.
    override package class var cellClass: AnyClass? {
        get { SetupPrimaryButtonCell.self }
        set {}
    }

    /// Redraws the disabled look.
    override package var isEnabled: Bool {
        didSet { applyLook() }
    }

    /// Redraws the fill for the hover or the press.
    override package func pointerStateChanged() {
        applyLook()
    }

    /// Re-resolves the colours.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyLook()
    }

    /// Centres the spinner.
    override package func layout() {
        super.layout()
        let side = Self.spinnerSide
        spinner?.frame = CGRect(x: ((bounds.width - side) / 2).rounded(), y: ((bounds.height - side) / 2).rounded(), width: side, height: side)
    }

    /// The fill, and the title or the spinner, in the current appearance.
    private func applyLook() {
        let appearance = DesignAppearance(effectiveAppearance, contrast: contrast)
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        let aubergine = isEnabled || activity != .idle
        let pointed = isEnabled && activity == .idle
        let fill = FabricColor.resolved(aubergine ? .signInPrimary : .signInPrimaryDisabled, in: appearance)
        layer?.backgroundColor = Self.shaded(fill, hovered: pointed && isHovered, pressed: pointed && isPressed).color.cgColor
        let role: ColourRole = aubergine ? .onPrimary : .signInSecondaryText
        let ink = FabricColor.resolved(role, in: appearance).color.withAlphaComponent(activity == .held ? 0.6 : 1)
        attributedTitle =
            activity == .running
            ? NSAttributedString(string: "") : SetupText.plain(title, font: SetupText.buttonFont, colour: role, alignment: .center).withColour(ink)
        if activity == .running, spinner == nil {
            let spinner = SetupSpinner(side: Self.spinnerSide, colour: .onPrimary, contrast: contrast, motion: motion)
            addSubview(spinner)
            self.spinner = spinner
            needsLayout = true
        } else if activity != .running, let spinner {
            spinner.removeFromSuperview()
            self.spinner = nil
        }
    }
}

/// Slack's spinner (DESIGN 3.22.2), drawn by Fabric where AppKit would draw its spoked wheel: a ring `side` across in its
/// colour at 25 percent, and a quarter of the ring at full strength that turns once every 0.8 s, both `side / 8` wide with
/// round ends, as Slack's loading ring on its sign-in buttons. Under Reduce Motion the quarter stands still; a render,
/// which draws the layers' model, shows it at the top. Hidden from VoiceOver: the status line or the button beside it
/// says what runs.
package final class SetupSpinner: NSView {
    /// A status line's spinner.
    static let statusSide: CGFloat = 12
    /// The spinner of "Setting up your account…".
    static let pageSide: CGFloat = 16
    /// The key of the turning animation.
    package static let turnKey = "setupSpinnerTurn"
    /// One turn's duration.
    static let turn: CFTimeInterval = 0.8
    /// How much of the ring the turning arc covers.
    static let arcShare: CGFloat = 0.25
    /// The colour of the ring and its arc.
    let colour: ColourRole
    /// The display options' contrast.
    let contrast: ContrastSetting
    /// The display options' motion: the arc turns only with standard motion.
    let motion: MotionSetting
    /// The faint ring.
    private let track = CAShapeLayer()
    /// The arc that turns.
    package let arc = CAShapeLayer()

    /// A spinner `side` across in `colour`.
    init(side: CGFloat, colour: ColourRole, contrast: ContrastSetting, motion: MotionSetting) {
        self.colour = colour
        self.contrast = contrast
        self.motion = motion
        super.init(frame: CGRect(x: 0, y: 0, width: side, height: side))
        wantsLayer = true
        layer?.addSublayer(track)
        layer?.addSublayer(arc)
        hideFromVoiceOver()
        applyLook()
    }

    /// Spinners are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-down coordinates, so the arc starts at the top.
    override package var isFlipped: Bool {
        true
    }

    /// Places the ring and the arc in the new bounds.
    override package func layout() {
        super.layout()
        applyLook()
    }

    /// Re-resolves the colour.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyLook()
    }

    /// Turns while in a window with standard motion; stands still otherwise.
    override package func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        guard newWindow != nil, motion == .standard else {
            arc.removeAnimation(forKey: Self.turnKey)
            return
        }
        let turning = CABasicAnimation(keyPath: "transform.rotation.z")
        turning.fromValue = 0
        turning.toValue = 2 * CGFloat.pi
        turning.duration = Self.turn
        turning.repeatCount = .infinity
        turning.isRemovedOnCompletion = false
        arc.add(turning, forKey: Self.turnKey)
    }

    /// The ring and the arc in the current bounds and appearance.
    private func applyLook() {
        let appearance = DesignAppearance(effectiveAppearance, contrast: contrast)
        let ink = FabricColor.resolved(colour, in: appearance).color
        let width = max(1.5, bounds.width / 8)
        let circle = CGMutablePath()
        circle.addArc(
            center: CGPoint(x: bounds.midX, y: bounds.midY), radius: max(0, (bounds.width - width) / 2), startAngle: -CGFloat.pi / 2,
            endAngle: 1.5 * CGFloat.pi, clockwise: false)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for shape in [track, arc] {
            shape.frame = bounds
            shape.path = circle
            shape.fillColor = nil
            shape.lineWidth = width
            shape.lineCap = .round
        }
        track.strokeColor = ink.withAlphaComponent(0.25).cgColor
        arc.strokeColor = ink.cgColor
        arc.strokeStart = 0
        arc.strokeEnd = Self.arcShare
        CATransaction.commit()
    }
}

/// The primary's cell: AppKit draws a disabled button's title in its own dimmed grey, where Slack's disabled button keeps
/// its dark title, so the cell draws the title the button set.
final class SetupPrimaryButtonCell: SetupPointerButtonCell {
    /// Draws the button's own title in `frame`, whatever the state.
    override func drawTitle(_ title: NSAttributedString, withFrame frame: NSRect, in controlView: NSView) -> NSRect {
        super.drawTitle(attributedTitle, withFrame: frame, in: controlView)
    }
}

/// The callout's plate (DESIGN 3.22.2), Slack's yellow note (gallery `02-desktop-onboarding/01`, measured at the capture's
/// scale): `signInNoteFill`, radius 4, with a 20 pt wide, 10 pt tall pointer on its top edge 36 pt in from its leading
/// edge, pointing up at the field it concerns. The view is the plate with the pointer's 10 pt above it.
package final class SetupCalloutPlate: NSView {
    /// The pointer's height above the plate.
    static let pointerHeight = SetupPageMetrics.calloutPointerHeight
    /// The pointer's width at its base.
    static let pointerWidth: CGFloat = 20
    /// The pointer's centre from the plate's leading edge.
    static let pointerCentre: CGFloat = 36
    /// The plate's corner radius.
    static let radius: CGFloat = 4
    /// Where the sentence's and the links' glyphs start inside the plate: Slack's 27.5 px at the replica's 2.18 px per pt.
    static let textInset: CGFloat = 12
    /// The space between the plate's top and the sentence's line, so its capitals start 14.7 pt down as Slack's.
    static let topPadding: CGFloat = 7
    /// The space between the links' line and the plate's bottom, so the plate ends 24.5 pt under the links' capitals.
    static let bottomPadding: CGFloat = 10.5
    /// How much lower than centred a link's 18 pt frame sits on its 22 pt line, so the links' lines are 22.25 pt apart
    /// from the sentence's as Slack's are.
    static let linkDrop: CGFloat = 2.5
    /// The display options' contrast.
    let contrast: ContrastSetting

    /// A plate in the fill `contrast` resolves.
    init(contrast: ContrastSetting) {
        self.contrast = contrast
        super.init(frame: .zero)
    }

    /// Plates are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-down coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// The plate's rectangle, under the pointer.
    package var plateRect: CGRect {
        CGRect(x: 0, y: Self.pointerHeight, width: bounds.width, height: max(0, bounds.height - Self.pointerHeight))
    }

    /// The pointer's tip.
    package var pointerTip: CGPoint {
        CGPoint(x: Self.pointerCentre, y: 0)
    }

    /// The fill now.
    package var fillColour: NSColor {
        FabricColor.resolved(.signInNoteFill, in: DesignAppearance(effectiveAppearance, contrast: contrast)).color
    }

    /// Draws the plate and its pointer.
    override package func draw(_ dirtyRect: NSRect) {
        fillColour.setFill()
        NSBezierPath(roundedRect: plateRect, xRadius: Self.radius, yRadius: Self.radius).fill()
        let pointer = NSBezierPath()
        pointer.move(to: CGPoint(x: Self.pointerCentre - Self.pointerWidth / 2, y: Self.pointerHeight + 0.5))
        pointer.line(to: pointerTip)
        pointer.line(to: CGPoint(x: Self.pointerCentre + Self.pointerWidth / 2, y: Self.pointerHeight + 0.5))
        pointer.close()
        pointer.fill()
    }

    /// Redraws in the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// The page's leading button (Back, Cancel, Skip for Now, Not Now), Slack's quiet text button ("Skip this step",
/// gallery `02-desktop-onboarding/05`): Bold `metaText` with no bezel, 15 pt centred under the primary on a sign-in page
/// and Slack's 18 pt last on an onboarding step's button row; Escape presses it.
package final class SetupQuietButton: SetupPointerButton {
    /// The plate's reach beyond the button on each side and above and below, and its corner radius: Slack's quiet text
    /// button shows a light grey rounded plate round its words while hovered.
    static let plate = (x: CGFloat(10), y: CGFloat(4), radius: CGFloat(6))
    /// The display options' contrast.
    private(set) var contrast: ContrastSetting
    /// The plate, a view of its own just behind the button in the button's superview, so it reaches past the
    /// button's edges and lies under its title.
    package let plateView = SetupQuietPlate()
    /// The superview the button is joining, as AppKit hands it over (`viewWillMove(toSuperview:)`).
    private weak var host: NSView?

    /// A quiet button titled `title` in `font`.
    init(title: String, font: NSFont = SetupText.quietButtonFont, contrast: ContrastSetting = .standard) {
        self.contrast = contrast
        super.init(frame: .zero)
        isBordered = false
        bezelStyle = .inline
        setButtonType(.momentaryChange)
        keyEquivalent = "\u{1b}"
        show(title: title, font: font, contrast: contrast)
    }

    /// Updates the quiet action's words and size without replacing its native responder.
    func show(title: String, font: NSFont, contrast: ContrastSetting) {
        self.title = title
        self.contrast = contrast
        plateView.fill = plateFill
        attributedTitle = SetupText.plain(title, font: font, colour: .metaText, alignment: .center)
        setVoiceOverLabel(title)
        sizeToFit()
    }

    /// Buttons are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Dims the title while disabled.
    override package var isEnabled: Bool {
        didSet { alphaValue = isEnabled ? 1 : 0.45 }
    }

    /// The fill behind the title as it is now: `rowHover` while hovered, `rowHover` twice over while pressed, none at
    /// rest.
    package var plateFill: SRGBValue? {
        guard isPressed || isHovered else {
            return nil
        }
        let appearance = DesignAppearance(effectiveAppearance, contrast: contrast)
        let fill = FabricColor.resolved(.rowHover, in: appearance)
        return isPressed ? fill.withAlpha(1 - (1 - fill.alpha) * (1 - fill.alpha)) : fill
    }

    /// Redraws the plate.
    override package func pointerStateChanged() {
        plateView.fill = plateFill
    }

    /// Takes the plate out of the superview it leaves.
    override package func viewWillMove(toSuperview newSuperview: NSView?) {
        super.viewWillMove(toSuperview: newSuperview)
        plateView.removeFromSuperview()
        host = newSuperview
    }

    /// Puts the plate just behind the button in its new superview.
    override package func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        host?.addSubview(plateView, positioned: .below, relativeTo: self)
        placePlate()
    }

    /// Moves the plate with the button.
    override package func setFrameOrigin(_ newOrigin: NSPoint) {
        super.setFrameOrigin(newOrigin)
        placePlate()
    }

    /// Sizes the plate with the button.
    override package func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        placePlate()
    }

    /// Re-resolves the plate's colour.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        plateView.fill = plateFill
    }

    /// The plate round the button's frame.
    private func placePlate() {
        plateView.frame = frame.insetBy(dx: -Self.plate.x, dy: -Self.plate.y)
    }
}

/// The quiet button's plate: a rounded rectangle in its fill, nothing at rest. It takes no click (a click there reaches
/// what lies under it) and is not an element for VoiceOver.
package final class SetupQuietPlate: NSView {
    /// The fill, none at rest.
    package var fill: SRGBValue? {
        didSet {
            if fill != oldValue {
                needsDisplay = true
            }
        }
    }

    /// An empty plate.
    init() {
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Takes no click.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// The rounded rectangle in the fill.
    override package func draw(_ dirtyRect: NSRect) {
        guard let fill else {
            return
        }
        fill.color.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: SetupQuietButton.plate.radius, yRadius: SetupQuietButton.plate.radius).fill()
    }
}

/// Recolouring a built string, for the primary's title in the colour its appearance resolves.
extension NSAttributedString {
    /// The string with its foreground colour set to `colour` throughout.
    fileprivate func withColour(_ colour: NSColor) -> NSAttributedString {
        let copy = NSMutableAttributedString(attributedString: self)
        copy.addAttribute(.foregroundColor, value: colour, range: NSRange(location: 0, length: copy.length))
        return copy
    }
}
