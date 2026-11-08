package import AppKit

/// The frame's glyphs that SF Symbols has no match for, drawn as vectors to Slack's measurements (DESIGN.md 2.8): the
/// title bar's sidebar toggle, the header's padlock and headphones, the tab row's Messages bubble and push-pin, and the
/// rail's Home and DMs. Each is a template
/// image exactly its ink's size, with no padding, so a view that centres it centres the ink, and it takes its
/// colour from the view's tint as a symbol does.
///
/// The numbers are points measured on Slack's 2x captures (shell/002, shell/063, channel-header/001, /009 and /011),
/// y growing down from the ink's top edge.
///
/// ```swift
/// button.image = SlackGlyph.padlock.image(label: "Private")
/// ```
nonisolated package enum SlackGlyph: Sendable, Hashable, CaseIterable {
    /// The title bar's Show Sidebar: a rounded panel whose leading column is filled, with three short bars cut out
    /// of it (shell/063).
    case sidebarToggle
    /// The header's padlock for a room people must be invited to or ask to join: a filled body under a shackle
    /// (channel-header/009).
    case padlock
    /// The call button's headphones: a band and two outlined ear cups (channel-header/011).
    case headphones
    /// The rail's Home at rest: an outlined house with a dot for its window.
    case home
    /// The rail's Home while chosen: the filled house with a round window cut out (shell/002).
    case homeFilled
    /// The rail's DMs at rest: two outlined speech bubbles, the small one in front (shell/002).
    case directMessages
    /// The rail's DMs while chosen: the two bubbles filled.
    case directMessagesFilled
    /// The header's chevron after the title: a thin open V, 6.5 x 4 pt of ink (owner/01).
    case chevron
    /// The Messages tab at rest: Slack's round bubble outlined, its tail a corner at the bottom trailing side.
    case messages
    /// The Messages tab while selected: the bubble filled (channel-header/001).
    case messagesFilled
    /// The Pins tab at rest: Slack's push-pin outlined, tilted so its needle points to the bottom trailing corner
    /// (channel-header/001, /002).
    case pin
    /// The Pins tab while selected: the pin's head and flange filled.
    case pinFilled

    /// The ink's size.
    package var size: CGSize {
        switch self {
        case .sidebarToggle: CGSize(width: 17, height: 15)
        case .padlock: CGSize(width: 13, height: 15)
        case .headphones: CGSize(width: 17, height: 17.5)
        case .home, .homeFilled, .directMessages, .directMessagesFilled: CGSize(width: 17, height: 17)
        case .chevron: CGSize(width: 6.5, height: 4)
        case .messages, .messagesFilled: CGSize(width: 14, height: 14)
        case .pin, .pinFilled: CGSize(width: 13.5, height: 13.5)
        }
    }

    /// The stroke of the outlined glyphs.
    package static let stroke: CGFloat = 1.5

    /// The glyph as a template image `label` describes to VoiceOver (empty where the glyph is decoration beside words
    /// that say it, as the header's padlock beside the title button).
    @MainActor
    package func image(label: String) -> NSImage {
        let glyph = self
        let image = NSImage(size: size, flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else {
                return false
            }
            glyph.draw(in: context, rect: rect)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = label
        return image
    }

    /// Draws the glyph into `context`, whose y grows down, scaled to `rect`, in the context's own fill and stroke colour
    /// (black in an image's context, which a template image takes only the coverage of).
    package func draw(in context: CGContext, rect: CGRect) {
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: rect.width / size.width, y: rect.height / size.height)
        context.setLineWidth(Self.stroke)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        switch self {
        case .sidebarToggle: Self.drawSidebarToggle(context)
        case .padlock: Self.drawPadlock(context)
        case .headphones: Self.drawHeadphones(context)
        case .home: Self.drawHome(context, filled: false)
        case .homeFilled: Self.drawHome(context, filled: true)
        case .directMessages: Self.drawBubbles(context, filled: false)
        case .directMessagesFilled: Self.drawBubbles(context, filled: true)
        case .chevron: Self.drawChevron(context)
        case .messages: Self.drawMessageBubble(context, filled: false)
        case .messagesFilled: Self.drawMessageBubble(context, filled: true)
        case .pin: Self.drawPin(context, filled: false)
        case .pinFilled: Self.drawPin(context, filled: true)
        }
    }

    /// The panel: the outline 1.5 pt wide with 3.5 pt corners, the leading 9 pt filled, three 3 x 1.5 pt bars cut out
    /// of the filled column 3 pt in, centred 4.5, 7.5 and 10.5 pt down.
    private static func drawSidebarToggle(_ context: CGContext) {
        let outer = CGRect(x: 0, y: 0, width: 17, height: 15)
        let path = CGMutablePath()
        path.addRoundedRect(in: outer, cornerWidth: 3.5, cornerHeight: 3.5)
        let inner = CGRect(x: 9, y: stroke, width: 17 - stroke - 9, height: 15 - 2 * stroke)
        path.addPath(roundedRect(inner, topLeading: 0, topTrailing: 2, bottomLeading: 0, bottomTrailing: 2))
        for centre in [4.5, 7.5, 10.5] as [CGFloat] {
            path.addRoundedRect(in: CGRect(x: 3, y: centre - 0.75, width: 3, height: 1.5), cornerWidth: 0.75, cornerHeight: 0.75)
        }
        context.addPath(path)
        context.fillPath(using: .evenOdd)
    }

    /// The padlock: a 13 x 10 pt body with 2.5 pt corners from 5 pt down, under a shackle 8 pt wide outside, its
    /// stroke 1.5 pt, its top at the ink's top.
    private static func drawPadlock(_ context: CGContext) {
        let body = CGMutablePath()
        body.addRoundedRect(in: CGRect(x: 0, y: 5, width: 13, height: 10), cornerWidth: 2.5, cornerHeight: 2.5)
        context.addPath(body)
        context.fillPath()
        let half = stroke / 2
        let radius = 4 - half
        let shackle = CGMutablePath()
        shackle.move(to: CGPoint(x: 6.5 - radius, y: 6))
        shackle.addLine(to: CGPoint(x: 6.5 - radius, y: 4))
        shackle.addArc(center: CGPoint(x: 6.5, y: 4), radius: radius, startAngle: .pi, endAngle: 0, clockwise: false)
        shackle.addLine(to: CGPoint(x: 6.5 + radius, y: 6))
        context.setLineCap(.butt)
        context.addPath(shackle)
        context.strokePath()
    }

    /// The headphones: the band a half circle of 8.5 pt outside radius whose sides run straight down into the cups, and
    /// each cup a 4.5 x 7.5 pt outline (on the stroke's centre) with 2.25 pt corners, its outer side on the band's.
    private static func drawHeadphones(_ context: CGContext) {
        let half = stroke / 2
        let band = CGMutablePath()
        band.move(to: CGPoint(x: half, y: 14))
        band.addLine(to: CGPoint(x: half, y: 8.5))
        band.addArc(center: CGPoint(x: 8.5, y: 8.5), radius: 8.5 - half, startAngle: .pi, endAngle: 0, clockwise: false)
        band.addLine(to: CGPoint(x: 17 - half, y: 14))
        context.addPath(band)
        for x in [half, 17 - half - 4.5] as [CGFloat] {
            let cup = CGMutablePath()
            cup.addRoundedRect(in: CGRect(x: x, y: 9.25, width: 4.5, height: 7.5), cornerWidth: 2.25, cornerHeight: 2.25)
            context.addPath(cup)
        }
        context.strokePath()
    }

    /// The house: a roof from the top centre to eaves 17 pt wide at 6 pt down, walls 14 pt wide to the bottom with 3 pt
    /// corners, and a 3 pt round window centred 10.5 pt in and 9.75 pt down. Filled, the window is cut out; at rest
    /// the outline is 1.5 pt and the window a 2.5 pt dot.
    private static func drawHome(_ context: CGContext, filled: Bool) {
        let window = CGPoint(x: 10.5, y: 9.75)
        if filled {
            let path = CGMutablePath()
            path.move(to: CGPoint(x: 4, y: 3))
            path.addArc(tangent1End: CGPoint(x: 8.5, y: 0), tangent2End: CGPoint(x: 17, y: 5.75), radius: 1.5)
            path.addArc(tangent1End: CGPoint(x: 17, y: 5.75), tangent2End: CGPoint(x: 17, y: 6.5), radius: 0.5)
            path.addLine(to: CGPoint(x: 17, y: 6.5))
            path.addLine(to: CGPoint(x: 15.5, y: 6.5))
            path.addArc(tangent1End: CGPoint(x: 15.5, y: 17), tangent2End: CGPoint(x: 1.5, y: 17), radius: 3)
            path.addArc(tangent1End: CGPoint(x: 1.5, y: 17), tangent2End: CGPoint(x: 1.5, y: 6.5), radius: 3)
            path.addLine(to: CGPoint(x: 1.5, y: 6.5))
            path.addLine(to: CGPoint(x: 0, y: 6.5))
            path.addArc(tangent1End: CGPoint(x: 0, y: 5.75), tangent2End: CGPoint(x: 8.5, y: 0), radius: 0.5)
            path.closeSubpath()
            path.addEllipse(in: CGRect(x: window.x - 1.5, y: window.y - 1.5, width: 3, height: 3))
            context.addPath(path)
            context.fillPath(using: .evenOdd)
            return
        }
        let half = stroke / 2
        let outline = CGMutablePath()
        outline.move(to: CGPoint(x: 8.5, y: half))
        outline.addLine(to: CGPoint(x: 17 - half, y: 6.25))
        outline.addArc(tangent1End: CGPoint(x: 17 - half, y: 17 - half), tangent2End: CGPoint(x: half, y: 17 - half), radius: 3)
        outline.addArc(tangent1End: CGPoint(x: half, y: 17 - half), tangent2End: CGPoint(x: half, y: 6.25), radius: 3)
        outline.addLine(to: CGPoint(x: half, y: 6.25))
        outline.closeSubpath()
        context.addPath(outline)
        context.strokePath()
        context.addEllipse(in: CGRect(x: window.x - 1.25, y: window.y - 1.25, width: 2.5, height: 2.5))
        context.fillPath()
    }

    /// The two bubbles: the back one 12 x 12.5 pt at the top trailing corner, the front one 9.75 x 10 pt at the
    /// bottom leading corner, each round but for its outer bottom corner, which is square (the tail), and the back one
    /// cut 1.75 pt clear of the front one.
    private static func drawBubbles(_ context: CGContext, filled: Bool) {
        let inset = filled ? 0 : stroke / 2
        let back = CGRect(x: 5, y: 0, width: 12, height: 12.5).insetBy(dx: inset, dy: inset)
        let front = CGRect(x: 0, y: 7, width: 9.75, height: 10).insetBy(dx: inset, dy: inset)
        let backRadius = back.width / 2
        let frontRadius = front.width / 2
        let backPath = roundedRect(back, topLeading: backRadius, topTrailing: backRadius, bottomLeading: backRadius, bottomTrailing: 0.5)
        let frontPath = roundedRect(front, topLeading: frontRadius, topTrailing: frontRadius, bottomLeading: 0.5, bottomTrailing: frontRadius)
        let clear = CGRect(x: 0, y: 7, width: 9.75, height: 10).insetBy(dx: -1.75, dy: -1.75)
        context.saveGState()
        let clip = CGMutablePath()
        clip.addRect(CGRect(x: -2, y: -2, width: 21, height: 21))
        clip.addPath(roundedRect(clear, topLeading: clear.width / 2, topTrailing: clear.width / 2, bottomLeading: 2.25, bottomTrailing: clear.width / 2))
        context.addPath(clip)
        context.clip(using: .evenOdd)
        context.addPath(backPath)
        if filled { context.fillPath() } else { context.strokePath() }
        context.restoreGState()
        context.addPath(frontPath)
        if filled { context.fillPath() } else { context.strokePath() }
    }

    /// The chevron: two strokes of 1.3 pt with round caps meeting at the bottom middle, the caps' outer edges on the
    /// ink box.
    private static func drawChevron(_ context: CGContext) {
        let half: CGFloat = 0.65
        context.setLineWidth(half * 2)
        context.addLines(between: [CGPoint(x: half, y: half), CGPoint(x: 3.25, y: 4 - half), CGPoint(x: 6.5 - half, y: half)])
        context.strokePath()
    }

    /// The Messages bubble (channel-header/001: 14 x 14 pt of ink): a circle 14 pt across whose bottom trailing sixth
    /// gives way to the tail, the trailing side running straight down from the circle's middle to a corner at the
    /// ink's bottom trailing point (rounded 0.75 pt), and the tail's lower edge leaving the circle 60 degrees below its
    /// centre, so a small notch shows where they meet. Outlined, the same shape is drawn on the stroke's centre, so
    /// the outline's outer edge is the filled shape's.
    private static func drawMessageBubble(_ context: CGContext, filled: Bool) {
        let inset = filled ? 0 : tabStroke / 2
        let centre = CGPoint(x: 7, y: 7)
        let edge = 14 - inset
        let path = CGMutablePath()
        path.move(to: CGPoint(x: edge, y: centre.y))
        path.addArc(center: centre, radius: 7 - inset, startAngle: 0, endAngle: .pi / 3, clockwise: true)
        path.addArc(tangent1End: CGPoint(x: edge, y: edge), tangent2End: CGPoint(x: edge, y: centre.y), radius: 0.75)
        path.closeSubpath()
        context.addPath(path)
        if filled {
            context.fillPath()
        } else {
            context.setLineWidth(tabStroke)
            context.strokePath()
        }
    }

    /// The stroke of the outlined Messages bubble and the push-pin.
    private static let tabStroke: CGFloat = 1.2

    /// The push-pin (channel-header/001: 13.5 x 13.5 pt of ink), drawn upright on its stroke's centre and turned 45
    /// degrees so the needle points to the bottom trailing corner: a head 6.7 pt across narrowing at 45 degrees to a
    /// 3.4 pt neck 1.65 pt down, the neck straight to 4.3 pt, then flaring to the 9.2 pt flange at 8.05 pt, and a
    /// needle from the flange's middle to 13.95 pt. Filled, the head, neck and flange are one filled shape; the needle
    /// is always a stroke.
    private static func drawPin(_ context: CGContext, filled: Bool) {
        let upright: [CGPoint] = [
            CGPoint(x: -3.35, y: 0), CGPoint(x: 3.35, y: 0), CGPoint(x: 1.7, y: 1.65), CGPoint(x: 1.7, y: 4.3), CGPoint(x: 4.6, y: 8.05),
            CGPoint(x: -4.6, y: 8.05), CGPoint(x: -1.7, y: 4.3), CGPoint(x: -1.7, y: 1.65),
        ]
        // Turned 45 degrees (the upright axis, y down, comes to point down and to the trailing side) and moved so the
        // stroke's outer edge sits inside the ink box: the turned shape's least x and y are -2.37 pt.
        let shift = 2.37 + tabStroke / 2 + 0.03
        let turn = CGAffineTransform(a: 0.7071, b: -0.7071, c: 0.7071, d: 0.7071, tx: shift, ty: shift)
        let body = CGMutablePath()
        body.addLines(between: upright, transform: turn)
        body.closeSubpath()
        let needle = CGMutablePath()
        needle.addLines(between: [CGPoint(x: 0, y: 8.05), CGPoint(x: 0, y: 13.95)], transform: turn)
        context.setLineWidth(tabStroke)
        context.addPath(body)
        if filled {
            context.drawPath(using: .fillStroke)
        } else {
            context.strokePath()
        }
        context.addPath(needle)
        context.strokePath()
    }

    /// A rectangle with its own radius at each corner, in a space whose y grows down.
    private static func roundedRect(_ rect: CGRect, topLeading: CGFloat, topTrailing: CGFloat, bottomLeading: CGFloat, bottomTrailing: CGFloat) -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: rect.minX + topLeading, y: rect.minY))
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.maxY), radius: topTrailing)
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX, y: rect.maxY), radius: bottomTrailing)
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX, y: rect.minY), radius: bottomLeading)
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.minY), radius: topLeading)
        path.closeSubpath()
        return path
    }
}
