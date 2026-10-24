import AppKit
import FabricUI
import Foundation

/// Compares Fabric's tokens with the rows of DESIGN.md's tables; each function returns one line per mismatch.
@MainActor
enum TokenComparison {
    /// 2.2: every role's size, weight, × s, design and line limit; every table role exists in code and every code role
    /// in the table (the selected details tab is the table's "the selected tab 11 semibold").
    static func fonts(_ rows: [[String]]) -> [String] {
        var mismatches: [String] = []
        var seen: Set<String> = []
        for row in rows where row.count >= 3 {
            let names = SpecTables.backticked(row[0])
            guard let first = names.first else {
                continue
            }
            if first == "monogram" {
                seen.insert(first)
                if FabricFont.monogramShare != 0.47 || !row[1].contains("47 percent") || !row[1].contains("semibold") {
                    mismatches.append("monogram: \(row[1])")
                }
                continue
            }
            let parts = row[1].components(separatedBy: " / ")
            for (index, name) in names.enumerated() {
                seen.insert(name)
                guard let role = TextRole(rawValue: name) else {
                    mismatches.append("\(name): in the table, not in code")
                    continue
                }
                let cell = index < parts.count ? parts[index] : row[1]
                mismatches += compare(role, cell: cell, scaled: row[2] == "yes")
                if row.count >= 4 {
                    mismatches += compareColour(role, cell: row[3])
                }
            }
            if first == "detailsTab", let selected = row[1].components(separatedBy: "the selected tab ").last {
                seen.insert(TextRole.detailsTabSelected.rawValue)
                mismatches += compare(.detailsTabSelected, cell: selected, scaled: row[2] == "yes")
                if row.count >= 4, let selectedColour = row[3].components(separatedBy: "selected ").last {
                    mismatches += compareColour(.detailsTabSelected, cell: selectedColour)
                }
            }
        }
        for role in TextRole.allCases where !seen.contains(role.rawValue) {
            mismatches.append("\(role.rawValue): in code, not in the table")
        }
        return mismatches
    }

    /// A role's colour against its colour cell: the cell's first backticked role, or, where the cell names two by
    /// context ("x or y"), one of them; a cell naming no role in backticks (the card text roles, emoji) is not checked.
    private static func compareColour(_ role: TextRole, cell: String) -> [String] {
        let spelling: String
        switch role.colour {
        case .label: spelling = "labelColor"
        case .secondaryLabel: spelling = "secondaryLabelColor"
        case .tertiaryLabel: spelling = "tertiaryLabelColor"
        default: spelling = role.colour.rawValue
        }
        let named = SpecTables.backticked(cell.components(separatedBy: ";").first ?? cell)
        guard let first = named.first else {
            return []
        }
        let allowed = cell.contains(" or ") ? named : [first]
        return allowed.contains(spelling) ? [] : ["\(role.rawValue): colour \(spelling) against \(cell)"]
    }

    /// One role against its cell.
    private static func compare(_ role: TextRole, cell: String, scaled: Bool) -> [String] {
        var mismatches: [String] = []
        let style = role.style
        guard let match = cell.firstMatch(of: /(\d+(?:\.\d+)?)\s+(regular|medium|semibold|bold|heavy)/), let size = Double(match.output.1) else {
            return ["\(role.rawValue): no size and weight in \(cell)"]
        }
        if Double(style.pointSize) != size || style.weight.rawValue != String(match.output.2) {
            mismatches.append("\(role.rawValue): \(style.pointSize) \(style.weight) against \(cell)")
        }
        if (style.scaling == .transcript) != scaled {
            mismatches.append("\(role.rawValue): scaling \(style.scaling) against × s \(scaled)")
        }
        let design: FontDesign = cell.contains("monospaced digits") ? .monospacedDigits : cell.contains("monospaced") ? .monospaced : .standard
        if style.design != design {
            mismatches.append("\(role.rawValue): design \(style.design) against \(cell)")
        }
        let words = ["one": 1, "two": 2, "three": 3]
        let lines: LineLimit = cell.firstMatch(of: /(one|two|three) lines?/).flatMap { words[String($0.output.1)] }.map(LineLimit.atMost) ?? .unlimited
        if style.lines != lines {
            mismatches.append("\(role.rawValue): lines \(style.lines) against \(cell)")
        }
        return mismatches
    }

