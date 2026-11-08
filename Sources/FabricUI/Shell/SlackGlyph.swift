package import AppKit

/// The frame's glyphs that SF Symbols has no match for, drawn as vectors to Slack's measurements (DESIGN.md 2.8): the
/// title bar's sidebar toggle, the header's padlock and headphones, and the rail's Home and DMs. Each is a template
/// image exactly its ink's size, with no padding, so a view that centres it centres the ink, and it takes its
/// colour from the view's tint as a symbol does.
///
/// The numbers are points measured on Slack's 2x captures (shell/002, shell/063, channel-header/009 and /011),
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

    /// The ink's size.
    package var size: CGSize {
        switch self {
        case .sidebarToggle: CGSize(width: 17, height: 15)
        case .padlock: CGSize(width: 13, height: 15)
        case .headphones: CGSize(width: 17, height: 17.5)
        case .home, .homeFilled, .directMessages, .directMessagesFilled: CGSize(width: 17, height: 17)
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
