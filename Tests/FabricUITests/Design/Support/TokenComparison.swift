import AppKit
import FabricUI
import Foundation

/// Compares Fabric's tokens with the rows of DESIGN.md's tables (revision 3); each function returns one line per
/// mismatch, so a value changed on either side alone fails.
@MainActor
enum TokenComparison {
    // MARK: Typography (2.2)

    /// Every role of 2.2: size, weight, slant, design, line limit, line height, kern, scaling with its list values, and
    /// the colour column's first role; every table role exists in code and every code role in the table.
    static func fonts(_ rows: [[String]]) -> [String] {
        var mismatches: [String] = []
        var seen: Set<String> = []
        for row in rows where row.count >= 4 {
            guard let name = SpecTables.backticked(row[0]).first else {
                continue
            }
            seen.insert(name)
            if name == "monogram" {
                if MonogramInitialCount.two.share != 0.4 || MonogramInitialCount.one.share != 0.5 || FabricFont.monogramEmojiShare != 0.55
                    || FabricFont.monogramTwoInitialsFrom != 28 || !row[1].contains("40 percent") || !row[1].contains("50 percent")
                    || !row[1].contains("55 percent") || !row[1].contains("28 pt")
                {
                    mismatches.append("monogram: \(row[1])")
                }
                continue
            }
            guard let role = TextRole(rawValue: name) else {
                mismatches.append("\(name): in the table, not in code")
                continue
            }
            mismatches += compare(role, cell: row[1], scaling: row[2])
            mismatches += compareColour(role, cell: row[3])
        }
        for role in TextRole.allCases where !seen.contains(role.rawValue) {
            mismatches.append("\(role.rawValue): in code, not in the table")
        }
        return mismatches
    }

    /// One role against its size cell and its scaling column.
    private static func compare(_ role: TextRole, cell: String, scaling column: String) -> [String] {
        var mismatches: [String] = []
        let style = role.style
        let first = cell.components(separatedBy: ";")[0]
        guard let match = first.firstMatch(of: /(\d+(?:\.\d+)?)\s+(regular|medium|semibold|bold|heavy|black)/), let size = Double(match.output.1) else {
            return ["\(role.rawValue): no size and weight in \(cell)"]
        }
        if Double(style.pointSize) != size || style.weight.rawValue != String(match.output.2) {
            mismatches.append("\(role.rawValue): \(style.pointSize) \(style.weight) against \(cell)")
        }
        let design: FontDesign = first.contains("monospaced digits") ? .monospacedDigits : first.contains("monospaced") ? .monospaced : first.contains("rounded") ? .rounded : .standard
        if style.design != design {
            mismatches.append("\(role.rawValue): design \(style.design) against \(cell)")
        }
        if (style.slant == .italic) != first.contains("italic") {
            mismatches.append("\(role.rawValue): slant \(style.slant) against \(cell)")
        }
        let words = ["one": 1, "two": 2, "three": 3]
        let lines: LineLimit = first.firstMatch(of: /\b(one|two|three) lines?\b/).flatMap { words[String($0.output.1)] }.map(LineLimit.atMost) ?? .unlimited
        if style.lines != lines {
            mismatches.append("\(role.rawValue): lines \(style.lines) against \(cell)")
        }
        let height: LineHeight = first.firstMatch(of: /line height (\d+(?:\.\d+)?)/).flatMap { Double($0.output.1) }.map { .exact(CGFloat($0)) } ?? .natural
        if style.lineHeight != height {
            mismatches.append("\(role.rawValue): line height \(style.lineHeight) against \(cell)")
        }
        let kern: TextKern = first.firstMatch(of: /kern [−-](\d+(?:\.\d+)?)/).flatMap { Double($0.output.1) }.map { .points(-CGFloat($0)) } ?? .system
        if style.kern != kern {
            mismatches.append("\(role.rawValue): kern \(style.kern) against \(cell)")
        }
        let expected: TextScaling
        switch column {
        case "yes": expected = .transcript
        case "list":
            if let pair = cell.firstMatch(of: /\((\d+(?:\.\d+)?) small, (\d+(?:\.\d+)?) large\)/), let small = Double(pair.output.1), let large = Double(pair.output.2) {
                expected = .list(small: CGFloat(small), large: CGFloat(large))
            } else {
                expected = .list(small: TextScaling.roundedToHalf(CGFloat(size) * 0.93), large: TextScaling.roundedToHalf(CGFloat(size) * 1.14))
            }
        default: expected = .fixed
        }
        if style.scaling != expected {
            mismatches.append("\(role.rawValue): scaling \(style.scaling) against \(column) \(cell)")
        }
        return mismatches
    }

