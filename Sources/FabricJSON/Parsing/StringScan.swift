/// Classification state of one string while it is scanned.
struct StringScan {
    /// Whether the raw bytes are being kept.
    private let capture: KeyCapture
    /// Raw bytes between the quotes, when kept.
    private(set) var captured: [UInt8] = []
    /// The form so far.
    private(set) var form: JSONStringForm = .plain
    /// A high surrogate escape waiting for its low half.
    private var pendingHighSurrogate = SurrogateState.none

    /// Starts a scan.
    init(capture: KeyCapture) {
        self.capture = capture
    }

    /// Keeps a raw byte when capturing.
    mutating func record(_ byte: UInt8) {
        switch capture {
        case .keep: captured.append(byte)
        case .skip: break
        }
    }

    /// An unescaped ASCII byte (control characters inside strings are content, not grammar).
    mutating func plainCharacter(_ byte: UInt8) {
        record(byte)
        breakSurrogatePair()
    }

    /// A complete, well-formed multi-byte sequence.
    mutating func validSequence() {
        breakSurrogatePair()
    }

    /// An ill-formed UTF-8 sequence.
    mutating func invalidSequence() {
        breakSurrogatePair()
        form = .repaired
    }

    /// An escape other than `\u`.
    mutating func simpleEscape() {
        breakSurrogatePair()
        markEscaped()
    }

    /// A `\uXXXX` escape with its UTF-16 code unit.
    mutating func unicodeEscape(_ unit: UInt16) {
        markEscaped()
        switch unit {
        case 0xD800...0xDBFF:
            breakSurrogatePair()
            pendingHighSurrogate = .waiting
        case 0xDC00...0xDFFF:
            switch pendingHighSurrogate {
            case .waiting: pendingHighSurrogate = .none
            case .none: form = .repaired
            }
        default:
            breakSurrogatePair()
        }
    }

    /// The closing quote.
    mutating func finish() {
        breakSurrogatePair()
    }

    /// A high surrogate not followed by a low one is a lone surrogate.
    private mutating func breakSurrogatePair() {
        switch pendingHighSurrogate {
        case .waiting:
            form = .repaired
            pendingHighSurrogate = .none
        case .none:
            break
        }
    }

    /// Records that the value differs from the raw bytes.
    private mutating func markEscaped() {
        switch form {
        case .plain: form = .escaped
        case .escaped, .repaired: break
        }
    }
}

/// Whether a high surrogate escape is waiting for its pair.
enum SurrogateState {
    /// No surrogate pending.
    case none
    /// A high surrogate was the last escape.
    case waiting
}

/// The shape of a UTF-8 sequence after its lead byte (Unicode table 3-7).
struct UTF8Shape {
    /// The continuation bytes after the lead.
    let continuationCount: Int
    /// The bytes allowed as the first continuation; later ones are always 0x80...0xBF.
    let secondRange: ClosedRange<UInt8>

    /// The shape of a lead byte; `nil` for bytes that never start a sequence.
    init?(lead: UInt8) {
        switch lead {
        case 0xC2...0xDF: (continuationCount, secondRange) = (1, 0x80...0xBF)
        case 0xE0: (continuationCount, secondRange) = (2, 0xA0...0xBF)
        case 0xE1...0xEC, 0xEE...0xEF: (continuationCount, secondRange) = (2, 0x80...0xBF)
        case 0xED: (continuationCount, secondRange) = (2, 0x80...0x9F)
        case 0xF0: (continuationCount, secondRange) = (3, 0x90...0xBF)
        case 0xF1...0xF3: (continuationCount, secondRange) = (3, 0x80...0xBF)
        case 0xF4: (continuationCount, secondRange) = (3, 0x80...0x8F)
        default: return nil
        }
    }
}

/// Hexadecimal digits of `\u` escapes.
enum JSONHex {
    /// The value of a hex digit byte, or `nil` for any other byte.
    static func value(of byte: UInt8) -> UInt8? {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): byte - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): byte - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): byte - UInt8(ascii: "A") + 10
        default: nil
        }
    }
}
