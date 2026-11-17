package import AppKit

/// An sRGB colour with alpha, as numbers: resolved roles, theme stops, measurements and sampled pixels.
///
/// DESIGN.md 2.6 states every value in sRGB hex with an alpha, measures contrast as the WCAG ratio, compares colours
/// with CIEDE2000 and states the drift limits of 2.6.13 in OKLCH, so all four live here, next to the value they read.
nonisolated package struct SRGBValue: Sendable, Hashable {
    /// Red, 0 to 1.
    package let red: CGFloat
    /// Green, 0 to 1.
    package let green: CGFloat
    /// Blue, 0 to 1.
    package let blue: CGFloat
    /// Alpha, 0 to 1.
    package let alpha: CGFloat

    /// A colour from components.
    package init(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    /// A colour from `0xRRGGBB` at `alpha`, the way the spec writes "#4A154B 84%".
    package init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha)
    }

    /// White at `alpha` ("white 6%").
    package static func white(alpha: CGFloat) -> SRGBValue {
        SRGBValue(red: 1, green: 1, blue: 1, alpha: alpha)
    }

    /// Black at `alpha` ("black 35%").
    package static func black(alpha: CGFloat) -> SRGBValue {
        SRGBValue(red: 0, green: 0, blue: 0, alpha: alpha)
    }

    /// The sRGB colour space every gradient and bitmap of the design system draws in.
    package static var colourSpace: CGColorSpace {
        NSColorSpace.sRGB.cgColorSpace ?? CGColorSpaceCreateDeviceRGB()
    }

    /// The colour as an `NSColor` in the sRGB space.
    package var color: NSColor {
        NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }

    /// The same colour at another alpha.
    package func withAlpha(_ alpha: CGFloat) -> SRGBValue {
        SRGBValue(red: red, green: green, blue: blue, alpha: alpha)
    }

    /// This colour composited over an opaque `background` (source over).
    package func over(_ background: SRGBValue) -> SRGBValue {
        SRGBValue(
            red: red * alpha + background.red * (1 - alpha), green: green * alpha + background.green * (1 - alpha),
            blue: blue * alpha + background.blue * (1 - alpha), alpha: 1)
    }

    /// This colour mixed toward `other` by `fraction` (0 keeps it, 1 gives `other`), component-wise in sRGB, alpha
    /// included; the interpolation `FieldPainter` and CSS gradients use between stops.
    package func mixed(toward other: SRGBValue, by fraction: CGFloat) -> SRGBValue {
        SRGBValue(
            red: red + (other.red - red) * fraction, green: green + (other.green - green) * fraction,
            blue: blue + (other.blue - blue) * fraction, alpha: alpha + (other.alpha - alpha) * fraction)
    }

    /// The WCAG relative luminance of the colour's components (alpha ignored).
    package var relativeLuminance: CGFloat {
        0.2126 * Self.linear(red) + 0.7152 * Self.linear(green) + 0.0722 * Self.linear(blue)
    }

    /// The WCAG contrast ratio between two opaque colours.
    package func contrast(with other: SRGBValue) -> CGFloat {
        let lighter = max(relativeLuminance, other.relativeLuminance)
        let darker = min(relativeLuminance, other.relativeLuminance)
        return (lighter + 0.05) / (darker + 0.05)
    }

    /// The CIE76 difference (ΔE) between two opaque colours, through CIELAB with a D65 white; the "within ΔE 1" and
    /// "within ΔE 2" pixel checks of 2.7.3 and 2.9.11 use it.
    package func deltaE(to other: SRGBValue) -> CGFloat {
        let first = lab, second = other.lab
        let dl = first.lightness - second.lightness, da = first.a - second.a, db = first.b - second.b
        return (dl * dl + da * da + db * db).squareRoot()
    }

    /// The CIEDE2000 difference (ΔE00) between two opaque colours, the measure 2.6.11 and 2.6.13 state their limits in.
    package func deltaE2000(to other: SRGBValue) -> CGFloat {
        CIEDE2000.difference(lab, other.lab)
    }

    /// `0xRRGGBB` of the colour, rounded.
    package var hex: UInt32 {
        (Self.byte(red) << 16) | (Self.byte(green) << 8) | Self.byte(blue)
    }

    /// The colour in OKLCH (Ottosson's OKLab in polar form), the space of 2.6.13's drift limits.
    package var oklch: OKLCHValue {
        let r = Self.linear(red), g = Self.linear(green), b = Self.linear(blue)
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        let lightness = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s
        let a = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
        let bb = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
        let chroma = (a * a + bb * bb).squareRoot()
        var hue = atan2(bb, a) * 180 / .pi
        if hue < 0 {
            hue += 360
        }
        return OKLCHValue(lightness: lightness, chroma: chroma, hue: hue)
    }

    /// The colour of `oklch` at `alpha`, its components clamped into sRGB: the inverse of `oklch`, for a colour moved
    /// along OKLab lightness (a theme's nearest passing colour, DESIGN.md 2.7.6).
    package init(oklch: OKLCHValue, alpha: CGFloat = 1) {
        let radians = oklch.hue * .pi / 180
        let a = oklch.chroma * cos(radians), bb = oklch.chroma * sin(radians)
        let l = pow(oklch.lightness + 0.3963377774 * a + 0.2158037573 * bb, 3)
        let m = pow(oklch.lightness - 0.1055613458 * a - 0.0638541728 * bb, 3)
        let s = pow(oklch.lightness - 0.0894841775 * a - 1.2914855480 * bb, 3)
        let r = 4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s
        let g = -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s
        let b = -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
        self.init(red: Self.gamma(r), green: Self.gamma(g), blue: Self.gamma(b), alpha: alpha)
    }

    /// The sRGB transfer function, clamped to 0 to 1.
    private static func gamma(_ linear: CGFloat) -> CGFloat {
        let clamped = min(max(linear, 0), 1)
        return clamped <= 0.0031308 ? clamped * 12.92 : 1.055 * pow(clamped, 1 / 2.4) - 0.055
    }

    /// The colour in CIELAB, D65.
    fileprivate var lab: LabValue {
        let r = Self.linear(red), g = Self.linear(green), b = Self.linear(blue)
        let x = (0.4124 * r + 0.3576 * g + 0.1805 * b) / 0.95047
        let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
        let z = (0.0193 * r + 0.1192 * g + 0.9505 * b) / 1.08883
        let fx = Self.labCurve(x), fy = Self.labCurve(y), fz = Self.labCurve(z)
        return LabValue(lightness: 116 * fy - 16, a: 500 * (fx - fy), b: 200 * (fy - fz))
    }

    /// The sRGB transfer function, inverted.
    private static func linear(_ component: CGFloat) -> CGFloat {
        component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
    }

    /// The CIELAB companding curve.
    private static func labCurve(_ value: CGFloat) -> CGFloat {
        value > 0.008856 ? pow(value, 1.0 / 3.0) : 7.787 * value + 16.0 / 116.0
    }

    /// A component as a byte, rounded and clamped.
    private static func byte(_ component: CGFloat) -> UInt32 {
        UInt32(max(0, min(255, (component * 255).rounded())))
    }
}

