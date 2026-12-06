package import AppKit
internal import FabricComponents

/// Shared typography, geometry and artwork for the Activity filter menu.
package enum ActivityFilterLook {
    /// Initial ceiling until the presenting window supplies its available space.
    package static let maximumHeight: CGFloat = 720
    /// Common text, picker and footer inset.
    package static let edge: CGFloat = 16
    /// Menu heading and row typography before text scaling.
    package static let headingSize: CGFloat = 15
    /// Source and section labels before text scaling.
    package static let captionSize: CGFloat = 13
    /// Minimum height of a selectable menu row.
    package static let rowHeight: CGFloat = 28
    /// Height of the sender menu.
    package static let sourceHeight: CGFloat = 36
    /// Height of the custom-view action.
    package static let footerHeight: CGFloat = 32
    /// Close target in the heading.
    package static let headerControl: CGFloat = 24
    /// Full-width divider separating the two groups.
    package static let rule: CGFloat = 1
    /// Point size of a leading notification-type symbol.
    package static let glyphSize: CGFloat = 16
    /// The panel's corner radius, squarer than other cards as Slack's menu is.
    package static let cornerRadius: CGFloat = 4
    /// The close button's square.
    package static let closeSide: CGFloat = 32
    /// The close glyph's square.
    package static let closeGlyph: CGFloat = 18
    /// The close button's distance from the panel's top and trailing edges.
    package static let closeInset: CGFloat = 8

    /// The line art and dot grid share one stroke weight in both appearances.
    package enum Glyph: CaseIterable {
        /// A reply bubble containing two short lines.
        case thread
        /// The outlined reaction face.
        case reaction
        /// The nine-dot application grid.
        case apps
        /// A clock with a bell in its lower trailing corner.
        case reminder
        /// A tilted eraser with two crumbs.
        case cleared

        /// Drawn once at logical size and tinted by the enclosing row.
        package var image: NSImage? { Self.images[self] }

        /// Templates are cached per shape for reuse while checkmarks and sender filters change.
        private static let images = Dictionary(uniqueKeysWithValues: allCases.map { ($0, makeImage($0)) })

        /// Creates one tintable, resolution-independent shape in top-left coordinates.
        private static func makeImage(_ glyph: Self) -> NSImage {
            let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
                guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
                ctx.setLineWidth(1.5)
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)
                switch glyph {
                case .thread:
                    SlackGlyph.messages.draw(in: ctx, rect: CGRect(x: 0.5, y: 0.5, width: 17, height: 17))
                    ctx.move(to: CGPoint(x: 5.8, y: 7))
                    ctx.addLine(to: CGPoint(x: 12, y: 7))
                    ctx.move(to: CGPoint(x: 5.8, y: 10.4))
                    ctx.addLine(to: CGPoint(x: 10.5, y: 10.4))
                    ctx.strokePath()
                case .reaction:
                    ctx.strokeEllipse(in: CGRect(x: 0.8, y: 0.8, width: 16.4, height: 16.4))
                    for x in [6.0, 12] { ctx.fillEllipse(in: CGRect(x: x - 1.25, y: 5.5, width: 2.5, height: 2.5)) }
                    ctx.move(to: CGPoint(x: 5.6, y: 10.5))
                    ctx.addQuadCurve(to: CGPoint(x: 12.4, y: 10.5), control: CGPoint(x: 9, y: 15.5))
                    ctx.strokePath()
                case .apps:
                    for x in [2.0, 7.5, 13] {
                        for y in [2.0, 7.5, 13] { ctx.fillEllipse(in: CGRect(x: x, y: y, width: 3, height: 3)) }
                    }
                case .reminder:
                    ctx.addArc(center: CGPoint(x: 9, y: 9), radius: 8, startAngle: .pi / 2, endAngle: 2 * .pi + 0.12, clockwise: false)
                    ctx.move(to: CGPoint(x: 9, y: 4.8))
                    ctx.addLine(to: CGPoint(x: 9, y: 9))
                    ctx.addLine(to: CGPoint(x: 13, y: 9))
                    ctx.strokePath()
                    ctx.move(to: CGPoint(x: 11.8, y: 16.3))
                    ctx.addLine(to: CGPoint(x: 12.5, y: 15))
                    ctx.addQuadCurve(to: CGPoint(x: 17, y: 15), control: CGPoint(x: 14.7, y: 7.4))
                    ctx.addLine(to: CGPoint(x: 17.8, y: 16.3))
                    ctx.closePath()
                    ctx.fillPath()
                    ctx.fillEllipse(in: CGRect(x: 13.6, y: 15.4, width: 2.4, height: 2.4))
                case .cleared:
                    ctx.move(to: CGPoint(x: 1.4, y: 10.6))
                    ctx.addLine(to: CGPoint(x: 10.1, y: 2))
                    ctx.addQuadCurve(to: CGPoint(x: 11.7, y: 2), control: CGPoint(x: 11, y: 1.2))
                    ctx.addLine(to: CGPoint(x: 16.2, y: 6.5))
                    ctx.addQuadCurve(to: CGPoint(x: 16.2, y: 8), control: CGPoint(x: 17, y: 7.2))
                    ctx.addLine(to: CGPoint(x: 8, y: 16))
                    ctx.addLine(to: CGPoint(x: 5.6, y: 16))
                    ctx.closePath()
                    ctx.move(to: CGPoint(x: 4.6, y: 8))
                    ctx.addLine(to: CGPoint(x: 10.6, y: 14))
                    ctx.move(to: CGPoint(x: 14.8, y: 13.5))
                    ctx.addLine(to: CGPoint(x: 16.8, y: 12.8))
                    ctx.move(to: CGPoint(x: 14.8, y: 16))
                    ctx.addLine(to: CGPoint(x: 16.8, y: 16))
                    ctx.strokePath()
                }
                return true
            }
            image.isTemplate = true
            return image
        }
    }

    /// Slack uses a lettered badge here. A portrait silhouette would only communicate "person".
    package static let vipGlyph = makeVIPGlyph()

    /// The lettering is kept upright in the template image’s native coordinate space.
    private static func makeVIPGlyph() -> NSImage {
        let image = NSImage(size: CGSize(width: 18, height: 18), flipped: false) { rect in
            NSColor.black.setStroke()
            let badge = NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 3, yRadius: 3)
            badge.lineWidth = 1.4
            badge.stroke()
            let word = NSAttributedString(string: "VIP", attributes: [.font: NSFont.boldSystemFont(ofSize: 7), .foregroundColor: NSColor.black])
            word.draw(at: CGPoint(x: (rect.width - word.size().width) / 2, y: (rect.height - word.size().height) / 2))
            return true
        }
        image.isTemplate = true
        return image
    }
}

