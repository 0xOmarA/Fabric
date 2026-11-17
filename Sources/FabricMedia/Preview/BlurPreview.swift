package import CoreGraphics
internal import FabricJSON
package import FabricProtocol
internal import Foundation
internal import ImageIO

/// The blurred preview a picture message may carry in its own `info`, drawn in the picture's place before any byte of
/// the picture is fetched (owner's report of 2026-11-16; DESIGN C42).
///
/// The preview is a BlurHash: a few dozen characters of base 83 holding an average colour and up to 9 × 9 cosine
/// components (the format Wolt published; decoded here from its description, no code taken). Matrix has no stable
/// field for it: clients write it as `info["xyz.amorgan.blurhash"]` (MSC2448's unstable name, which Element, FluffyChat
/// and others send) or as `info["blurhash"]` (the name MSC2448 proposes), and both are read. Anything malformed (a
/// character outside the alphabet, a length that disagrees with its component count) gives no preview, and the decode
/// is bounded: at most 9 × 9 components into a picture of at most 32 × 32 pixels, whatever the string says.
///
/// ```swift
/// if let preview = BlurPreview(info: media.info) { tile.show(preview.image(aspect: 4.0 / 3)) }
/// ```
package struct BlurPreview: Sendable, Hashable {
    /// The `info` fields read, in order.
    package static let fields = ["xyz.amorgan.blurhash", "blurhash"]
    /// The longest side of a decoded preview, in pixels; the layer scales it up smoothly, which is the blur.
    package static let side = 32

    /// The components across and down.
    let columns: Int
    /// The components down.
    let rows: Int
    /// The linear RGB of each component, row by row, the average colour first.
    let colours: [LinearColour]

    /// The preview `info` carries, or nil when it carries none that decodes.
    package init?(info: MediaInfo?) {
        guard let info else {
            return nil
        }
        for field in Self.fields {
            if case .string(let text)? = info.extensions[JSONKey(field)], let preview = BlurPreview(hash: text) {
                self = preview
                return
            }
        }
        return nil
    }

    /// The preview of `hash`, or nil when it is malformed.
    package init?(hash: String) {
        let digits = Array(hash.utf8)
        guard digits.count >= 6, digits.count <= 4 + 2 * 81, let sizeFlag = Self.decode(digits[0..<1]) else {
            return nil
        }
        let columns = sizeFlag % 9 + 1
        let rows = sizeFlag / 9 + 1
        guard digits.count == 4 + 2 * columns * rows, let quantisedMaximum = Self.decode(digits[1..<2]),
            let average = Self.decode(digits[2..<6])
        else {
            return nil
        }
        let maximum = Double(quantisedMaximum + 1) / 166
        var colours = [LinearColour(srgb: average)]
        for index in 1..<(columns * rows) {
            let start = 4 + index * 2
            guard let value = Self.decode(digits[start..<(start + 2)]) else {
                return nil
            }
            colours.append(LinearColour(ac: value, maximum: maximum))
        }
        self.columns = columns
        self.rows = rows
        self.colours = colours
    }

    /// The preview drawn at most `side` pixels on its longer side for a picture of `aspect` (width over height).
    package func image(aspect: Double) -> CGImage? {
        let safeAspect = aspect.isFinite && aspect > 0 ? min(max(aspect, 0.25), 4) : 1
        let width = safeAspect >= 1 ? Self.side : max(Int((Double(Self.side) * safeAspect).rounded()), 1)
        let height = safeAspect >= 1 ? max(Int((Double(Self.side) / safeAspect).rounded()), 1) : Self.side
        let rowBytes = (width * 3 + 3) / 4 * 4
        var bytes = Self.bitmapHeader(width: width, height: height, rowBytes: rowBytes)
        // A BMP stores its rows bottom up and its pixels as blue, green, red.
        for line in (0..<height).reversed() {
            var row = [UInt8](repeating: 0, count: rowBytes)
            for column in 0..<width {
                var red = 0.0
                var green = 0.0
                var blue = 0.0
                for j in 0..<rows {
                    for i in 0..<columns {
                        let basis = cos(Double.pi * Double(column * i) / Double(width)) * cos(Double.pi * Double(line * j) / Double(height))
                        let colour = colours[j * columns + i]
                        red += colour.red * basis
                        green += colour.green * basis
                        blue += colour.blue * basis
                    }
                }
                row[column * 3] = LinearColour.srgbByte(blue)
                row[column * 3 + 1] = LinearColour.srgbByte(green)
                row[column * 3 + 2] = LinearColour.srgbByte(red)
            }
            bytes += row
        }
        guard let source = CGImageSourceCreateWithData(Data(bytes) as CFData, nil) else {
            return nil
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// The header of a 24-bit BMP of `width` × `height` with rows of `rowBytes`.
    private static func bitmapHeader(width: Int, height: Int, rowBytes: Int) -> [UInt8] {
        func little(_ value: Int) -> [UInt8] {
            let word = UInt32(truncatingIfNeeded: value)
            return [UInt8(word & 0xFF), UInt8(word >> 8 & 0xFF), UInt8(word >> 16 & 0xFF), UInt8(word >> 24)]
        }
        return Array("BM".utf8) + little(54 + rowBytes * height) + little(0) + little(54) + little(40) + little(width) + little(height)
            + [1, 0, 24, 0] + little(0) + little(rowBytes * height) + little(2_835) + little(2_835) + little(0) + little(0)
    }

    /// The base 83 alphabet.
    private static let alphabet = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz#$%*+,-.:;=?@[]^_{|}~".utf8)
    /// Each byte's digit, or nil outside the alphabet.
    private static let digitOf: [UInt8: Int] = Dictionary(uniqueKeysWithValues: alphabet.enumerated().map { ($0.element, $0.offset) })

    /// The value of base 83 `digits`, or nil when one is outside the alphabet.
    private static func decode(_ digits: ArraySlice<UInt8>) -> Int? {
        var value = 0
        for digit in digits {
            guard let next = digitOf[digit] else {
                return nil
            }
            value = value * 83 + next
        }
        return value
    }
}

/// One component's colour in linear light.
struct LinearColour: Sendable, Hashable {
    /// Red.
    let red: Double
    /// Green.
    let green: Double
    /// Blue.
    let blue: Double

    /// The average colour, sent as 24-bit sRGB.
    init(srgb value: Int) {
        red = Self.linear(value >> 16 & 0xFF)
        green = Self.linear(value >> 8 & 0xFF)
        blue = Self.linear(value & 0xFF)
    }

    /// A component sent as three quantised channels of 19 steps each, scaled by `maximum`.
    init(ac value: Int, maximum: Double) {
        func channel(_ quantised: Int) -> Double {
            let centred = (Double(quantised) - 9) / 9
            return (centred < 0 ? -1 : 1) * centred * centred * maximum
        }
        red = channel(value / (19 * 19))
        green = channel(value / 19 % 19)
        blue = channel(value % 19)
    }

    /// An sRGB byte in linear light.
    static func linear(_ byte: Int) -> Double {
        let value = Double(byte) / 255
        return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }

    /// Linear light as an sRGB byte, clamped.
    static func srgbByte(_ value: Double) -> UInt8 {
        let clamped = min(max(value, 0), 1)
        let encoded = clamped <= 0.003_130_8 ? clamped * 12.92 : 1.055 * pow(clamped, 1 / 2.4) - 0.055
        return UInt8((encoded * 255).rounded())
    }
}
