package import AppKit

/// Whether a window is the key window; the field's veil, the selection and the tab underline follow it (2.9.9).
nonisolated package enum WindowKeyState: Sendable, Hashable, CaseIterable {
    /// The key window of the active application.
    case key
    /// Not key, or the application is inactive.
    case notKey
}

/// The reading direction the field mirrors its lifts in (3.0).
nonisolated package enum FieldDirection: Sendable, Hashable, CaseIterable {
    /// Left to right: the leading edge is on the left.
    case leftToRight
    /// Right to left: the lifts mirror.
    case rightToLeft
}

/// Everything the field's look depends on besides the theme and the window's size: the four triggers of 2.9.4 are a
/// size change, an appearance change, a `DisplayOptions` change and a key-state change.
nonisolated package struct FieldConditions: Sendable, Hashable {
    /// The appearance, Increase Contrast included.
    package var appearance: DesignAppearance
    /// Reduce Transparency.
    package var transparency: TransparencySetting
    /// The window's key state.
    package var keyState: WindowKeyState
    /// The reading direction.
    package var direction: FieldDirection

    /// Conditions for one appearance; standard transparency, key, left to right unless stated.
    package init(
        appearance: DesignAppearance, transparency: TransparencySetting = .standard, keyState: WindowKeyState = .key,
        direction: FieldDirection = .leftToRight
    ) {
        self.appearance = appearance
        self.transparency = transparency
        self.keyState = keyState
        self.direction = direction
    }

    /// Whether the field draws its flat form with no lifts: under Increase Contrast, and under Reduce Transparency in
    /// standard contrast too (2.6.2, 2.9.9).
    package var drawsFlatForm: Bool {
        appearance.isHighContrast || transparency == .reduced
    }

    /// The appearance whose base gradient the field draws: the increased-contrast value of the mode for the flat form.
    package var baseAppearance: DesignAppearance {
        drawsFlatForm ? appearance.highContrast : appearance
    }
}

