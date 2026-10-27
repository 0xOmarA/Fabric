package import FabricJSON
internal import Foundation

/// A colour in the sRGB space with straight (not premultiplied) alpha: every colour a sidecar records, every pixel
/// the contrast sampler reads and every role value the colour audit compares against (DESIGN.md 5.4 steps 5 and 6).
///
/// Renders are converted to sRGB before anything is read from them, because the raw cached bitmap is in the
/// display's space (`systemBlue` reads as (62, 143, 247) there instead of its sRGB value), so one space serves the
/// pixels, the sidecars and the tokens alike.
package struct SRGBColour: Sendable, Hashable {
    /// Red, 0 to 1.
    package let red: Double
    /// Green, 0 to 1.
    package let green: Double
    /// Blue, 0 to 1.
    package let blue: Double
    /// Opacity, 0 to 1.
    package let alpha: Double

    /// A colour from components between 0 and 1; values outside are clamped, as a display would, and channels are
    /// kept at 8 bits and alpha at hundredths, the precision of PNG pixels and sidecars, so a colour read back from a
    /// sidecar equals the one written.
    package init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = Self.eightBit(Self.clamped(red))
        self.green = Self.eightBit(Self.clamped(green))
        self.blue = Self.eightBit(Self.clamped(blue))
        self.alpha = DesignJSON.hundredths(Self.clamped(alpha))
    }

    /// An opaque colour from 8-bit channels, as `#RRGGBB` writes them.
    package init(red8: UInt8, green8: UInt8, blue8: UInt8, alpha8: UInt8 = 255) {
        self.init(red: Double(red8) / 255, green: Double(green8) / 255, blue: Double(blue8) / 255, alpha: Double(alpha8) / 255)
    }

    /// The colour of a `#RRGGBB` hex string, or `nil` when `hex` is not one.
    package init?(hex: String, alpha: Double = 1) {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard digits.utf8.count == 6, let value = UInt32(digits, radix: 16) else {
            return nil
        }
        self.init(
            red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255, alpha: alpha)
    }

    /// `#RRGGBB` of the colour's channels, rounded to 8 bits; alpha is not part of it.
    package var hex: String {
        "#" + [red, green, blue].map { component in
            let byte = Int((component * 255).rounded())
            let text = String(byte, radix: 16, uppercase: true)
            return text.utf8.count == 1 ? "0" + text : text
        }.joined()
    }

    /// The colour seen when it is drawn over the opaque `background` with source-over blending.
    package func composited(over background: SRGBColour) -> SRGBColour {
        let a = alpha
        return SRGBColour(
            red: red * a + background.red * (1 - a), green: green * a + background.green * (1 - a),
            blue: blue * a + background.blue * (1 - a), alpha: 1)
    }

    /// The WCAG 2 relative luminance of the colour's opaque channels.
    package var relativeLuminance: Double {
        0.2126 * Self.linear(red) + 0.7152 * Self.linear(green) + 0.0722 * Self.linear(blue)
    }

    /// The WCAG 2 contrast ratio between this colour and `other`, both taken as opaque: 1 for equal luminance, 21
    /// for black on white.
    package func contrastRatio(against other: SRGBColour) -> Double {
        let lighter = Swift.max(relativeLuminance, other.relativeLuminance)
        let darker = Swift.min(relativeLuminance, other.relativeLuminance)
        return (lighter + 0.05) / (darker + 0.05)
    }

    /// The colour in CIE L*a*b* (D65), the space `deltaE(to:)` measures in.
    package var lab: LabColour {
        let r = Self.linear(red)
        let g = Self.linear(green)
        let b = Self.linear(blue)
        let x = (0.4124564 * r + 0.3575761 * g + 0.1804375 * b) / 0.95047
        let y = 0.2126729 * r + 0.7151522 * g + 0.0721750 * b
        let z = (0.0193339 * r + 0.1191920 * g + 0.9503041 * b) / 1.08883
        let fx = Self.labCurve(x)
        let fy = Self.labCurve(y)
        let fz = Self.labCurve(z)
        return LabColour(lightness: 116 * fy - 16, a: 500 * (fx - fy), b: 200 * (fy - fz))
    }

    /// The CIEDE2000 colour difference between this colour and `other`, opaque channels only: 1 is about the smallest
    /// difference a person sees side by side, the tolerance of `ColourAudit` (DESIGN.md 5.5).
    package func deltaE(to other: SRGBColour) -> Double {
        LabColour.ciede2000(lab, other.lab)
    }

    /// A component in 0...1 rounded to the nearest of the 256 values of an 8-bit channel.
    private static func eightBit(_ component: Double) -> Double {
        (component * 255).rounded() / 255
    }

    /// A component clamped to 0...1; NaN becomes 0.
    private static func clamped(_ value: Double) -> Double {
        value.isNaN ? 0 : Swift.min(1, Swift.max(0, value))
    }

    /// The sRGB transfer function undone.
    private static func linear(_ component: Double) -> Double {
        component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
    }

    /// The CIE L*a*b* companding curve.
    private static func labCurve(_ value: Double) -> Double {
        value > 216.0 / 24389.0 ? cbrt(value) : (24389.0 / 27.0 * value + 16) / 116
    }
}