    /// A role's colour against the first role its colour cell names, with 2.6.16's settled names; "glass" means the
    /// system label colours; an empty cell is the emoji's own colours.
    private static func compareColour(_ role: TextRole, cell: String) -> [String] {
        let first = cell.components(separatedBy: ";")[0]
        let expected: TextColour
        if let name = SpecTables.backticked(first).first {
            if name == "toolbarPlaceholder" || name == "toolbarGlassInk" {
                expected = .glass
            } else if let paint = PaintRole(name: name) {
                expected = .role(paint)
            } else {
                return ["\(role.rawValue): colour \(name) is no role"]
            }
        } else if first.hasPrefix("glass") {
            expected = .glass
        } else if first.contains("system") {
            expected = .system
        } else {
            expected = .inherent
        }
        return role.colour == expected ? [] : ["\(role.rawValue): colour \(role.colour) against \(cell)"]
    }

    // MARK: Metrics (2.3 to 2.5)

    /// Every token of 2.3 to 2.5: its numbers in the order the cell writes them and, for 2.3, its scaling.
    static func metrics(spacing: [[String]], radii: [[String]], sizes: [[String]]) -> [String] {
        var mismatches: [String] = []
        var seen: Set<String> = []
        func check(_ name: String, numbers: [Double], scaling: MetricScaling?) {
            seen.insert(name)
            guard let token = MetricToken(rawValue: name) else {
                mismatches.append("\(name): in the table, not in code")
                return
            }
            if token.numbers.map(Double.init) != numbers {
                mismatches.append("\(name): \(token.numbers) against \(numbers)")
            }
            if let scaling, token.scaling != scaling {
                mismatches.append("\(name): scaling \(token.scaling) against \(scaling)")
            }
        }
        for (rows, hasScaling) in [(spacing, true), (radii, false), (sizes, false)] {
            for row in rows where row.count >= 3 && row[0].hasPrefix("`") {
                let names = SpecTables.backticked(row[0])
                let scaling: MetricScaling? = hasScaling ? (row[2] == "yes" ? .transcript : row[2] == "list" ? .list : .fixed) : nil
                if names == ["space2", "space32"] {
                    for value in numbers(row[1]) {
                        check("space\(Int(value))", numbers: [value], scaling: scaling)
                    }
                    continue
                }
                if names.count > 1 {
                    let parts = row[1].components(separatedBy: " / ")
                    for (index, name) in names.enumerated() {
                        check(name, numbers: index < parts.count ? numbers(parts[index]) : [], scaling: scaling)
                    }
                } else if let name = names.first {
                    check(name, numbers: numbers(row[1]), scaling: scaling)
                }
            }
        }
        for token in MetricToken.allCases where !seen.contains(token.rawValue) {
            mismatches.append("\(token.rawValue): in code, not in the tables")
        }
        return mismatches
    }