/// The one evaluator of the field and the list wash (DESIGN.md 2.7.3, 2.9.4, 2.9.5), so the two always line up: it
/// draws the theme's base gradient, its lifts and the inactive veil with Core Graphics, and gives the colour of any
/// window point by the same formula for the wash and for the checks.
///
/// Window points are in a top-left space (y grows downward), the space 2.6.2 states centres in; positions and radii
/// scale from the 1440 x 900 pt reference with the window's size.
///
/// ```swift
/// let painter = FieldPainter(theme: .current, size: window.frame.size, conditions: FieldConditions(appearance: .dark))
/// painter.draw(in: context)                                   // the field, flipped context
/// let colour = painter.colour(at: CGPoint(x: 36, y: 400))     // what the rail's middle shows
/// ```
nonisolated package struct FieldPainter: Sendable {
    /// The reference size 2.6.2's centres and radii are stated at.
    package static let referenceSize = CGSize(width: 1440, height: 900)

    /// The theme drawn.
    package let theme: FabricTheme
    /// The window's size.
    package let size: CGSize
    /// The appearance, settings, key state and direction.
    package let conditions: FieldConditions

    /// A painter for one window state.
    package init(theme: FabricTheme, size: CGSize, conditions: FieldConditions) {
        self.theme = theme
        self.size = size
        self.conditions = conditions
    }

    /// The base gradient drawn, the veil already applied to its stops.
    package var base: ThemeGradient {
        let gradient = theme.field.base.value(in: conditions.baseAppearance)
        return ThemeGradient(
            angle: gradient.angle,
            stops: gradient.stops.map { ThemeGradientStop(colour: ThemeColour(value: veiled($0.colour.value)), location: $0.location) },
            conic: gradient.conic)
    }

    /// The lifts drawn, in order, each mirrored and scaled to the window, the veil applied to its colour; none for the
    /// flat form.
    package var lifts: [PlacedLift] {
        guard !conditions.drawsFlatForm else {
            return []
        }
        let scaleX = size.width / Self.referenceSize.width, scaleY = size.height / Self.referenceSize.height
        return theme.field.lifts.value(in: conditions.appearance).map { lift in
            let x = lift.centreX * scaleX
            return PlacedLift(
                centre: CGPoint(x: conditions.direction == .rightToLeft ? size.width - x : x, y: lift.centreY * scaleY),
                radii: CGSize(width: lift.radiusX * scaleX, height: lift.radiusY * scaleY), colour: veiled(lift.colour.value),
                stops: lift.stops)
        }
    }

    /// The field's colour at a window point, opaque: the base at the point with every lift laid over it.
    package func colour(at point: CGPoint) -> SRGBValue {
        var colour = baseColour(at: point)
        for lift in lifts {
            colour = lift.colour.withAlpha(lift.alpha(at: point)).over(colour)
        }
        return colour
    }

    /// The list pane's colour at a window point (2.7.3): `listWash` at the point's height in the pane, its colour and
    /// alpha interpolated between the stops, laid over the field's colour there; the opaque wash under Reduce
    /// Transparency.
    package func paneColour(at point: CGPoint, paneTop: CGFloat, paneHeight: CGFloat) -> SRGBValue {
        washColour(atFraction: paneHeight > 0 ? (point.y - paneTop) / paneHeight : 0).over(colour(at: point))
    }

    /// The wash itself at a fraction of the pane's height, with its alpha, before it meets the field.
    package func washColour(atFraction fraction: CGFloat) -> SRGBValue {
        switch wash {
        case .opaque(let colour): return colour.value
        case .stops(let stops): return Self.interpolate(stops.map { ($0.colour.value, $0.location) }, at: fraction)
        }
    }

    /// The wash drawn in these conditions: `listWashOpaque` under Reduce Transparency, else `listWash`'s value.
    package var wash: ThemeWash {
        if conditions.transparency == .reduced {
            return .opaque(ThemeColour(value: theme.colours.listWashOpaque.value(in: conditions.appearance)?.value ?? FabricColor.clear))
        }
        return theme.listWash.value(in: conditions.appearance)
    }

    /// Draws the field over `rect` (window points) into a context whose user space is the window's top-left space.
    @MainActor
    package func draw(in context: CGContext, rect: CGRect? = nil) {
        let bounds = CGRect(origin: .zero, size: size)
        context.saveGState()
        if let rect {
            context.clip(to: rect)
        }
        context.setFillColor(baseColour(at: CGPoint(x: bounds.midX, y: bounds.midY)).color.cgColor)
        context.fill(bounds)
        if base.conic == true {
            drawConic(in: context)
        } else {
            let line = gradientLine
            GradientDrawing.linear(base.stops.map { GradientStop($0.colour.value, at: $0.location) }, from: line.start, to: line.end, in: context)
        }
        for lift in lifts {
            lift.draw(in: context)
        }
        context.restoreGState()
    }

    /// Draws the list wash over `paneRect` (window points), clipped to `clip`, into the same top-left space; the field
    /// under it must already be drawn.
    @MainActor
    package func drawWash(in context: CGContext, paneRect: CGRect, clip: CGPath) {
        context.saveGState()
        context.addPath(clip)
        context.clip()
        switch wash {
        case .opaque(let colour):
            context.setFillColor(colour.value.color.cgColor)
            context.fill(paneRect)
        case .stops(let stops):
            GradientDrawing.linear(
                stops.map { GradientStop($0.colour.value, at: $0.location) }, from: CGPoint(x: paneRect.midX, y: paneRect.minY),
                to: CGPoint(x: paneRect.midX, y: paneRect.maxY), in: context)
        }
        context.restoreGState()
    }

    @MainActor private static var conicImages: [(gradient: ThemeGradient, destination: CGColorSpace?, image: CGImage)] = []

    /// The same conic texture as the Quartz painter, for Core Animation to position directly.
    @MainActor
    var baseTexture: CGImage? {
        guard base.conic == true else { return nil }
        return Self.conicImage(for: base, destination: CGColorSpace(name: CGColorSpace.sRGB))
    }

    @MainActor private static var liftImages: [(colour: SRGBValue, stops: [ThemeAlphaStop], image: CGImage)] = []

    /// The lift's colour and falloff stay fixed during a resize. Core Animation scales the cached circle to its ellipse.
    @MainActor
    static func liftTexture(for lift: PlacedLift) -> CGImage? {
        if let cached = liftImages.first(where: { $0.colour == lift.colour && $0.stops == lift.stops }) { return cached.image }
        let side = 512
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let bitmap = unsafe CGContext(data: nil, width: side, height: side, bitsPerComponent: 16, bytesPerRow: 0,
                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let radius = CGFloat(side) / 2
        GradientDrawing.radial(lift.stops.map { GradientStop(lift.colour.withAlpha($0.alpha), at: $0.location) },
                               centre: CGPoint(x: radius, y: radius), radius: radius, in: bitmap)
        guard let image = bitmap.makeImage() else { return nil }
        if liftImages.count == 12 { liftImages.removeFirst() }
        liftImages.append((lift.colour, lift.stops, image))
        return image
    }

    /// A window-independent square of the conic gradient. Uniform scaling keeps angles fixed as the window resizes.
    @MainActor
    private static func conicImage(for gradient: ThemeGradient, destination: CGColorSpace?) -> CGImage? {
        if let cached = conicImages.first(where: { $0.gradient == gradient && $0.destination == destination }) {
            return cached.image
        }
        let resolution = 1_024
        func makeBitmap(in space: CGColorSpace) -> CGContext? {
            unsafe CGContext(
                data: nil, width: resolution, height: resolution, bitsPerComponent: 16, bytesPerRow: 0,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        }
        // Match the drawing surface up front so resizing doesn't repeatedly color-convert the texture.
        let matchingBitmap = destination.flatMap { $0.model == .rgb ? makeBitmap(in: $0) : nil }
        guard let bitmap = matchingBitmap ?? makeBitmap(in: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()) else { return nil }
        let side = CGFloat(resolution)
        bitmap.translateBy(x: side / 2, y: side / 2)
        bitmap.scaleBy(x: side, y: side)
        drawConicWedges(for: gradient, in: bitmap)
        guard let image = bitmap.makeImage() else { return nil }
        // Keep both the focused and unfocused palettes warm.
        if conicImages.count == 2 { conicImages.removeFirst() }
        conicImages.append((gradient, destination, image))
        return image
    }

    private static func drawConicWedges(for gradient: ThemeGradient, in context: CGContext) {
        let steps = 720
        // CSS turns clockwise from up in the field's top-left coordinates.
        let start = (gradient.angle - 90) * .pi / 180
        let stops = gradient.stops.map { ($0.colour.value, $0.location) }
        context.setShouldAntialias(false)
        for step in 0..<steps {
            let from = start + CGFloat(step) / CGFloat(steps) * 2 * .pi
            let to = start + CGFloat(step + 1) / CGFloat(steps) * 2 * .pi + 0.001
            context.move(to: .zero)
            context.addLine(to: CGPoint(x: cos(from), y: sin(from)))
            context.addLine(to: CGPoint(x: cos(to), y: sin(to)))
            context.closePath()
            context.setFillColor(interpolate(stops, at: (CGFloat(step) + 0.5) / CGFloat(steps)).color.cgColor)
            context.fillPath()
        }
    }

    @MainActor
    private func drawConic(in context: CGContext) {
        let side = max(size.width, size.height)
        guard side > 0 else { return }
        let mirror: CGFloat = conditions.direction == .rightToLeft ? -1 : 1
        let gradient = base
        context.saveGState()
        context.clip(to: CGRect(origin: .zero, size: size))
        context.translateBy(x: size.width / 2, y: size.height / 2)
        context.scaleBy(x: mirror, y: 1)
        if let image = Self.conicImage(for: gradient, destination: context.colorSpace) {
            context.draw(image, in: CGRect(x: -side / 2, y: -side / 2, width: side, height: side))
        } else {
            context.scaleBy(x: side, y: side)
            Self.drawConicWedges(for: gradient, in: context)
        }
        context.restoreGState()
    }

    /// The conic base's colour a fraction of a turn past its start.
    private func conicColour(atFraction fraction: CGFloat) -> SRGBValue {
        Self.interpolate(base.stops.map { ($0.colour.value, $0.location) }, at: fraction)
    }

    /// The base gradient's colour at a window point.
    package func baseColour(at point: CGPoint) -> SRGBValue {
        if base.conic == true {
            let x = conditions.direction == .rightToLeft ? size.width - point.x : point.x
            let degrees = atan2(x - size.width / 2, size.height / 2 - point.y) * 180 / .pi
            let turn = (degrees - base.angle).truncatingRemainder(dividingBy: 360)
            return conicColour(atFraction: (turn < 0 ? turn + 360 : turn) / 360)
        }
        let line = gradientLine
        let dx = line.end.x - line.start.x, dy = line.end.y - line.start.y
        let length = dx * dx + dy * dy
        let t = length > 0 ? ((point.x - line.start.x) * dx + (point.y - line.start.y) * dy) / length : 0
        return Self.interpolate(base.stops.map { ($0.colour.value, $0.location) }, at: t)
    }

    /// The gradient line of 2.6.2's convention: through the window's centre, at the angle (0° up, 90° to the trailing
    /// side, mirrored right to left), long enough that its end stops touch the far corners (the CSS rule).
    package var gradientLine: GradientLine {
        let degrees = conditions.direction == .rightToLeft ? 360 - base.angle : base.angle
        let radians = degrees * .pi / 180
        let direction = CGVector(dx: sin(radians), dy: -cos(radians))
        let half = (abs(size.width * sin(radians)) + abs(size.height * cos(radians))) / 2
        let centre = CGPoint(x: size.width / 2, y: size.height / 2)
        return GradientLine(
            start: CGPoint(x: centre.x - direction.dx * half, y: centre.y - direction.dy * half),
            end: CGPoint(x: centre.x + direction.dx * half, y: centre.y + direction.dy * half))
    }

    /// `colour` with the inactive veil applied when the window is not key: brightness, then saturation.
    private func veiled(_ colour: SRGBValue) -> SRGBValue {
        guard conditions.keyState == .notKey else {
            return colour
        }
        return Self.veil(colour, theme.field.veil)
    }

    /// The Filter Effects brightness and saturate matrices, in that order.
    package static func veil(_ colour: SRGBValue, _ veil: ThemeVeil) -> SRGBValue {
        let b = veil.brightness, s = veil.saturation
        let r = colour.red * b, g = colour.green * b, bl = colour.blue * b
        let red = (0.213 + 0.787 * s) * r + (0.715 - 0.715 * s) * g + (0.072 - 0.072 * s) * bl
        let green = (0.213 - 0.213 * s) * r + (0.715 + 0.285 * s) * g + (0.072 - 0.072 * s) * bl
        let blue = (0.213 - 0.213 * s) * r + (0.715 - 0.715 * s) * g + (0.072 + 0.928 * s) * bl
        let clamp: (CGFloat) -> CGFloat = { max(0, min(1, $0)) }
        return SRGBValue(red: clamp(red), green: clamp(green), blue: clamp(blue), alpha: colour.alpha)
    }

    /// Linear interpolation between stops (colour and alpha component-wise), clamped at both ends.
    static func interpolate(_ stops: [(SRGBValue, Double)], at fraction: CGFloat) -> SRGBValue {
        guard let first = stops.first, let last = stops.last else {
            return FabricColor.clear
        }
        if fraction <= first.1 {
            return first.0
        }
        if fraction >= last.1 {
            return last.0
        }
        for (lower, upper) in zip(stops, stops.dropFirst()) where fraction <= upper.1 {
            let span = upper.1 - lower.1
            return lower.0.mixed(toward: upper.0, by: span > 0 ? (fraction - lower.1) / span : 0)
        }
        return last.0
    }
}

/// The line a linear gradient runs along, in window points.
nonisolated package struct GradientLine: Sendable, Hashable {
    /// Where location 0 lies.
    package let start: CGPoint
    /// Where location 1 lies.
    package let end: CGPoint
}

/// A lift placed in a window: centre and radii in window points, its colour veiled where the window is not key.
nonisolated package struct PlacedLift: Sendable {
    /// The centre.
    package let centre: CGPoint
    /// The horizontal and vertical radii.
    package let radii: CGSize
    /// The opaque colour.
    package let colour: SRGBValue
    /// The alpha stops by fraction of the radii.
    package let stops: [ThemeAlphaStop]

    /// The lift's alpha at a window point.
    package func alpha(at point: CGPoint) -> CGFloat {
        guard radii.width > 0, radii.height > 0 else {
            return 0
        }
        let x = (point.x - centre.x) / radii.width, y = (point.y - centre.y) / radii.height
        let distance = (x * x + y * y).squareRoot()
        let alphas = stops.map { (SRGBValue(red: 0, green: 0, blue: 0, alpha: $0.alpha), $0.location) }
        return FieldPainter.interpolate(alphas, at: distance).alpha
    }

    /// Draws the lift as a radial gradient in a context scaled by the ratio of its radii, so the circle becomes the
    /// ellipse (2.7.3).
    @MainActor
    func draw(in context: CGContext) {
        guard radii.width > 0, radii.height > 0 else {
            return
        }
        context.saveGState()
        context.translateBy(x: centre.x, y: centre.y)
        context.scaleBy(x: 1, y: radii.height / radii.width)
        GradientDrawing.radial(stops.map { GradientStop(colour.withAlpha($0.alpha), at: $0.location) }, centre: .zero, radius: radii.width, in: context)
        context.restoreGState()
    }
}
