/// A host name as a person compares it with another (ES 1.7.4's "destination differs" check): the same owner however it
/// is written, and whether its writing can make it look like another.
///
/// Two spellings are the same host when they agree after: percent-decoding, full-width letters read as ASCII, case
/// folded, the ideographic full stops read as dots, one trailing dot dropped, `xn--` labels read as the Unicode they
/// encode (so `bücher.de` and `xn--bcher-kva.de` are one host), and a leading `www.` dropped. A host is deceptive when
/// it holds a direction or invisible formatting character (a right-to-left override reorders what a person reads), or
/// a label that mixes scripts the way look-alikes do (Cyrillic `а` among Latin letters); a deceptive host never counts
/// as the host a link's text shows. A label holding anything but letters, digits, hyphens and underscores (a slash
/// look-alike) is deceptive too.
///
/// ```swift
/// ComparableHost("XN--BCHER-KVA.de.") == ComparableHost("bücher.de")   // true
/// ComparableHost("pаypal.com")?.isDeceptive                             // true: a Cyrillic а among Latin letters
/// ```
nonisolated package struct ComparableHost: Sendable, Hashable {
    /// The comparison key: the Unicode form, folded and without `www.`.
    package let key: String
    /// The Unicode form, folded, as the host would be read.
    package let unicode: String
    /// The ASCII form a browser sends (non-ASCII labels as `xn--` Punycode).
    package let ascii: String
    /// Whether the host's writing can make it look like another host.
    package let isDeceptive: Bool

    /// The host written as `written`; nil when nothing is left of it.
    package init?(_ written: String) {
        // Simple ASCII labels are already in both display forms. Keep empty labels,
        // escapes, encoded labels and all other spelling on the Unicode path.
        if let plain = Self.plainName(written) {
            ascii = plain
            unicode = plain
            key = plain.hasPrefix("www.") ? String(plain.dropFirst(4)) : plain
            isDeceptive = false
            return
        }
        let labels = Self.labels(of: Self.folded(Self.percentDecoded(written)))
        guard !labels.isEmpty, labels.allSatisfy({ !$0.isEmpty }) else {
            return nil
        }
        let unicodeLabels = labels.map { label in
            label.hasPrefix("xn--") ? Punycode.decode(String(label.dropFirst(4))).map { String(String.UnicodeScalarView($0)) }?.lowercased() ?? label : label
        }
        unicode = unicodeLabels.joined(separator: ".")
        ascii = unicodeLabels.map { label in
            label.unicodeScalars.allSatisfy(\.isASCII) ? label : "xn--" + Punycode.encode(Array(label.unicodeScalars))
        }.joined(separator: ".")
        key = unicode.hasPrefix("www.") ? String(unicode.dropFirst(4)) : unicode
        isDeceptive =
            unicode.unicodeScalars.contains(where: Self.isHiddenFormatting) || unicodeLabels.contains(where: Self.mixesScripts)
            || (!unicode.hasPrefix("[") && unicodeLabels.contains(where: Self.holdsPunctuation))
    }

    /// Only accept nonempty, dot-separated labels of ASCII letters, digits, hyphens
    /// and underscores. These have no hidden, mixed-script or mapped characters.
    private static func plainName(_ written: String) -> String? {
        let bytes = written.utf8
        let dot = UInt8(ascii: ".")
        guard !bytes.isEmpty, bytes.first != dot, bytes.last != dot else { return nil }
        var previousWasDot = false
        for byte in bytes {
            if byte == dot {
                if previousWasDot { return nil }
                previousWasDot = true
            } else {
                guard HTMLBytes.isASCIIAlphanumeric(byte) || byte == UInt8(ascii: "-") || byte == UInt8(ascii: "_") else { return nil }
                previousWasDot = false
            }
        }
        let name = written.lowercased()
        return name.contains("xn--") ? nil : name
    }

    /// How the confirmation names the host: its ASCII form when its Unicode form may deceive (a reordering character
    /// cannot reorder Punycode), the Unicode form with the ASCII form after it when they differ, else the host.
    package var display: String {
        if isDeceptive {
            return ascii
        }
        return unicode == ascii ? ascii : "\(unicode) (\(ascii))"
    }

    /// Whether `other` names the same host and neither may deceive.
    package func isPlainlySame(as other: ComparableHost) -> Bool {
        key == other.key && !isDeceptive && !other.isDeceptive
    }

    /// `text` with `%XX` sequences decoded as UTF-8; a malformed sequence stays as written.
    private static func percentDecoded(_ text: String) -> String {
        guard text.utf8.contains(UInt8(ascii: "%")) else {
            return text
        }
        let bytes = Array(text.utf8)
        var out: [UInt8] = []
        var index = 0
        while index < bytes.count {
            if bytes[index] == UInt8(ascii: "%"), index + 2 < bytes.count, let high = hexValue(bytes[index + 1]), let low = hexValue(bytes[index + 2]) {
                out.append(high << 4 | low)
                index += 3
            } else {
                out.append(bytes[index])
                index += 1
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// The value of a hexadecimal digit.
    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): byte - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): byte - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): byte - UInt8(ascii: "A") + 10
        default: nil
        }
    }

    /// `text` with full-width ASCII read as ASCII, the ideographic full stops as dots, and case folded.
    private static func folded(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x3002, 0xFF0E, 0xFF61:
                scalars.append(".")
            case 0xFF01...0xFF5E:
                scalars.append(Unicode.Scalar(scalar.value - 0xFEE0) ?? scalar)
            default:
                scalars.append(scalar)
            }
        }
        return String(scalars).lowercased()
    }

    /// The labels of a folded host, one trailing dot dropped.
    private static func labels(of host: String) -> [String] {
        let trimmed = host.hasSuffix(".") ? String(host.dropLast()) : host
        guard !trimmed.isEmpty else {
            return []
        }
        return trimmed.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
    }

    /// Whether `label` holds anything but letters, digits and hyphens: a slash, a fraction slash or a dot look-alike
    /// (`bank.example∕login.evil.example` reads as a path on bank.example).
    private static func holdsPunctuation(_ label: String) -> Bool {
        label.unicodeScalars.contains { scalar in
            !(scalar.properties.isAlphabetic || scalar.properties.numericType != nil || scalar == "-" || scalar == "_" || isHiddenFormatting(scalar))
        }
    }

    /// Direction marks, embeddings, overrides and isolates, and the invisible joiners and hyphens.
    static func isHiddenFormatting(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x00AD, 0x061C, 0x200B...0x200F, 0x202A...0x202E, 0x2060...0x2069, 0xFEFF: true
        default: false
        }
    }

    /// Whether `label`'s letters come from more than one script, other than Latin with Chinese, Japanese or Korean
    /// (which a real name may mix).
    private static func mixesScripts(_ label: String) -> Bool {
        var scripts = Set<HostScript>()
        for scalar in label.unicodeScalars {
            if let script = HostScript(scalar) {
                scripts.insert(script)
            }
        }
        scripts.remove(.common)
        if scripts == [.latin, .eastAsian] {
            return false
        }
        return scripts.count > 1
    }
}

