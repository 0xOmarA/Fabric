internal import FabricNotify

/// Lower-case hexadecimal text of bytes, the form build stamps, boot sessions and keychain values take on the host's
/// command line and in its files.
enum HexText {
    /// The digits of `bytes`, two per byte.
    static func text(of bytes: [UInt8]) -> String {
        bytes.map { byte in
            let digits = String(byte, radix: 16)
            return byte < 16 ? "0" + digits : digits
        }.joined()
    }

    /// The bytes of `text`, or `nil` when it has an odd length or a character that is not a hex digit.
    static func bytes(of text: String) -> [UInt8]? {
        let digits = Array(text.utf8)
        guard digits.count.isMultiple(of: 2) else {
            return nil
        }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(digits.count / 2)
        var index = 0
        while index < digits.count {
            guard let high = value(of: digits[index]), let low = value(of: digits[index + 1]) else {
                return nil
            }
            bytes.append(high << 4 | low)
            index += 2
        }
        return bytes
    }

    /// The value of one hex digit.
    private static func value(of digit: UInt8) -> UInt8? {
        switch digit {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): digit - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): digit - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): digit - UInt8(ascii: "A") + 10
        default: nil
        }
    }
}

/// The names of the permission states on the command line and in control lines.
enum AuthorizationName {
    /// The state a name stands for.
    static func value(of text: String) -> PresenterAuthorization? {
        switch text {
        case "authorized": .authorized
        case "alertsOff": .alertsOff
        case "denied": .denied
        case "notDetermined": .notDetermined
        default: nil
        }
    }
}