    /// 2.3 to 2.5: one-number tokens, pairs, sizes and the rows with several numbers.
    static func metrics(spacing: [[String]], radii: [[String]], sizes: [[String]]) -> [String] {
        var mismatches: [String] = []
        var checked: Set<String> = []
        func expect(_ token: MetricToken, _ value: Double, scaled: Bool? = nil, row: String) {
            checked.insert(token.rawValue)
            if Double(FabricMetric[token]) != value {
                mismatches.append("\(token.rawValue): \(FabricMetric[token]) against \(value) in \(row)")
            }
            if let scaled, (token.definition.scaling == .transcript) != scaled {
                mismatches.append("\(token.rawValue): scaling \(token.definition.scaling) against × s \(scaled)")
            }
        }
        for row in spacing where row.count >= 3 {
            let names = SpecTables.backticked(row[0])
            let numbers = SpecTables.numbers(row[1])
            let scaled = row[2] == "yes"
            if names == ["space2", "space32"] {
                for value in numbers {
                    guard let token = MetricToken(rawValue: "space\(Int(value))") else {
                        mismatches.append("space\(Int(value)): in the table, not in code")
                        continue
                    }
                    expect(token, value, scaled: scaled, row: row[0])
                }
                continue
            }
            for (index, name) in names.enumerated() {
                guard let token = MetricToken(rawValue: name), index < numbers.count else {
                    mismatches.append("\(name): in the table, not in code")
                    continue
                }
                expect(token, numbers[index], scaled: scaled, row: row[0])
            }
        }
        for row in radii where row.count >= 2 {
            guard let name = SpecTables.backticked(row[0]).first, name != "pollCapsule" else {
                continue
            }
            guard let token = MetricToken(rawValue: name), let value = SpecTables.numbers(row[1]).first else {
                mismatches.append("\(name): in the table, not in code")
                continue
            }
            expect(token, value, scaled: name == "bubbleRadius" ? true : nil, row: row[0])
        }
        let byName = Dictionary(sizes.compactMap { row in SpecTables.backticked(row[0]).first.map { ($0, row) } }) { first, _ in first }
        func numbers(_ name: String) -> [Double] {
            guard let row = byName[name] else {
                return []
            }
            return SpecTables.numbers(name == "toolbarRow" ? row[1] + "; " + row[2] : row[1])
        }
        func expectSize(_ token: SizeToken, _ values: ArraySlice<Double>) {
            checked.insert(token.rawValue)
            let size = FabricMetric[token]
            if Array(values.prefix(2)) != [Double(size.width), Double(size.height)] {
                mismatches.append("\(token.rawValue): \(size) against \(Array(values))")
            }
        }
        let windows = numbers("windowDefault")
        expectSize(.windowDefault, windows.prefix(2))
        expectSize(.windowMinimum, windows.dropFirst(2))
        expectSize(.pinnedTile, numbers("pinnedTile")[...])
        expectSize(.draftPreview, numbers("draftPreview")[...])
        expectSize(.attributionPanel, numbers("attributionPanel")[...])
        expectSize(.callSelfView, numbers("callSelfView")[...])
        let multi: [(String, [MetricToken?])] = [
            ("sidebarWidth", [.sidebarWidth, .sidebarWidthMinimum, .sidebarWidthMaximum, .sidebarWidthNarrow]),
            ("inspectorWidth", [.inspectorWidth, .inspectorWidthMinimum, .inspectorWidthMaximum]),
            ("toolbarRow", [.toolbarRow, .toolbarButton]),
            ("toolbarButton", [.toolbarButton]),
            ("composerFieldHeight", [.composerFieldHeight, nil, .composerFieldMaximum]),
            ("rowHeight", [.rowHeight, .rowHeightCompact]),
            ("rowAvatar", [.rowAvatar, .rowAvatarCompact]),
            ("titleChipAvatar", [.titleChipAvatar, .titleChipCapsule]),
            ("detailsAvatar", [.detailsAvatar, .detailsComposite]),
            ("pickerCapsule", [.pickerCapsule, .pickerCircle, .pickerPitch]),
            ("attributionPanel", [nil, nil, .attributionGlyphCircle, .attributionAvatar]),
            ("avatarBadge", [nil, .avatarBadgeMinimum, .avatarBadgeRing]),
            ("pollOptionHeight", [.pollOptionHeight, .pollOptionGap]),
            ("linkCardWidth", [.linkCardWidth, .linkCardFooter]),
            ("fileCardHeight", [.fileCardHeight, .fileCardThumbnail]),
            ("toFieldHeight", [.toFieldHeight, nil, .toFieldPlus]),
            ("searchFieldFrame", [nil, nil, nil, nil, .searchFieldHeight]),
        ]
        for (name, tokens) in multi {
            let values = numbers(name)
            for (index, token) in tokens.enumerated() {
                guard let token else {
                    continue
                }
                guard index < values.count else {
                    mismatches.append("\(name): no number \(index) for \(token.rawValue)")
                    continue
                }
                expect(token, values[index], row: name)
            }
        }
        if numbers("composerFieldHeight").count > 1, Int(numbers("composerFieldHeight")[1]) != FabricMetric.composerFieldMaximumLines {
            mismatches.append("composerFieldHeight: up to \(numbers("composerFieldHeight")[1]) lines, code \(FabricMetric.composerFieldMaximumLines)")
        }
        if numbers("pinnedMax").first.map(Int.init) != FabricMetric.pinnedMaximum {
            mismatches.append("pinnedMax: \(numbers("pinnedMax")) against \(FabricMetric.pinnedMaximum)")
        }
        if numbers("avatarBadge").first != Double(FabricMetric.avatarBadgeShare * 100) {
            mismatches.append("avatarBadge: \(numbers("avatarBadge")) against \(FabricMetric.avatarBadgeShare)")
        }
        let handled = Set(multi.map(\.0)) .union(["windowDefault", "pinnedTile", "draftPreview", "attributionPanel", "callSelfView", "pinnedMax", "avatarBadge"])
        for (name, row) in byName where !handled.contains(name) {
            guard let token = MetricToken(rawValue: name), let value = SpecTables.numbers(row[1]).first else {
                mismatches.append("\(name): in the table, not in code")
                continue
            }
            expect(token, value, row: name)
        }
        let unlisted: Set<String> = ["contentCardRadius"]
        for token in MetricToken.allCases where !checked.contains(token.rawValue) && !unlisted.contains(token.rawValue) {
            mismatches.append("\(token.rawValue): in code, not in the tables")
        }
        if FabricMetric.maxBubbleShare != 0.6 || FabricMetric.mediaBubbleBaseWidth != 300 || FabricMetric.mediaBubbleHeightRange != 120...360 {
            mismatches.append("2.3 bubble edges: maximum share, media width or media heights differ")
        }
        return mismatches
    }

