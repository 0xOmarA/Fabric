internal import AppKit
internal import FabricComponents

/// The controls keep their native hit areas while their artwork moves inside them.
@MainActor
enum ComposerToolMotion {
    static let tooltipDelay: TimeInterval = 0.5
    static var curve: CAMediaTimingFunction { CAMediaTimingFunction(controlPoints: 0.36, 0.19, 0.29, 1) }
    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    static func rotateAdd(_ button: IconButton, open: Bool) {
        guard !reduced, let layer = button.layer else { return }
        // The resting images already contain the final angle. Rotate the difference back to zero.
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.fromValue = (open ? -1 : 1) * Double.pi * 0.75
        turn.toValue = 0
        turn.duration = 0.32
        turn.timingFunction = CAMediaTimingFunction(controlPoints: 0.34, 1.56, 0.64, 1)
        layer.add(turn, forKey: "composer.add")
    }

    enum Mark { case list, snippet, send }

    static func icon(_ mark: Mark) -> NSImage {
        let image = NSImage(size: CGSize(width: 20, height: 20), flipped: true) { _ in
            let path = NSBezierPath()
            path.lineWidth = 1.4
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            func move(_ x: CGFloat, _ y: CGFloat) { path.move(to: CGPoint(x: x, y: y)) }
            func line(_ x: CGFloat, _ y: CGFloat) { path.line(to: CGPoint(x: x, y: y)) }
            switch mark {
            case .list:
                path.appendRoundedRect(CGRect(x: 2, y: 2, width: 16, height: 16), xRadius: 3, yRadius: 3)
                for y: CGFloat in [7, 13] {
                    move(5, y); line(6, y + 1); line(8, y - 1)
                    move(10, y); line(15, y)
                }
            case .snippet:
                move(2, 10); line(2, 3); line(8, 3); line(8, 4)
                move(5, 3); line(5, 10); move(4, 10); line(6, 10)
                move(11, 4); line(16, 4); line(18, 6); line(18, 15)
                line(16, 17); line(5, 17); line(3, 15); line(3, 13)
            case .send:
                move(10, 15); line(10, 5); move(6, 9); line(10, 5); line(14, 9)
            }
            path.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }

    /// The video and audio actions share a folded sheet with the capture glyph at lower left.
    static func clipIcon(video: Bool) -> NSImage {
        let image = NSImage(size: CGSize(width: 20, height: 20), flipped: true) { _ in
            let path = NSBezierPath()
            path.lineWidth = 1.4
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            func line(_ x: CGFloat, _ y: CGFloat) { path.line(to: CGPoint(x: x, y: y)) }
            path.move(to: CGPoint(x: 3, y: video ? 8 : 7))
            line(3, 5)
            path.curve(to: CGPoint(x: 6, y: 2), controlPoint1: CGPoint(x: 3, y: 3), controlPoint2: CGPoint(x: 4, y: 2))
            line(12, 2); line(17, 7); line(17, 16)
            path.curve(to: CGPoint(x: 15, y: 18), controlPoint1: CGPoint(x: 17, y: 17), controlPoint2: CGPoint(x: 16, y: 18))
            path.move(to: CGPoint(x: 12, y: 4))
            line(12, 7); line(14, 7)
            if video {
                path.appendRoundedRect(CGRect(x: 3, y: 11, width: 6, height: 6), xRadius: 1.5, yRadius: 1.5)
                path.move(to: CGPoint(x: 9, y: 13))
                line(12, 11); line(12, 17); line(9, 15)
            } else {
                path.appendRoundedRect(CGRect(x: 6, y: 8, width: 3.5, height: 6), xRadius: 1.75, yRadius: 1.75)
                path.move(to: CGPoint(x: 3, y: 12))
                path.curve(to: CGPoint(x: 12.5, y: 12), controlPoint1: CGPoint(x: 3, y: 18), controlPoint2: CGPoint(x: 12.5, y: 18))
                path.move(to: CGPoint(x: 7.75, y: 17))
                line(7.75, 18.5)
            }
            path.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }

    static func formatting(width: CGFloat, rtl: Bool) -> NSImage {
        let glyph = SlackComposerGlyph.formatting.image()
        let image = NSImage(size: CGSize(width: width, height: 18), flipped: false) { _ in
            glyph.draw(at: CGPoint(x: rtl ? width - 25 : 7, y: 0), from: .zero, operation: .sourceOver, fraction: 1)
            return true
        }
        image.isTemplate = true
        return image
    }

    static func chevron(right: Bool) -> NSImage {
        let image = NSImage(size: CGSize(width: 12, height: 12), flipped: true) { _ in
            let path = NSBezierPath()
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.lineWidth = 1.35
            path.move(to: CGPoint(x: right ? 4.5 : 7.5, y: 3))
            path.line(to: CGPoint(x: right ? 7.5 : 4.5, y: 6))
            path.line(to: CGPoint(x: right ? 4.5 : 7.5, y: 9))
            path.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }

    /// The Aa remains fixed while the caret emerges beside it.
    static func revealCaret(_ button: IconButton, visible: Bool, rtl: Bool) {
        guard let layer = button.layer else { return }
        let key = "composer.caret"
        let existing = layer.sublayers?.first { $0.name == key }
        guard visible || existing != nil else { return }
        let caret = existing ?? CALayer()
        if caret.superlayer == nil {
            caret.name = key
            caret.contentsScale = unsafe button.window?.backingScaleFactor ?? 2
            caret.bounds = CGRect(x: 0, y: 0, width: 12, height: 12)
            caret.opacity = 0
            if !reduced { caret.transform = CATransform3DMakeTranslation(rtl ? 20 : -20, 0, 0) }
            layer.addSublayer(caret)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        caret.position = CGPoint(x: rtl ? 8 : 36, y: 14)
        caret.backgroundColor = button.currentInk.cgColor
        let mask = CALayer()
        mask.frame = caret.bounds
        mask.contents = unsafe chevron(right: !rtl).cgImage(forProposedRect: nil, context: nil, hints: nil)
        caret.mask = mask
        let hidden = CATransform3DScale(CATransform3DMakeTranslation(rtl ? 20 : -20, 0, 0), 0.8, 0.8, 1)
        animate(caret, to: visible || reduced ? CATransform3DIdentity : hidden, opacity: visible ? 1 : 0, duration: 0.2)
        CATransaction.commit()
    }

    private static func animate(_ layer: CALayer, to transform: CATransform3D, opacity: Float, duration: Double) {
        let start = layer.presentation() ?? layer
        let movement = CABasicAnimation(keyPath: "transform")
        movement.fromValue = NSValue(caTransform3D: start.transform)
        movement.toValue = NSValue(caTransform3D: transform)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = start.opacity
        fade.toValue = opacity
        layer.transform = transform
        layer.opacity = opacity
        if !reduced {
            for animation in [movement, fade] {
                animation.timingFunction = curve
                animation.duration = duration
                layer.add(animation, forKey: animation.keyPath)
            }
        }
    }

    /// A tilted sticker and smile separate on hover, then fold back into the single outline.
    static func emoji(_ button: IconButton, raised: Bool) {
        guard let layer = button.layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for face in [false, true] {
            let name = face ? "composer.smile" : "composer.sticker"
            let part = layer.sublayers?.first { $0.name == name } ?? CALayer()
            if part.superlayer == nil {
                part.name = name
                part.bounds = CGRect(x: 0, y: 0, width: 18, height: 18)
                part.position = CGPoint(x: 14, y: 14)
                part.contentsScale = unsafe button.window?.backingScaleFactor ?? 2
                part.opacity = 0
                part.transform = face ? CATransform3DIdentity : CATransform3DMakeScale(0.8, 0.8, 1)
                layer.addSublayer(part)
            }
            let dark = button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let artwork = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
                if face {
                    (dark ? NSColor(red: 0.48, green: 0.32, blue: 0, alpha: 1) : .systemYellow).setFill()
                    NSBezierPath(ovalIn: CGRect(x: 1, y: 1, width: 16, height: 16)).fill()
                    SlackComposerGlyph.emoji.image().draw(in: CGRect(x: 0, y: 0, width: 18, height: 18))
                } else {
                    let card = NSBezierPath(roundedRect: CGRect(x: 2, y: 2, width: 14, height: 14), xRadius: 3, yRadius: 3)
                    (dark ? NSColor(red: 0.04, green: 0.32, blue: 0.49, alpha: 1) : .systemTeal).setFill()
                    card.fill()
                    (dark ? NSColor.lightGray : .darkGray).setStroke()
                    card.move(to: CGPoint(x: 10, y: 2))
                    card.line(to: CGPoint(x: 10, y: 6))
                    card.line(to: CGPoint(x: 16, y: 6))
                    card.move(to: CGPoint(x: 6, y: 10))
                    card.line(to: CGPoint(x: 12, y: 10))
                    card.lineWidth = 1.35
                    card.stroke()
                }
                return true
            }
            part.contents = unsafe artwork.cgImage(forProposedRect: nil, context: nil, hints: nil)
            let scale = raised ? 1.05 : face ? 1.0 : 0.8
            var transform = CATransform3DMakeScale(scale, scale, 1)
            if raised {
                transform = CATransform3DRotate(transform, (face ? -1 : 1) * .pi / 12, 0, 0, 1)
                transform = CATransform3DTranslate(transform, face ? -4 : 3, face ? 2 : -3, 0)
            }
            animate(part, to: transform, opacity: raised ? 1 : 0, duration: 0.16)
        }
        button.image = raised ? nil : SlackComposerGlyph.emoji.image()
    }
}