extension ActivityFilterLook {
    /// The sender field has a stronger outline than an idle preferences control.
    package static func senderPicker(font: NSFont) -> PrefsSelectButton {
        let picker = PrefsSelectButton()
        picker.usesGrayscaleText = true
        picker.setColours(attributes: { appearance, _ in
            [.font: font, .foregroundColor: FabricColor.resolved(.bodyText, in: DesignAppearance(appearance)).color]
        }, colours: { appearance, focused in
            let palette = DesignAppearance(appearance)
            let link = FabricColor.resolved(.link, in: palette).color
            return SelectColours(fill: FabricColor.resolved(.cardBackground, in: palette).color,
                                 edge: focused ? link : FabricColor.resolved(.metaText, in: palette).color.withAlphaComponent(0.8),
                                 ink: FabricColor.resolved(.bodyText, in: palette).color, halo: link.withAlphaComponent(SlackFocus.haloOpacity))
        })
        return picker
    }
}

/// AppKit normally dims a disabled button title again after the palette resolves its accessible ink.
package final class ActivityCreateViewButton: FormButton {
    /// The common content-button cell draws the palette’s final disabled ink.
    package override class var cellClass: AnyClass? {
        get { ContentButtonCell.self }
        set {}
    }

    /// Keeps text rendering consistent with the neighbouring menu items.
    package override func draw(_ dirtyRect: NSRect) { ActivityFilterLabel.drawMenuText { super.draw(dirtyRect) } }
}