    /// 2.6: each role's four cells resolved and compared with the code's role in the same appearance.
    static func colours(_ rows: [[String]]) -> [String] {
        var mismatches: [String] = []
        var seen: Set<String> = []
        let notColours: Set<String> = [
            "bubblePending", "editDim", "historyFaded", "selection", "panelBackground", "cardFooter", "cardText", "tapbackGlyphs", "compositeBacking",
        ]
        let appearances = DesignAppearance.allCases
        for row in rows where row.count >= 5 {
            let names = SpecTables.backticked(row[0])
            guard let first = names.first else {
                continue
            }
            if notColours.contains(first) {
                seen.insert(first)
                continue
            }
            for (part, name) in names.enumerated() {
                seen.insert(name)
                guard let role = ColourRole(rawValue: name) else {
                    mismatches.append("\(name): in the table, not in code")
                    continue
                }
                var columns: [SpecColour?] = []
                for (column, appearance) in appearances.enumerated() {
                    let cells = row[column + 1].components(separatedBy: " / ")
                    let cell = part < cells.count ? cells[part] : row[column + 1]
                    let expectedValue = SpecColour.parse(cell, columns: columns)
                    columns.append(expectedValue)
                    guard let expected = expectedValue else {
                        if name == "monogramTop", column == 0 || column == 2 {
                            continue
                        }
                        mismatches.append("\(name) \(appearance): cannot read \(cell)")
                        continue
                    }
                    let actual = FabricColor.resolved(role, in: appearance)
                    let value = expected.resolve(in: appearance)
                    if actual.deltaE(to: value) > 0.5 || abs(actual.alpha - value.alpha) > 0.01 {
                        mismatches.append("\(name) \(appearance): \(String(actual.hex, radix: 16)) a\(actual.alpha) against \(cell)")
                    }
                }
            }
        }
        let extras: Set<String> = [
            "label", "secondaryLabel", "tertiaryLabel", "accent", "white", "compositeBackingFaint", "compositeBackingSelected", "contentCardFill",
        ]
        for role in ColourRole.allCases where !seen.contains(role.rawValue) && !extras.contains(role.rawValue) {
            mismatches.append("\(role.rawValue): in code, not in the table")
        }
        let palette = FabricColor.roomMonogramPalette.map(\.rawValue)
        if palette != ["systemBlue", "systemPurple", "systemPink", "systemOrange", "systemGreen", "systemTeal", "systemIndigo", "systemBrown"] {
            mismatches.append("room monogram palette: \(palette)")
        }
        let opacities = OpacityRole.allCases.map { [$0.opacity(.standard), $0.opacity(.high)] }
        if opacities != [[0.6, 0.8], [0.5, 0.7], [0.5, 0.7]] {
            mismatches.append("opacity roles: \(opacities)")
        }
        return mismatches
    }

