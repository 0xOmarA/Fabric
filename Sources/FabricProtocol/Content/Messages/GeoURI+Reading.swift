/// Reading a received `geo_uri` (RFC 5870), which another client wrote and nothing vouches for.
///
/// Only the grammar of RFC 5870 3.3 is read: `geo:` (any case), two or three numbers of ASCII digits with an optional
/// minus sign and fraction, then parameters. `crs=wgs84` is the only reference system read (any other names
/// coordinates on another body or datum, which a map of the Earth would misplace); `u=` is a non-negative number; any
/// other parameter is left unread, as 3.4.4 allows. No exponent, no `+`, no space, no `inf` or `nan`, no number longer
/// than 32 characters and no URI longer than 512 bytes. The values are then held to `GeoURI`'s ranges, and an
/// uncertainty wider than half the equator (`widestUncertainty`), which places the point nowhere, is refused too, so a
/// row never shows a position as known that is not.
///
/// ```swift
/// let geo = try GeoURI(reading: "geo:51.50081,-0.12472;u=35")
/// geo.latitude      // 51.50081
/// geo.uncertainty   // .meters(35)
/// ```
extension GeoURI {
    /// The widest uncertainty a received URI may state, in meters: half the equator's length. A position less certain
    /// than that is anywhere on Earth.
    package static let widestUncertainty = 20_037_509.0

    /// The longest received URI read, in bytes.
    package static let longestReading = 512

    /// The position `text` names; throws when it is not a `geo:` URI of RFC 5870's grammar or its values are out of range.
    package init(reading text: String) throws(GeoURIReadingError) {
        let bytes = Array(text.utf8)
        guard bytes.count <= Self.longestReading else {
            throw .malformed
        }
        guard bytes.count >= 4, bytes[0...3].map(Self.lowercased) == Array("geo:".utf8) else {
            throw .notGeo
        }
        let parts = bytes[4...].split(separator: UInt8(ascii: ";"), omittingEmptySubsequences: false)
        guard let path = parts.first else {
            throw .malformed
        }
        let numbers = try path.split(separator: UInt8(ascii: ","), omittingEmptySubsequences: false).map(Self.number)
        guard numbers.count == 2 || numbers.count == 3 else {
            throw .malformed
        }
        var uncertainty = GeoUncertainty.unstated
        var seen: Set<[UInt8]> = []
        for parameter in parts.dropFirst() {
            let pieces = parameter.split(separator: UInt8(ascii: "="), maxSplits: 1, omittingEmptySubsequences: false)
            let name = pieces[0].map(Self.lowercased)
            guard !name.isEmpty, name.allSatisfy(Self.isNameByte), seen.insert(name).inserted else {
                throw .malformed
            }
            let value = pieces.count == 2 ? pieces[1] : nil
            switch name {
            case Array("crs".utf8):
                // RFC 5870 3.3: `crs` comes first and names a reference system; only WGS-84 is placed on the map.
                guard parameter.startIndex == parts[1].startIndex, let value, value.map(Self.lowercased) == Array("wgs84".utf8) else {
                    throw .otherReferenceSystem
                }
            case Array("u".utf8):
                guard let value else {
                    throw .malformed
                }
                let meters = try Self.number(value)
                guard meters >= 0 else {
                    throw .malformed
                }
                guard meters <= Self.widestUncertainty else {
                    throw .outOfRange(.uncertaintyOutOfRange)
                }
                uncertainty = .meters(meters)
            default:
                guard value.map({ !$0.isEmpty }) ?? true else {
                    throw .malformed
                }
            }
        }
        do throws(GeoURIError) {
            try self.init(
                latitude: numbers[0], longitude: numbers[1], altitude: numbers.count == 3 ? .meters(numbers[2]) : .unstated, uncertainty: uncertainty)
        } catch {
            throw .outOfRange(error)
        }
    }

    /// The number `bytes` writes as RFC 5870's `num`: an optional minus, one to 32 ASCII digits with at most one full
    /// stop between digits.
    private static func number(_ bytes: ArraySlice<UInt8>) throws(GeoURIReadingError) -> Double {
        let unsigned = bytes.first == UInt8(ascii: "-") ? bytes.dropFirst() : bytes
        guard !unsigned.isEmpty, unsigned.count <= 32 else {
            throw .malformed
        }
        let halves = unsigned.split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false)
        guard halves.count <= 2, halves.allSatisfy({ !$0.isEmpty && $0.allSatisfy { (0x30...0x39).contains($0) } }) else {
            throw .malformed
        }
        guard let value = Double(String(decoding: bytes, as: UTF8.self)), value.isFinite else {
            throw .malformed
        }
        return value
    }

    /// `byte` with an ASCII capital letter made small.
    private static func lowercased(_ byte: UInt8) -> UInt8 {
        (0x41...0x5A).contains(byte) ? byte + 0x20 : byte
    }

    /// Whether `byte` may be in a parameter name (RFC 5870 `labeltext`: letters, digits and `-`).
    private static func isNameByte(_ byte: UInt8) -> Bool {
        (0x61...0x7A).contains(byte) || (0x30...0x39).contains(byte) || byte == UInt8(ascii: "-")
    }
}

/// Why a received `geo_uri` is not read as a position.
package enum GeoURIReadingError: Error, Sendable, Equatable {
    /// The text does not start with `geo:`.
    case notGeo
    /// The text breaks RFC 5870's grammar, or is longer than `GeoURI.longestReading`.
    case malformed
    /// The URI names a reference system other than WGS-84.
    case otherReferenceSystem
    /// A value is out of range: the coordinates, the altitude, or an uncertainty past `GeoURI.widestUncertainty`.
    case outOfRange(GeoURIError)
}