/// A colour in OKLCH: lightness 0 to 1, chroma from 0, hue in degrees 0 to 360.
nonisolated package struct OKLCHValue: Sendable, Hashable {
    /// OKLab L.
    package let lightness: CGFloat
    /// The distance from the neutral axis.
    package let chroma: CGFloat
    /// The hue angle in degrees.
    package let hue: CGFloat

    /// Whether the hue lies in the band from `lower` to `upper` degrees, inclusive; a band whose lower end is above
    /// its upper end wraps through 360.
    package func hue(isWithin lower: CGFloat, _ upper: CGFloat) -> Bool {
        lower <= upper ? (hue >= lower && hue <= upper) : (hue >= lower || hue <= upper)
    }

    /// The shortest angle between this hue and `angle`, in degrees.
    package func hueDistance(to angle: CGFloat) -> CGFloat {
        let raw = abs(hue - angle).truncatingRemainder(dividingBy: 360)
        return min(raw, 360 - raw)
    }
}

/// A colour in CIELAB, for ΔE.
nonisolated private struct LabValue {
    /// L*.
    let lightness: CGFloat
    /// a*.
    let a: CGFloat
    /// b*.
    let b: CGFloat
}

/// The CIEDE2000 formula (Sharma, Wu and Dalal, 2005), with unit weights.
nonisolated private enum CIEDE2000 {
    /// ΔE00 between two CIELAB colours.
    static func difference(_ first: LabValue, _ second: LabValue) -> CGFloat {
        let c1 = (first.a * first.a + first.b * first.b).squareRoot()
        let c2 = (second.a * second.a + second.b * second.b).squareRoot()
        let meanC = (c1 + c2) / 2
        let g = 0.5 * (1 - (pow(meanC, 7) / (pow(meanC, 7) + pow(25, 7))).squareRoot())
        let a1 = (1 + g) * first.a, a2 = (1 + g) * second.a
        let cp1 = (a1 * a1 + first.b * first.b).squareRoot(), cp2 = (a2 * a2 + second.b * second.b).squareRoot()
        let hp1 = hueAngle(first.b, a1), hp2 = hueAngle(second.b, a2)
        let deltaL = second.lightness - first.lightness
        let deltaC = cp2 - cp1
        var deltaHue: CGFloat = 0
        if cp1 * cp2 != 0 {
            deltaHue = hp2 - hp1
            if deltaHue > 180 {
                deltaHue -= 360
            } else if deltaHue < -180 {
                deltaHue += 360
            }
        }
        let deltaH = 2 * (cp1 * cp2).squareRoot() * sin(radians(deltaHue / 2))
        let meanL = (first.lightness + second.lightness) / 2
        let meanCp = (cp1 + cp2) / 2
        var meanH = hp1 + hp2
        if cp1 * cp2 != 0 {
            if abs(hp1 - hp2) <= 180 {
                meanH = (hp1 + hp2) / 2
            } else if hp1 + hp2 < 360 {
                meanH = (hp1 + hp2 + 360) / 2
            } else {
                meanH = (hp1 + hp2 - 360) / 2
            }
        }
        let t = 1 - 0.17 * cos(radians(meanH - 30)) + 0.24 * cos(radians(2 * meanH)) + 0.32 * cos(radians(3 * meanH + 6))
            - 0.20 * cos(radians(4 * meanH - 63))
        let deltaTheta = 30 * exp(-pow((meanH - 275) / 25, 2))
        let rc = 2 * (pow(meanCp, 7) / (pow(meanCp, 7) + pow(25, 7))).squareRoot()
        let sl = 1 + (0.015 * pow(meanL - 50, 2)) / (20 + pow(meanL - 50, 2)).squareRoot()
        let sc = 1 + 0.045 * meanCp
        let sh = 1 + 0.015 * meanCp * t
        let rt = -sin(radians(2 * deltaTheta)) * rc
        let l = deltaL / sl, c = deltaC / sc, h = deltaH / sh
        return (l * l + c * c + h * h + rt * c * h).squareRoot()
    }

    /// The hue angle of (a, b) in degrees, 0 to 360.
    private static func hueAngle(_ b: CGFloat, _ a: CGFloat) -> CGFloat {
        if a == 0, b == 0 {
            return 0
        }
        let angle = atan2(b, a) * 180 / .pi
        return angle < 0 ? angle + 360 : angle
    }

    /// Degrees to radians.
    private static func radians(_ degrees: CGFloat) -> CGFloat {
        degrees * .pi / 180
    }
}
