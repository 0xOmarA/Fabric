/// A phone number in international digits ("447700900123") as people write it: "+", the country's calling code, then the
/// national number in short groups ("+44 7700 900 123"), North America's as 3, 3 and 4 ("+1 202 555 0123"). Fabric has no
/// numbering-plan data, so other countries get groups of three from the end, a lone leading digit joined to the next
/// group: readable everywhere, exact nowhere but the plan's own (V1N-5).
nonisolated enum PhoneGrouping {
    /// The two-digit calling codes; 1 and 7 are the one-digit ones, and every other code has three digits (ITU-T E.164).
    static let twoDigitCodes: Set<String> = [
        "20", "27", "30", "31", "32", "33", "34", "36", "39", "40", "41", "43", "44", "45", "46", "47", "48", "49", "51",
        "52", "53", "54", "55", "56", "57", "58", "60", "61", "62", "63", "64", "65", "66", "81", "82", "84", "86", "90",
        "91", "92", "93", "94", "95", "98",
    ]

    /// `digits` grouped after "+" and the calling code.
    static func grouped(_ digits: String) -> String {
        let code: String
        if let first = digits.first, first == "1" || first == "7" {
            code = String(first)
        } else if twoDigitCodes.contains(String(digits.prefix(2))) {
            code = String(digits.prefix(2))
        } else {
            code = String(digits.prefix(3))
        }
        let national = Array(digits.dropFirst(code.count))
        guard !national.isEmpty else {
            return "+" + digits
        }
        let sizes: [Int]
        if code == "1", national.count == 10 {
            sizes = [3, 3, 4]
        } else {
            sizes = threes(national.count)
        }
        var groups: [String] = []
        var start = 0
        for size in sizes {
            groups.append(String(national[start..<start + size]))
            start += size
        }
        return "+" + code + " " + groups.joined(separator: " ")
    }

    /// Group sizes for `count` digits: threes from the end, the first group taking the rest, a lone digit joined to the
    /// next group (10 digits: 4, 3, 3; 11: 2, 3, 3, 3).
    static func threes(_ count: Int) -> [Int] {
        guard count > 4 else {
            return [count]
        }
        let rest = count % 3
        var sizes = Array(repeating: 3, count: count / 3)
        switch rest {
        case 1:
            sizes[0] += 1
        case 2:
            sizes.insert(2, at: 0)
        default:
            break
        }
        return sizes
    }
}