/// A colour in CIE L*a*b* under D65.
package struct LabColour: Sendable, Hashable {
    /// L*, 0 (black) to 100 (white).
    package let lightness: Double
    /// a*, green to red.
    package let a: Double
    /// b*, blue to yellow.
    package let b: Double

    /// A colour from its three coordinates.
    package init(lightness: Double, a: Double, b: Double) {
        self.lightness = lightness
        self.a = a
        self.b = b
    }

    /// The CIEDE2000 difference of two colours (Sharma, Wu and Dalal's formulation, weights 1).
    package static func ciede2000(_ first: LabColour, _ second: LabColour) -> Double {
        let c1 = (first.a * first.a + first.b * first.b).squareRoot()
        let c2 = (second.a * second.a + second.b * second.b).squareRoot()
        let meanC = (c1 + c2) / 2
        let g = 0.5 * (1 - (pow(meanC, 7) / (pow(meanC, 7) + pow(25, 7))).squareRoot())
        let a1 = (1 + g) * first.a
        let a2 = (1 + g) * second.a
        let c1p = (a1 * a1 + first.b * first.b).squareRoot()
        let c2p = (a2 * a2 + second.b * second.b).squareRoot()
        let h1p = hueDegrees(b: first.b, a: a1)
        let h2p = hueDegrees(b: second.b, a: a2)
        let deltaL = second.lightness - first.lightness
        let deltaC = c2p - c1p
        let deltaHue: Double
        if c1p * c2p == 0 {
            deltaHue = 0
        } else if abs(h2p - h1p) <= 180 {
            deltaHue = h2p - h1p
        } else if h2p - h1p > 180 {
            deltaHue = h2p - h1p - 360
        } else {
            deltaHue = h2p - h1p + 360
        }
        let deltaH = 2 * (c1p * c2p).squareRoot() * sin(radians(deltaHue / 2))
        let meanL = (first.lightness + second.lightness) / 2
        let meanCp = (c1p + c2p) / 2
        let meanH: Double
        if c1p * c2p == 0 {
            meanH = h1p + h2p
        } else if abs(h1p - h2p) <= 180 {
            meanH = (h1p + h2p) / 2
        } else if h1p + h2p < 360 {
            meanH = (h1p + h2p + 360) / 2
        } else {
            meanH = (h1p + h2p - 360) / 2
        }
        let t = 1 - 0.17 * cos(radians(meanH - 30)) + 0.24 * cos(radians(2 * meanH)) + 0.32 * cos(radians(3 * meanH + 6))
            - 0.20 * cos(radians(4 * meanH - 63))
        let deltaTheta = 30 * exp(-pow((meanH - 275) / 25, 2))
        let rc = 2 * (pow(meanCp, 7) / (pow(meanCp, 7) + pow(25, 7))).squareRoot()
        let sl = 1 + (0.015 * pow(meanL - 50, 2)) / (20 + pow(meanL - 50, 2)).squareRoot()
        let sc = 1 + 0.045 * meanCp
        let sh = 1 + 0.015 * meanCp * t
        let rt = -sin(radians(2 * deltaTheta)) * rc
        let lightnessTerm = deltaL / sl
        let chromaTerm = deltaC / sc
        let hueTerm = deltaH / sh
        return (lightnessTerm * lightnessTerm + chromaTerm * chromaTerm + hueTerm * hueTerm + rt * chromaTerm * hueTerm).squareRoot()
    }

    /// The hue angle of (a, b) in degrees, 0 to 360.
    private static func hueDegrees(b: Double, a: Double) -> Double {
        guard a != 0 || b != 0 else {
            return 0
        }
        let degrees = atan2(b, a) * 180 / Double.pi
        return degrees < 0 ? degrees + 360 : degrees
    }

    /// Degrees as radians.
    private static func radians(_ degrees: Double) -> Double {
        degrees * Double.pi / 180
    }
}

/// Colours in JSON: `{"srgb":"#RRGGBB","alpha":…}`, readable by the critic and exact to 8 bits.
extension SRGBColour: JSONCodable {
    /// Reads a colour.
    package init(json: JSONView) throws(JSONDecodingError) {
        let text = try json.decode(String.self, at: "srgb")
        let alpha = try DesignJSON.decimal(at: "alpha", of: json)
        guard let colour = SRGBColour(hex: text, alpha: alpha) else {
            throw JSONDecodingError(path: [.key("srgb")], failure: .constraint(JSONConstraintViolation(rule: "design.srgb")))
        }
        self = colour
    }

    /// Writes the colour.
    package func jsonValue() -> JSONValue {
        ["srgb": .string(hex), "alpha": DesignJSON.decimal(alpha)]
    }
}