    /// The numbers of a value cell, with backticked names, bracketed tags, section references and component numbers
    /// left out.
    static func numbers(_ cell: String) -> [Double] {
        var text = cell.replacing(/`[^`]*`/, with: " ")
        text = text.replacing(/\[[^\]]*\]/, with: " ")
        text = text.replacing(/\(\d+\.\d+(?:\.\d+)*\)/, with: " ")
        text = text.replacing(/\bC\d+\b/, with: " ")
        text = text.replacing(/\b\d+\.\d+\.\d+\b/, with: " ")
        return text.matches(of: /(?:^|[^A-Za-z0-9.])(\d+(?:\.\d+)?)/).compactMap { Double($0.output.1) }
    }

    // MARK: Colours (2.6)

    /// One parsed value of a colour cell.
    enum CellValue: Equatable, CustomStringConvertible {
        /// A custom colour with its alpha.
        case srgb(UInt32, Double)
        /// White or black at an alpha.
        case grey(white: Bool, alpha: Double)
        /// An AppKit colour by name.
        case system(String)
        /// Another role.
        case role(String)
        /// The accent at an alpha.
        case accent(Double)
        /// "none" or "no edge".
        case none

        /// A readable form.
        var description: String {
            switch self {
            case .srgb(let hex, let alpha): "#" + String(hex, radix: 16, uppercase: true) + (alpha < 1 ? " \(alpha)" : "")
            case .grey(let white, let alpha): (white ? "white " : "black ") + "\(alpha)"
            case .system(let name): name
            case .role(let name): "`\(name)`"
            case .accent(let alpha): "accent \(alpha)"
            case .none: "none"
            }
        }
    }

    /// The values of the four columns of a row, in each column in the order the cell writes them, with "same" read as
    /// that mode's standard value (2.6.1) and "the light fill", "fill as light", "as dark" and bare percentages read as
    /// the values they repeat.
    static func columns(of row: [String]) -> [[CellValue]] {
        var columns: [[CellValue]] = []
        for index in 1...4 {
            let cell = row[index]
            let lower = cell.lowercased()
            if lower == "same" || lower.hasPrefix("same") {
                let source = lower.contains("as dark") ? 1 : [0, 0, 0, 1][index - 1]
                columns.append(columns[source])
                continue
            }
            var values = values(of: cell)
            if lower.hasPrefix("fill as light") {
                values.insert(columns[0][0], at: 0)
            } else if lower.hasPrefix("fill as dark") {
                values.insert(columns[1][0], at: 0)
            } else if lower.contains("the light fill") {
                values = columns[0] + values
            } else if lower.contains("the dark fill") {
                values = columns[1] + values
            }
            if lower.contains("ic edge") || lower.contains("with the edge") {
                values.append(.role("hairline"))
            }
            let standard = index >= 3 ? columns[[0, 0, 0, 1][index - 1]] : []
            if let bare = cell.firstMatch(of: /^(\d+(?:\.\d+)?)%; bar (\d+(?:\.\d+)?)%/), let fill = Double(bare.output.1), let bar = Double(bare.output.2),
                case .srgb(let hex, _) = standard.first ?? .none, case .srgb(let barHex, _) = standard.dropFirst().first ?? .none
            {
                values = [.srgb(hex, fill / 100), .srgb(barHex, bar / 100)]
            }
            columns.append(values)
        }
        return columns
    }

    /// The values a cell writes, without "renders" results and review stand-ins.
    static func values(of cell: String) -> [CellValue] {
        var text = cell.replacing(/renders? (?:about )?#[0-9A-Fa-f]{6}/, with: " ")
        text = text.replacing(/\[#[0-9A-Fa-f]{6}(?:, #[0-9A-Fa-f]{6})?\]/, with: " ")
        var found: [(String.Index, CellValue)] = []
        for match in text.matches(of: /(?:\d+(?:\.\d+)? pt )?(#[0-9A-Fa-f]{6}|white|black)(?: (\d+(?:\.\d+)?)%)?/) {
            let colour = String(match.output.1), alpha = match.output.2.flatMap { Double($0) }.map { $0 / 100 }
            if colour.hasPrefix("#"), let hex = UInt32(colour.dropFirst(), radix: 16) {
                found.append((match.range.lowerBound, .srgb(hex, alpha ?? 1)))
            } else if let alpha {
                found.append((match.range.lowerBound, .grey(white: colour == "white", alpha: alpha)))
            }
        }
        for match in text.matches(of: /`([A-Za-z]+)`(?: (\d+(?:\.\d+)?)%)?/) {
            let name = String(match.output.1)
            if name == "accent", let alpha = match.output.2.flatMap({ Double($0) }) {
                found.append((match.range.lowerBound, .accent(alpha / 100)))
            } else if name.hasSuffix("Color") || name.hasSuffix("Fill") || name.hasPrefix("system") {
                found.append((match.range.lowerBound, .system(name)))
            } else if ["accent", "hairline"].contains(name), !text.contains("IC edge"), !text.contains("over `") {
                found.append((match.range.lowerBound, .role(name)))
            }
        }
        if let none = text.range(of: "no edge") {
            found.append((none.lowerBound, .none))
        }
        return found.sorted { $0.0 < $1.0 }.map(\.1)
    }

    /// A code value as a cell value.
    static func cellValue(_ value: ColourValue?) -> CellValue {
        switch value {
        case .none: return .none
        case .some(.srgb(let srgb)):
            if srgb.red == 1, srgb.green == 1, srgb.blue == 1, srgb.alpha < 1 {
                return .grey(white: true, alpha: Double(srgb.alpha))
            }
            if srgb.red == 0, srgb.green == 0, srgb.blue == 0, srgb.alpha < 1 {
                return .grey(white: false, alpha: Double(srgb.alpha))
            }
            return .srgb(srgb.hex, Double(srgb.alpha))
        case .some(.system(let system)): return .system(appKitName(system))
        case .some(.role(let role)): return .role(role.rawValue)
        case .some(.accent(let alpha)): return .accent(Double(alpha))
        }
    }

    /// The AppKit name of a system colour as 2.6 writes it.
    static func appKitName(_ system: SystemColour) -> String {
        switch system {
        case .tertiarySystemFill, .quaternarySystemFill, .systemRed, .systemOrange, .systemGreen, .systemBlue, .systemIndigo: system.rawValue
        default: system.rawValue + "Color"
        }
    }

    /// A theme value as a cell value.
    static func cellValue(_ colour: ThemeColour?) -> CellValue {
        guard let colour else {
            return .none
        }
        return cellValue(.srgb(colour.value))
    }

    /// Whether two cell values are the same, alphas compared to a tenth of a percent.
    static func same(_ a: CellValue, _ b: CellValue) -> Bool {
        switch (a, b) {
        case (.srgb(let x, let p), .srgb(let y, let q)): x == y && abs(p - q) < 0.001
        case (.grey(let x, let p), .grey(let y, let q)): x == y && abs(p - q) < 0.001
        case (.accent(let p), .accent(let q)): abs(p - q) < 0.001
        default: a == b
        }
    }

    /// The roles a row names in its first column, with 2.6.16's aliases left out and the roles the tables state inside
    /// a cell ("with a 1 pt `hairline` IC edge") added after their fill.
    static func rowRoles(_ row: [String]) -> [String] {
        let aliases: Set<String> = ["card", "notEncryptedBadgeFill", "codeBlockText", "placeholderText"]
        var names = SpecTables.backticked(row[0]).filter { !aliases.contains($0) }
        let edges = ["notEncryptedBadge": "notEncryptedBadgeEdge", "localNoticeFill": "localNoticeEdge", "glyphTileFill": "glyphTileEdge"]
        if let first = names.first, let edge = edges[first] {
            names.append(edge)
        }
        return names
    }

    /// Every card role of 2.6.6 to 2.6.10 against its row, and every role of `ColourRole` in a row (2.6.11's
    /// `monogramText` excepted, which 2.6.11's prose gives as #FFFFFF in all four).
    static func cardColours(_ rows: [[String]]) -> [String] {
        var mismatches: [String] = []
        var seen: Set<String> = ["monogramText"]
        for row in rows where row.count >= 5 && row[0].hasPrefix("`") && !row[0].contains("[T]") {
            let roles = rowRoles(row)
            let columns = columns(of: row)
            for (position, name) in roles.enumerated() {
                seen.insert(name)
                if name == "cardShadow" {
                    continue
                }
                guard let role = ColourRole(rawValue: name) else {
                    mismatches.append("\(name): in the table, not in code")
                    continue
                }
                if role == .presenceAway {
                    // 2.6.10: "`presenceAway` has the same values" as `presenceOnline`, drawn as a ring.
                    if role.definition.values.contains(where: { $0 != .role(.presenceOnline) }) {
                        mismatches.append("presenceAway: not presenceOnline's values")
                    }
                    continue
                }
                if role == .accent {
                    // 2.6.7: `accent` resolves to `controlAccentColor`; the four values are the asset colour macOS returns
                    // while the person's accent is Multicolor.
                    if role.definition.values.contains(where: { $0 != .system(.controlAccent) }) {
                        mismatches.append("accent: not controlAccentColor")
                    }
                    // The asset values, which renders pin (`AccentSource.multicolor`), are the row's four.
                    for (column, values) in columns.enumerated() {
                        let code = cellValue(.srgb(AccentSource.multicolorValues.all[column]))
                        let expected = position < values.count ? values[position] : .none
                        if !same(code, expected) {
                            mismatches.append("accent's asset value, column \(column + 1): \(code) against \(expected) (\(row[column + 1]))")
                        }
                    }
                    continue
                }
                for (column, values) in columns.enumerated() {
                    let code = cellValue(role.definition.values[column])
                    let expected = position < values.count ? values[position] : .none
                    if !same(code, expected) {
                        mismatches.append("\(name) column \(column + 1): \(code) against \(expected) (\(row[column + 1]))")
                    }
                }
            }
        }
        for role in ColourRole.allCases where !seen.contains(role.rawValue) {
            mismatches.append("\(role.rawValue): in code, not in the tables")
        }
        let white = SRGBValue(hex: 0xFFFFFF)
        if ColourRole.monogramText.definition.values.contains(where: { $0 != .srgb(white) }) {
            mismatches.append("monogramText: not #FFFFFF in all four")
        }
        return mismatches
    }

    /// The theme's [T] colour roles in `theme` against 2.6.3's and 2.6.5's rows (and the tab underline and jump flash
    /// of 2.6.7 and 2.6.8), with the roles a cell states inside another's ("on `listSelected`", "a 1 pt edge") read
    /// from their places.
    static func themeColours(_ rows: [[String]], theme: FabricTheme) -> [String] {
        var mismatches: [String] = []
        var seen: Set<String> = []
        let onSelected = ["presenceOnTheme": "presenceOnThemeOnSelected", "listPresence": "listPresenceOnSelected", "listFailure": "listFailureOnSelected"]
        for row in rows where row.count >= 5 && row[0].contains("[T]") {
            let roles = rowRoles(row)
            if roles == ["listWash"] || roles == ["listMuted"] {
                seen.insert(roles[0])
                continue
            }
            let columns = columns(of: row)
            for (position, name) in roles.enumerated() {
                seen.insert(name)
                guard let role = ThemeColourRole(rawValue: name) else {
                    mismatches.append("\(name): in the table, not in the theme")
                    continue
                }
                let values = theme.colours[role]
                for (column, cell) in columns.enumerated() {
                    let code = cellValue(values.all[column])
                    var expected = position < cell.count ? cell[position] : .none
                    if name == "listTile" || name == "railTileSelected" {
                        expected = cell.first ?? .none
                    }
                    if !same(code, expected) {
                        mismatches.append("\(name) column \(column + 1): \(code) against \(expected) (\(row[column + 1]))")
                    }
                }
                if let selected = onSelected[name], let selectedRole = ThemeColourRole(rawValue: selected) {
                    seen.insert(selected)
                    let selectedValues = theme.colours[selectedRole]
                    for column in [0, 2] where columns[column].count > 1 && !same(cellValue(selectedValues.all[column]), columns[column][1]) {
                        mismatches.append("\(selected) column \(column + 1): \(cellValue(selectedValues.all[column])) against \(columns[column][1])")
                    }
                }
            }
        }
        seen.formUnion(["railTileSelectedEdge", "listTileEdge"])
        for role in ThemeColourRole.allCases where !seen.contains(role.rawValue) {
            mismatches.append("\(role.rawValue): in the theme, not in the tables")
        }
        return mismatches
    }

    // MARK: Symbols and motion (2.8, 2.10)

    /// The symbol names of 2.8's second column against `SymbolName`, both ways.
    static func symbols(_ rows: [[String]]) -> [String] {
        // The Media row names the colour role `mediaDim` in its symbol column ("white on `mediaDim`"); it is no symbol.
        let table = Set(rows.filter { $0.count >= 4 }.flatMap { SpecTables.backticked($0[1]) }.filter { $0 != "mediaDim" })
        let code = Set(SymbolName.allCases.map(\.rawValue))
        return table.subtracting(code).sorted().map { "\($0): in the table, not in code" } + code.subtracting(table).sorted().map { "\($0): in code, not in the table" }
    }

    /// The motion tokens of 2.10's first table: each one's seconds.
    static func motion(_ rows: [[String]]) -> [String] {
        var mismatches: [String] = []
        var seen: Set<String> = []
        for row in rows where row.count >= 2 {
            guard let name = SpecTables.backticked(row[0]).first, let seconds = row[1].firstMatch(of: /(\d+(?:\.\d+)?) s\b/).flatMap({ Double($0.output.1) }) else {
                continue
            }
            seen.insert(name)
            guard let token = MotionToken(rawValue: name) else {
                mismatches.append("\(name): in the table, not in code")
                continue
            }
            if token.seconds != seconds {
                mismatches.append("\(name): \(token.seconds) against \(seconds)")
            }
        }
        for token in MotionToken.allCases where !seen.contains(token.rawValue) {
            mismatches.append("\(token.rawValue): in code, not in the table")
        }
        return mismatches
    }
}