/// The script of a letter in a host label, as coarse as the look-alike check needs.
nonisolated private enum HostScript: Hashable {
    /// Digits and the hyphen, which belong to every script.
    case common
    /// Latin.
    case latin
    /// Greek.
    case greek
    /// Cyrillic.
    case cyrillic
    /// Armenian.
    case armenian
    /// Hebrew.
    case hebrew
    /// Arabic.
    case arabic
    /// Han, Hiragana, Katakana, Bopomofo and Hangul.
    case eastAsian
    /// Another script, by its 256-code-point block.
    case other(UInt32)

    /// The script of `scalar`.
    init?(_ scalar: Unicode.Scalar) {
        let value = scalar.value
        switch value {
        case 0x30...0x39, 0x2D:
            self = .common
        case 0x61...0x7A, 0x41...0x5A, 0xC0...0xD6, 0xD8...0xF6, 0xF8...0x24F, 0x1E00...0x1EFF, 0x2C60...0x2C7F, 0xA720...0xA7FF:
            self = .latin
        case 0x370...0x3FF, 0x1F00...0x1FFF:
            self = .greek
        case 0x400...0x52F, 0x1C80...0x1C8F, 0x2DE0...0x2DFF, 0xA640...0xA69F:
            self = .cyrillic
        case 0x530...0x58F:
            self = .armenian
        case 0x590...0x5FF:
            self = .hebrew
        case 0x600...0x6FF, 0x750...0x77F, 0x8A0...0x8FF:
            self = .arabic
        case 0x1100...0x11FF, 0x3040...0x30FF, 0x3100...0x312F, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xAC00...0xD7AF:
            self = .eastAsian
        default:
            guard scalar.properties.isAlphabetic else {
                return nil
            }
            self = .other(value >> 8)
        }
    }
}