    /// 2.8: the symbol names of code and table agree, and each exists on this Mac.
    static func symbols(_ rows: [[String]]) -> [String] {
        var tableNames = Set(rows.filter { $0.count >= 2 }.flatMap { SpecTables.backticked($0[1]) }.filter { name in
            !name.contains("Color") && !name.hasPrefix("system") && !name.contains(":") && !name.contains(" ") && !name.hasPrefix(".")
                && name.first?.isLowercase == true
        })
        if let calls = rows.first(where: { $0.count >= 2 && $0[1].contains("`.fill` variants") }) {
            tableNames.formUnion(SpecTables.backticked(calls[1]).filter { !$0.hasPrefix(".") }.map { $0 + ".fill" })
        }
        let mentionedNotUsed: Set<String> = ["face.smiling.inverse"]
        let codeNames = Set(SymbolRole.allCases.map(\.name))
        var mismatches = codeNames.subtracting(tableNames).subtracting(["person.fill", "person.2.fill"]).map { "\($0): in code, not in the table" }
        mismatches += tableNames.subtracting(codeNames).subtracting(mentionedNotUsed).map { "\($0): in the table, not in code" }
        mismatches += codeNames.filter { NSImage(systemSymbolName: $0, accessibilityDescription: nil) == nil }.map { "\($0): no such symbol on this Mac" }
        let laugh = FabricFont.tapbackLaugh
        if laugh.pointSize != 7 || TapbackGlyphRenderer.pointSize != 15 || TapbackGlyphRenderer.glyphLift != 0.146 {
            mismatches.append("tapback glyph recipe: \(laugh.pointSize) pt laugh, \(TapbackGlyphRenderer.pointSize) pt symbols, lift \(TapbackGlyphRenderer.glyphLift)")
        }
        return mismatches.sorted()
    }

    /// 2.10: durations and springs.
    static func motion(_ rows: [[String]]) -> [String] {
        var mismatches: [String] = []
        for row in rows where row.count >= 2 {
            guard let name = SpecTables.backticked(row[0]).first, let token = MotionToken(rawValue: name) else {
                mismatches.append("\(row[0]): in the table, not in code")
                continue
            }
            let numbers = SpecTables.numbers(row[1])
            switch token.timing {
            case .curve(let duration):
                let expected: Double? = row[1].contains("`standard`") ? 0.25 : numbers.first
                if expected != duration {
                    mismatches.append("\(name): \(duration) s against \(row[1])")
                }
            case .spring(let spring):
                let expected = row[1].contains("`standard`, spring") ? [1, 300, 25] : Array(numbers.prefix(3))
                if expected != [Double(spring.mass), Double(spring.stiffness), Double(spring.damping)] {
                    mismatches.append("\(name): \(spring) against \(row[1])")
                }
            }
        }
        if FabricMotion.typingPhases != [0, 0.2, 0.4] || FabricMotion.overlayRiseDistance != 12 || FabricMotion.controlsIdle != 3
            || FabricMotion.tapbackFromScale != 0.6 || FabricMotion.receiveFromScale != 0.9 || FabricMotion.reducedTypingOpacity != 0.6
        {
            mismatches.append("motion constants differ from 2.10")
        }
        return mismatches
    }
}

