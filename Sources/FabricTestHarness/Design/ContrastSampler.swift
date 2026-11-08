/// DESIGN.md 5.5 `ContrastSampler`: for each text run of a render, its sidecar colour against the background sampled
/// from the render's pixels around the run (the median of the run frame's border pixels), 4.5:1 for small text and
/// 3:1 for large text and meaningful glyphs, with only D24's exemptions.
///
/// The sampler measures what is drawn, not what a token says: a colour resolved in the wrong appearance (the
/// dark-mode text bug, where text keeps the light appearance's black after the window turns dark) passes every token
/// test and still draws dark on dark, and only the pixels show it.
package enum ContrastSampler {
    /// The contrast a small text run needs.
    package static let smallTextRatio = 4.5
    /// The contrast large text and meaningful glyphs need.
    package static let largeTextRatio = 3.0

    /// The findings of `sidecar` over `pixels`, the render's sRGB pixels, with D24's exemptions in standard contrast.
    package static func findings(in sidecar: RenderSidecar, pixels: RenderPixels, exemptions: [ContrastExemption] = ContrastExemption.d24) -> [DesignFinding]
    {
        var findings: [DesignFinding] = []
        let variant = AppearanceVariant(appearance: sidecar.render.appearance, contrast: sidecar.render.contrast)
        for view in sidecar.views where view.visibility == .shown && view.alpha > 0 {
            for run in view.textRuns where !run.text.allSatisfy(\.isWhitespace) {
                guard let background = background(around: run.frame, in: pixels) else {
                    continue
                }
                guard let ink = run.ink.declared ?? Self.ink(in: run.frame, against: background, in: pixels) else {
                    continue
                }
                let foreground = ink.composited(over: background)
                let ratio = foreground.contrastRatio(against: background)
                let required = run.isLarge ? largeTextRatio : smallTextRatio
                guard ratio < required, !exemptions.contains(where: { $0.exempts(foreground: foreground, background: background, in: variant) }) else {
                    continue
                }
                findings.append(
                    DesignFinding(
                        audit: .contrast, render: sidecar.render, view: view.id,
                        problem: .lowContrast(text: run.text, ratio: ratio, required: required, foreground: foreground, background: background)))
            }
            for symbol in view.symbols {
                guard let tint = symbol.colour, let background = background(around: symbol.frame, in: pixels) else {
                    continue
                }
                let foreground = tint.composited(over: background)
                let ratio = foreground.contrastRatio(against: background)
                guard ratio < largeTextRatio, !exemptions.contains(where: { $0.exempts(foreground: foreground, background: background, in: variant) }) else {
                    continue
                }
                findings.append(
                    DesignFinding(
                        audit: .contrast, render: sidecar.render, view: view.id,
                        problem: .lowContrast(text: symbol.name, ratio: ratio, required: largeTextRatio, foreground: foreground, background: background)))
            }
        }
        return findings
    }

    /// The median, by luminance, of the pixels on the border of `frame`, or `nil` when the frame lies outside the
    /// render or covers no pixel.
    package static func background(around frame: DesignRect, in pixels: RenderPixels) -> SRGBColour? {
        let scale = Double(pixels.scale)
        let left = pixelIndex(frame.x * scale, rounding: .down)
        let top = pixelIndex(frame.y * scale, rounding: .down)
        let right = pixelIndex(frame.maxX * scale, rounding: .up) &- 1
        let bottom = pixelIndex(frame.maxY * scale, rounding: .up) &- 1
        var samples: [SRGBColour] = []
        if right >= left, bottom >= top {
            for x in left...right {
                samples += [pixels.colour(x: x, y: top), pixels.colour(x: x, y: bottom)].compactMap(\.self)
            }
            if bottom &- top > 1 {
                for y in (top &+ 1)...(bottom &- 1) {
                    samples += [pixels.colour(x: left, y: y), pixels.colour(x: right, y: y)].compactMap(\.self)
                }
            }
        }
        guard !samples.isEmpty else {
            return nil
        }
        let sorted = samples.sorted { $0.relativeLuminance < $1.relativeLuminance }
        return sorted[sorted.count / 2]
    }

    /// The ink of text drawn in the context's colour: the pixel inside `frame` whose luminance lies farthest from
    /// `background`'s (a glyph's solid stem), or `nil` when the frame covers no pixel.
    package static func ink(in frame: DesignRect, against background: SRGBColour, in pixels: RenderPixels) -> SRGBColour? {
        let scale = Double(pixels.scale)
        let left = pixelIndex(frame.x * scale, rounding: .down)
        let top = pixelIndex(frame.y * scale, rounding: .down)
        let right = pixelIndex(frame.maxX * scale, rounding: .up)
        let bottom = pixelIndex(frame.maxY * scale, rounding: .up)
        guard right > left, bottom > top else {
            return nil
        }
        let base = background.relativeLuminance
        var best: SRGBColour?
        var distance = -1.0
        for y in top..<bottom {
            for x in left..<right {
                guard let pixel = pixels.colour(x: x, y: y) else {
                    continue
                }
                let difference = abs(pixel.relativeLuminance - base)
                if difference > distance {
                    distance = difference
                    best = pixel
                }
            }
        }
        return best
    }

    /// `value` rounded as `rule` says and held within a range no render reaches, so a stray frame never traps.
    private static func pixelIndex(_ value: Double, rounding rule: FloatingPointRoundingRule) -> Int {
        let bounded = Swift.min(1_000_000, Swift.max(-1_000_000, value.isFinite ? value.rounded(rule) : 0))
        return Int(bounded)
    }
}

