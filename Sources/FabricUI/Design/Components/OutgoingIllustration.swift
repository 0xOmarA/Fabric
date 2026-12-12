package import AppKit

/// Decorative artwork for the two outgoing message tabs, drawn at the window's backing scale.
nonisolated package enum OutgoingIllustration: Sendable {
    /// Sharpened pencil for Drafts.
    case pencil
    /// Folded paper plane for Sent.
    case plane

    /// The transparent margin leaves room for the shadow on both appearances.
    @MainActor package func view() -> NSImageView {
        let image = NSImage(size: CGSize(width: 156, height: 116), flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.translateBy(x: 25, y: 21)
            context.setShadow(offset: CGSize(width: 1, height: -7), blur: 18, color: SRGBValue.black(alpha: 0.32).color.cgColor)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            switch self {
            case .pencil: Self.pencil(in: context)
            case .plane: Self.plane(in: context)
            }
            context.endTransparencyLayer()
            return true
        }
        return NSImageView(image: image)
    }

    /// The wood and graphite share the same facet as the barrel.
    private static func pencil(in context: CGContext) {
        let tip = CGPoint(x: 1, y: 64)
        let edge = CGPoint(x: 21, y: 42)
        let outline = CGMutablePath()
        outline.move(to: tip)
        outline.addLine(to: edge)
        outline.addLine(to: CGPoint(x: 95, y: 3))
        outline.addCurve(to: CGPoint(x: 104, y: 20), control1: CGPoint(x: 101, y: 0), control2: CGPoint(x: 110, y: 17))
        outline.addLine(to: CGPoint(x: 30, y: 58))
        outline.closeSubpath()
        context.addPath(outline)
        context.clip()
        context.setFillColor(SRGBValue(hex: 0x93579F).color.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 108, height: 65))
        context.move(to: tip)
        context.addLine(to: edge)
        context.addCurve(to: CGPoint(x: 30, y: 59), control1: CGPoint(x: 28, y: 43), control2: CGPoint(x: 33, y: 51))
        context.setFillColor(SRGBValue(hex: 0xF0E3F5).color.cgColor)
        context.fillPath()
        context.move(to: tip)
        context.addLine(to: CGPoint(x: 108, y: 8))
        context.addLine(to: CGPoint(x: 108, y: 65))
        context.setFillColor(SRGBValue(hex: 0x56145E, alpha: 0.36).color.cgColor)
        context.fillPath()
        context.setFillColor(SRGBValue(hex: 0x57245F).color.cgColor)
        context.fillEllipse(in: CGRect(x: -5, y: 55, width: 18, height: 17))
    }

    /// The folds cross at the nose. Fill the base first to keep a fractional scale from splitting the seams.
    private static func plane(in context: CGContext) {
        let nose = CGPoint(x: 100, y: -1)
        let tail = CGPoint(x: 4, y: 28)
        let fold = CGPoint(x: 36, y: 42)
        let corner = CGPoint(x: 40, y: 72)
        let wing = CGPoint(x: 80, y: 65)
        func triangle(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ color: UInt32) {
            context.addLines(between: [a, b, c])
            context.setFillColor(SRGBValue(hex: color).color.cgColor)
            context.fillPath()
        }
        triangle(nose, corner, CGPoint(x: 61, y: 50), 0x57245F)
        triangle(nose, corner, fold, 0x93579F)
        triangle(nose, tail, fold, 0xF0E3F5)
        triangle(nose, CGPoint(x: 46, y: 48), wing, 0xD5ABE1)
    }
}