/// A colour as one cell of DESIGN.md 2.6 states it.
enum SpecColour {
    /// A hex value.
    case hex(UInt32)
    /// An AppKit colour by its AppKit name, at an alpha.
    case system(String, CGFloat)
    /// White or black at an alpha.
    case grey(white: Bool, CGFloat)
    /// A ChatKit colour by name.
    case chatKit(String)
    /// Another role's value, in its high-contrast form when asked, at an alpha.
    case role(ColourRole, highContrast: Bool, CGFloat)
    /// Nothing.
    case clear

    /// Reads `cell`, given the cells to its left in `columns` (light, dark, high-contrast light): "same" repeats the
    /// cell to its left, "same as light" and "same as dark" the named column, a bare "45%" the left cell at that alpha.
    static func parse(_ cell: String, columns: [SpecColour?]) -> SpecColour? {
        let text = cell.trimmingCharacters(in: .whitespaces)
        let percent = text.firstMatch(of: /(\d+)%/).flatMap { Double($0.output.1) }.map { CGFloat($0) / 100 }
        let previous = columns.last ?? nil
        if text.hasPrefix("same as light") {
            return columns.first ?? nil
        }
        if text.hasPrefix("same as dark") {
            return columns.count > 1 ? columns[1] : nil
        }
        if text.hasPrefix("same") || text.firstMatch(of: /^\d+%$/) != nil {
            guard let percent, let previous else {
                return previous
            }
            return previous.withAlpha(percent)
        }
        if let hex = text.firstMatch(of: /#([0-9A-Fa-f]{6})/), text.hasPrefix("#") || text.hasPrefix("ChatKit") && !text.contains("(") {
            return UInt32(hex.output.1, radix: 16).map(SpecColour.hex)
        }
        if text.hasPrefix("clear") {
            return .clear
        }
        if text.hasPrefix("white") || text.hasPrefix("black") {
            return .grey(white: text.hasPrefix("white"), percent ?? 1)
        }
        guard let name = SpecTables.backticked(text).first else {
            return nil
        }
        if name.hasPrefix("CK") {
            return .chatKit(name)
        }
        let alpha = text.contains(" at ") ? percent ?? 1 : 1
        if let role = ColourRole(rawValue: name) {
            return .role(role, highContrast: text.contains("HC"), alpha)
        }
        if text.contains("blended") {
            return nil
        }
        return .system(name, alpha)
    }

    /// The same colour at another alpha.
    func withAlpha(_ alpha: CGFloat) -> SpecColour {
        switch self {
        case .system(let name, _): .system(name, alpha)
        case .grey(let white, _): .grey(white: white, alpha)
        case .role(let role, let highContrast, _): .role(role, highContrast: highContrast, alpha)
        case .hex, .chatKit, .clear: self
        }
    }

    /// The colour in `appearance`.
    @MainActor
    func resolve(in appearance: DesignAppearance) -> SRGBValue {
        switch self {
        case .hex(let value): return SRGBValue(hex: value)
        case .system(let name, let alpha):
            let base = SystemColour(rawValue: name.replacingOccurrences(of: "Color", with: "")).map { FabricColor.resolved(.appKit($0), in: appearance) }
                ?? SRGBValue(red: 1, green: 0, blue: 1)
            return SRGBValue(red: base.red, green: base.green, blue: base.blue, alpha: base.alpha * alpha)
        case .grey(let white, let alpha): return white ? .white(alpha: alpha) : .black(alpha: alpha)
        case .chatKit(let name):
            return ChatKitColour(rawValue: name).map { $0.value(in: appearance) } ?? SRGBValue(red: 1, green: 0, blue: 1)
        case .role(let role, let highContrast, let alpha):
            let target: DesignAppearance = highContrast ? (appearance.isDark ? .highContrastDark : .highContrastLight) : appearance
            let base = FabricColor.resolved(role, in: target)
            return SRGBValue(red: base.red, green: base.green, blue: base.blue, alpha: base.alpha * alpha)
        case .clear: return SRGBValue(red: 0, green: 0, blue: 0, alpha: 0)
        }
    }
}
