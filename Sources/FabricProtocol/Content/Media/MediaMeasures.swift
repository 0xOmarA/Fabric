/// A pixel size whose sides are both within the range layout can safely reserve (ES 1.5.5).
///
/// Event-supplied sizes only reserve space, so anything outside `1...32,768` per side is refused at
/// construction and decodes as `DeclaredSize.invalid`.
package struct PixelSize: Sendable, Hashable {
    /// The accepted range of one side.
    package static let sideRange = 1...32_768

    /// The width in pixels.
    package let width: Int
    /// The height in pixels.
    package let height: Int

    /// A size with both sides in `sideRange`.
    package init(width: Int, height: Int) throws(MediaMetadataError) {
        guard Self.sideRange.contains(width), Self.sideRange.contains(height) else {
            throw .pixelSideOutOfRange(width: width, height: height)
        }
        self.width = width
        self.height = height
    }
}

/// A byte count that fits the integer range of canonical JSON, `0...2^53 − 1`.
package struct ByteCount: Sendable, Hashable, Comparable {
    /// The largest count: the largest integer canonical JSON allows.
    package static let maximum: Int64 = (1 << 53) - 1

    /// The number of bytes.
    package let value: Int64

    /// A count within `0...maximum`.
    package init(_ value: Int64) throws(MediaMetadataError) {
        guard (0...Self.maximum).contains(value) else {
            throw .byteCountOutOfRange(value)
        }
        self.value = value
    }

    /// Orders by the number of bytes.
    package static func < (lhs: ByteCount, rhs: ByteCount) -> Bool {
        lhs.value < rhs.value
    }
}

/// A media duration of at most one day, kept as whole milliseconds.
package struct MediaDuration: Sendable, Hashable, Comparable {
    /// The longest accepted duration in milliseconds.
    package static let maximumMilliseconds: Int64 = 86_400_000

    /// The duration in milliseconds.
    package let milliseconds: Int64

    /// A duration within `0...maximumMilliseconds`.
    package init(milliseconds: Int64) throws(MediaMetadataError) {
        guard (0...Self.maximumMilliseconds).contains(milliseconds) else {
            throw .durationOutOfRange(milliseconds)
        }
        self.milliseconds = milliseconds
    }

    /// The duration as a Swift `Duration`.
    package var duration: Duration {
        .milliseconds(milliseconds)
    }

    /// Orders by the number of milliseconds.
    package static func < (lhs: MediaDuration, rhs: MediaDuration) -> Bool {
        lhs.milliseconds < rhs.milliseconds
    }
}

/// A syntactically valid MIME type, `type/subtype` with optional parameters (RFC 6838).
///
/// A hint for choosing a cell before bytes exist, never for decoding or for deciding what to open; content
/// sniffing decides that (ES 1.5.4). Type and subtype compare case-insensitively on ASCII, as the RFC says.
package struct MIMEType: Sendable, Hashable {
    /// The longest accepted text in bytes.
    package static let maximumLength = 255

    /// The text as received, parameters included.
    package let rawValue: String
    /// The ASCII-lowercased type, such as `image`.
    package let type: String
    /// The ASCII-lowercased subtype, such as `png`.
    package let subtype: String

    /// Validates `rawValue`: two RFC 7230 tokens around a slash, then optional `;` parameters.
    package init(_ rawValue: String) throws(MediaMetadataError) {
        let bytes = Array(rawValue.utf8)
        guard bytes.count <= Self.maximumLength else {
            throw .invalidMimeType(rawValue)
        }
        let essenceEnd = bytes.firstIndex(of: UInt8(ascii: ";")) ?? bytes.endIndex
        let essence = bytes[..<essenceEnd].split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false)
        guard essence.count == 2,
            essence.allSatisfy({ !$0.isEmpty && $0.allSatisfy(Self.isTokenByte) }),
            Self.parametersAreWellFormed(bytes[essenceEnd...])
        else {
            throw .invalidMimeType(rawValue)
        }
        self.rawValue = rawValue
        type = Self.asciiLowercased(essence[0])
        subtype = Self.asciiLowercased(essence[1])
    }

    /// `type/subtype` in lower case, without parameters.
    package var essence: String {
        "\(type)/\(subtype)"
    }

    /// Whether `byte` is an RFC 7230 token character.
    private static func isTokenByte(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "a")...UInt8(ascii: "z"),
            UInt8(ascii: "A")...UInt8(ascii: "Z"):
            true
        default:
            Array("!#$%&'*+-.^_`|~".utf8).contains(byte)
        }
    }

    /// Whether the text after the essence is empty or a list of `; name=value` parameters.
    private static func parametersAreWellFormed(_ bytes: ArraySlice<UInt8>) -> Bool {
        guard !bytes.isEmpty else {
            return true
        }
        return bytes.dropFirst().split(separator: UInt8(ascii: ";"), omittingEmptySubsequences: false).allSatisfy {
            parameter in
            let trimmed = parameter.drop { $0 == UInt8(ascii: " ") }
            let pair = trimmed.split(separator: UInt8(ascii: "="), maxSplits: 1, omittingEmptySubsequences: false)
            return pair.count == 2 && !pair[0].isEmpty && pair[0].allSatisfy(isTokenByte) && !pair[1].isEmpty
        }
    }

    /// The bytes as lower-case ASCII text.
    private static func asciiLowercased(_ bytes: ArraySlice<UInt8>) -> String {
        String(
            decoding: bytes.map { (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains($0) ? $0 + 32 : $0 },
            as: UTF8.self)
    }
}

/// Why a declared media measure was refused.
package enum MediaMetadataError: Error, Sendable, Equatable {
    /// A side of a pixel size is outside `PixelSize.sideRange`.
    case pixelSideOutOfRange(width: Int, height: Int)
    /// A byte count is negative or above `ByteCount.maximum`.
    case byteCountOutOfRange(Int64)
    /// A duration is negative or above one day.
    case durationOutOfRange(Int64)
    /// The text is not a syntactically valid MIME type.
    case invalidMimeType(String)
}