/// Punycode (RFC 3492), the encoding of a Unicode host label as the ASCII after `xn--`.
nonisolated package enum Punycode {
    /// The parameters of RFC 3492 section 5.
    private static let base = 36, tmin = 1, tmax = 26, skew = 38, damp = 700, initialBias = 72, initialN = 128

    /// The code points `text` encodes; nil when it is not valid Punycode.
    package static func decode(_ text: String) -> [Unicode.Scalar]? {
        let input = Array(text.utf8)
        var output: [Unicode.Scalar] = []
        var start = 0
        if let dash = input.lastIndex(of: UInt8(ascii: "-")) {
            for byte in input[..<dash] {
                guard byte < 0x80 else {
                    return nil
                }
                output.append(Unicode.Scalar(byte))
            }
            start = dash + 1
        }
        var n = initialN, i = 0, bias = initialBias, position = start
        while position < input.count {
            let oldI = i
            var weight = 1, k = base
            while true {
                guard position < input.count, let digit = digit(of: input[position]) else {
                    return nil
                }
                position += 1
                let (product, overflowA) = digit.multipliedReportingOverflow(by: weight)
                let (sum, overflowB) = i.addingReportingOverflow(product)
                guard !overflowA, !overflowB else {
                    return nil
                }
                i = sum
                let t = threshold(k, bias)
                if digit < t {
                    break
                }
                let (next, overflowC) = weight.multipliedReportingOverflow(by: base - t)
                guard !overflowC else {
                    return nil
                }
                weight = next
                k += base
            }
            let count = output.count + 1
            bias = adapt(i - oldI, count, first: oldI == 0)
            n += i / count
            i %= count
            guard n <= 0x10FFFF, let scalar = Unicode.Scalar(UInt32(n)) else {
                return nil
            }
            output.insert(scalar, at: i)
            i += 1
        }
        return output
    }

    /// The Punycode of `scalars` (without `xn--`).
    package static func encode(_ scalars: [Unicode.Scalar]) -> String {
        var output: [UInt8] = scalars.filter(\.isASCII).map { UInt8($0.value) }
        let basic = output.count
        var handled = basic
        if basic > 0 {
            output.append(UInt8(ascii: "-"))
        }
        var n = initialN, delta = 0, bias = initialBias
        while handled < scalars.count {
            let next = scalars.lazy.map { Int($0.value) }.filter { $0 >= n }.min() ?? n
            delta += (next - n) * (handled + 1)
            n = next
            for scalar in scalars {
                let value = Int(scalar.value)
                if value < n {
                    delta += 1
                }
                guard value == n else {
                    continue
                }
                var q = delta, k = base
                while true {
                    let t = threshold(k, bias)
                    if q < t {
                        break
                    }
                    output.append(character(of: t + (q - t) % (base - t)))
                    q = (q - t) / (base - t)
                    k += base
                }
                output.append(character(of: q))
                bias = adapt(delta, handled + 1, first: handled == basic)
                delta = 0
                handled += 1
            }
            delta += 1
            n += 1
        }
        return String(decoding: output, as: UTF8.self)
    }

    /// The digit value of a Punycode character.
    private static func digit(of byte: UInt8) -> Int? {
        switch byte {
        case UInt8(ascii: "a")...UInt8(ascii: "z"): Int(byte - UInt8(ascii: "a"))
        case UInt8(ascii: "A")...UInt8(ascii: "Z"): Int(byte - UInt8(ascii: "A"))
        case UInt8(ascii: "0")...UInt8(ascii: "9"): Int(byte - UInt8(ascii: "0")) + 26
        default: nil
        }
    }

    /// The Punycode character of a digit value.
    private static func character(of digit: Int) -> UInt8 {
        digit < 26 ? UInt8(ascii: "a") + UInt8(digit) : UInt8(ascii: "0") + UInt8(digit - 26)
    }

    /// The threshold of position `k` under `bias`.
    private static func threshold(_ k: Int, _ bias: Int) -> Int {
        k <= bias ? tmin : (k >= bias + tmax ? tmax : k - bias)
    }

    /// The bias adaptation of RFC 3492 section 6.1.
    private static func adapt(_ delta: Int, _ points: Int, first: Bool) -> Int {
        /// The scaled delta.
        var delta = first ? delta / damp : delta / 2
        delta += delta / points
        /// The position the bias is found at.
        var k = 0
        while delta > ((base - tmin) * tmax) / 2 {
            delta /= base - tmin
            k += base
        }
        return k + (base - tmin + 1) * delta / (delta + skew)
    }
}
