package import CoreImage
internal import Foundation

/// Reads the exact bytes a QR code encodes from an image (ES 1.8.11 "QR scan via camera", EI 1.24).
///
/// Matrix verification codes are binary, not text, so the decoded string CoreImage offers cannot be used: it
/// would damage bytes that are not valid text. The detector takes the symbol's error-corrected payload instead and
/// reads the byte-mode segment out of its bit stream (mode `0100`, a count of 8 bits for versions 1 to 9 and 16 bits
/// above, then the bytes), which returns the bytes exactly. A code of any other mode yields nothing.
///
/// ```swift
/// if let bytes = QRPayloadDetector.payload(in: frame) { actions.perform(.scanQR(bytes)) }
/// ```
nonisolated package enum QRPayloadDetector {
    /// The bytes of the first QR code in `image`, or `nil` when there is none or it is not a byte-mode code.
    package static func payload(in image: CIImage) -> [UInt8]? {
        guard let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]) else {
            return nil
        }
        for feature in detector.features(in: image) {
            if let code = feature as? CIQRCodeFeature, let descriptor = code.symbolDescriptor, let bytes = bytes(of: descriptor) {
                return bytes
            }
        }
        return nil
    }

    /// The bytes of a symbol's data codewords.
    static func bytes(of descriptor: CIQRCodeDescriptor) -> [UInt8]? {
        bytes(inDataCodewords: [UInt8](descriptor.errorCorrectedPayload), version: descriptor.symbolVersion)
    }

    /// The bytes of the segments in `codewords` for a symbol of `version`, up to the terminator.
    ///
    /// A symbol may mix modes: encoders split a binary payload into numeric, alphanumeric and byte segments to save
    /// space (CoreImage's generator does), and a compliant reader returns the same bytes either way, with digits and
    /// capital letters as their ASCII codes. Kanji segments and unknown modes yield nothing.
    static func bytes(inDataCodewords codewords: [UInt8], version: Int) -> [UInt8]? {
        var reader = BitReader(bytes: codewords)
        var result: [UInt8] = []
        while let mode = reader.read(4), mode != 0 {
            switch mode {
            case 0b0001: guard appendNumeric(&reader, to: &result, version: version) else { return nil }
            case 0b0010: guard appendAlphanumeric(&reader, to: &result, version: version) else { return nil }
            case 0b0100: guard appendBytes(&reader, to: &result, version: version) else { return nil }
            case 0b0111: guard reader.read(8) != nil else { return nil }
            default: return nil
            }
        }
        return result
    }

    /// Appends a byte-mode segment.
    private static func appendBytes(_ reader: inout BitReader, to result: inout [UInt8], version: Int) -> Bool {
        guard let count = reader.read(version <= 9 ? 8 : 16) else {
            return false
        }
        for _ in 0..<count {
            guard let byte = reader.read(8) else {
                return false
            }
            result.append(UInt8(truncatingIfNeeded: byte))
        }
        return true
    }

    /// Appends a numeric segment: groups of three digits in ten bits, two in seven, one in four.
    private static func appendNumeric(_ reader: inout BitReader, to result: inout [UInt8], version: Int) -> Bool {
        guard var left = reader.read(version <= 9 ? 10 : version <= 26 ? 12 : 14) else {
            return false
        }
        while left > 0 {
            let digits = min(left, 3)
            guard let value = reader.read([0, 4, 7, 10][digits]) else {
                return false
            }
            result.append(contentsOf: String(value).leftPadded(to: digits).utf8)
            left -= digits
        }
        return true
    }

    /// Appends an alphanumeric segment: pairs of characters in eleven bits, a last single one in six.
    private static func appendAlphanumeric(_ reader: inout BitReader, to result: inout [UInt8], version: Int) -> Bool {
        let table = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ $%*+-./:".utf8)
        guard var left = reader.read(version <= 9 ? 9 : version <= 26 ? 11 : 13) else {
            return false
        }
        while left > 0 {
            guard let value = reader.read(left >= 2 ? 11 : 6) else {
                return false
            }
            let indices = left >= 2 ? [value / 45, value % 45] : [value]
            guard indices.allSatisfy({ $0 < table.count }) else {
                return false
            }
            result.append(contentsOf: indices.map { table[$0] })
            left -= indices.count
        }
        return true
    }
}

/// Zero padding for the digit groups of a numeric segment.
extension String {
    /// This text with leading zeros up to `length` characters.
    fileprivate nonisolated func leftPadded(to length: Int) -> String {
        String(repeating: "0", count: max(0, length - count)) + self
    }
}

/// Reads bits most significant first.
nonisolated private struct BitReader {
    /// The bytes.
    let bytes: [UInt8]
    /// The position of the next bit.
    private var position = 0

    /// A reader at the first bit of `bytes`.
    init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    /// The next `count` bits (at most 16) as a number, or `nil` when the bytes end first.
    mutating func read(_ count: Int) -> Int? {
        guard position + count <= bytes.count * 8 else {
            return nil
        }
        var value = 0
        for _ in 0..<count {
            let byte = bytes[position / 8]
            let bit = (byte >> UInt8(7 - position % 8)) & 1
            value = (value << 1) | Int(bit)
            position += 1
        }
        return value
    }
}