/// A render's pixels in sRGB: 8-bit RGBA rows, top row first, straight alpha, at `scale` pixels per point (the
/// test side decodes the PNG it wrote into this form, so the sampler reads exactly the file the critic sees).
package struct RenderPixels: Sendable, Equatable {
    /// Width in pixels.
    package let width: Int
    /// Height in pixels.
    package let height: Int
    /// Pixels per point.
    package let scale: Int
    /// `width × height × 4` bytes, RGBA.
    package let bytes: [UInt8]

    /// Pixels from their parts; `nil` when `bytes` does not hold `width × height` RGBA pixels.
    package init?(width: Int, height: Int, scale: Int, bytes: [UInt8]) {
        let (pixels, overflow) = width.multipliedReportingOverflow(by: height)
        let (count, overflowBytes) = pixels.multipliedReportingOverflow(by: 4)
        guard width > 0, height > 0, scale > 0, !overflow, !overflowBytes, bytes.count == count else {
            return nil
        }
        self.width = width
        self.height = height
        self.scale = scale
        self.bytes = bytes
    }

    /// The pixel at column `x` and row `y` (from the top), or `nil` outside the render.
    package func colour(x: Int, y: Int) -> SRGBColour? {
        guard x >= 0, y >= 0, x < width, y < height else {
            return nil
        }
        let offset = (y &* width &+ x) &* 4
        return SRGBColour(red8: bytes[offset], green8: bytes[offset &+ 1], blue8: bytes[offset &+ 2], alpha8: bytes[offset &+ 3])
    }
}

/// A text-and-background pair the contrast rules exempt (D24: in standard contrast, white on the sent and plain
/// bubble gradients and on `pollTint`, the colours Messages uses although white text is below 4.5:1 there).
package struct ContrastExemption: Sendable, Equatable {
    /// The pair's name in DESIGN.md 2.6.
    package let name: String
    /// The text colour.
    package let foreground: SRGBColour
    /// The background's span per appearance: one colour, or the two stops of a gradient whose every blend counts.
    package let backgrounds: [AppearanceVariant: [SRGBColour]]

    /// An exemption from its parts.
    package init(name: String, foreground: SRGBColour, backgrounds: [AppearanceVariant: [SRGBColour]]) {
        self.name = name
        self.foreground = foreground
        self.backgrounds = backgrounds
    }

    /// Whether the pair drawn in `variant` is this exemption: the text within ΔE 2 of its colour and the background
    /// within ΔE 3 of the span (rendered gradients dither and blend, so the span is compared at 32 steps).
    package func exempts(foreground drawn: SRGBColour, background: SRGBColour, in variant: AppearanceVariant) -> Bool {
        guard drawn.deltaE(to: foreground) <= 2, let stops = backgrounds[variant], let first = stops.first else {
            return false
        }
        let last = stops.last ?? first
        return (0...32).contains { step in
            let t = Double(step) / 32
            let blend = SRGBColour(
                red: first.red + (last.red - first.red) * t, green: first.green + (last.green - first.green) * t,
                blue: first.blue + (last.blue - first.blue) * t)
            return blend.deltaE(to: background) <= 3
        }
    }

    /// D24's list, with the stop values of DESIGN.md 2.6 (standard contrast only: Increase Contrast exempts nothing).
    package static let d24: [ContrastExemption] = [
        ContrastExemption(
            name: "white on bubbleSentTop and bubbleSentBottom", foreground: white,
            backgrounds: [standardLight: [stop(0x5A, 0xC8, 0xFA), stop(0x00, 0x88, 0xFF)], standardDark: [stop(0x40, 0x9C, 0xFF), stop(0x00, 0x91, 0xFF)]]),
        ContrastExemption(
            name: "white on bubblePlainTop and bubblePlainBottom", foreground: white,
            backgrounds: [standardLight: [stop(0x53, 0xE6, 0x78), stop(0x34, 0xC7, 0x59)], standardDark: [stop(0x30, 0xDB, 0x5B), stop(0x34, 0xC7, 0x59)]]),
        ContrastExemption(
            name: "white on pollTint", foreground: white,
            backgrounds: [standardLight: [stop(0xFF, 0x95, 0x00)], standardDark: [stop(0xFF, 0x9F, 0x0A), stop(0xF8, 0xAF, 0x4A)]]),
    ]

    /// White, the exempt pairs' text.
    static let white = SRGBColour(red: 1, green: 1, blue: 1)
    /// Light appearance in standard contrast.
    static let standardLight = AppearanceVariant(appearance: .light, contrast: .standard)
    /// Dark appearance in standard contrast.
    static let standardDark = AppearanceVariant(appearance: .dark, contrast: .standard)

    /// An opaque stop from 8-bit channels.
    static func stop(_ red: UInt8, _ green: UInt8, _ blue: UInt8) -> SRGBColour {
        SRGBColour(red8: red, green8: green, blue8: blue)
    }
}
