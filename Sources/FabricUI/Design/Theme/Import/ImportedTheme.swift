internal import FabricJSON
internal import Foundation

/// A theme a person made and brought in as a JSON file (the owner's decision of 2026-11-17; DESIGN.md 2.7.6): a name, an
/// optional author, and a palette for light, for dark or for both, each a map from role names to colours. A role a
/// palette leaves out, and every appearance the theme gives no palette for, keep Fabric's own colours. Nothing in a theme
/// runs, loads or points anywhere: it is names and colours.
///
/// ```swift
/// let reading = ThemeFile.read(bytes)              // the theme, or each problem by line
/// let failures = ThemeContrast.failures(of: theme) // pairs under 2.6.12's floors, each with its nearest passing colour
/// let text = theme.json()                          // the same file back
/// ```
nonisolated package struct ImportedTheme: Sendable, Equatable {
    /// The `$schema` a theme file names: the schema Fabric publishes in the repository
    /// (`docs/design/themes/fabric-theme-1.schema.json`) and in Help, under the same identifier. Fabric never fetches it.
    package static let schemaIdentifier = "fabric-theme-1"
    /// The version of the theme file this Fabric reads.
    package static let version = 1

    /// The theme's name, as Appearance lists it.
    package let name: String
    /// Who made it, when the file says.
    package let author: String?
    /// The palettes the theme gives, by appearance.
    package let palettes: [ThemeAppearance: ThemePalette]
    /// The colours Fabric moved to their nearest passing value when the person chose so, as the file was checked.
    package let adjustments: [ThemeAdjustment]

    /// A theme of its parts.
    package init(name: String, author: String?, palettes: [ThemeAppearance: ThemePalette], adjustments: [ThemeAdjustment] = []) {
        self.name = name
        self.author = author
        self.palettes = palettes
        self.adjustments = adjustments
    }

    /// The theme written as its file: keys and roles in a fixed order, colours in uppercase hex, alpha only when the
    /// colour has one, two spaces of indent. Reading it gives the same theme back, and writing that gives the same text.
    package func json() -> String {
        var lines = ["{", "  \"$schema\": \(Self.quoted(Self.schemaIdentifier)),", "  \"version\": \(Self.version),", "  \"name\": \(Self.quoted(name))"]
        if let author {
            lines[lines.count - 1] += ","
            lines.append("  \"author\": \(Self.quoted(author))")
        }
        for appearance in ThemeAppearance.allCases {
            guard let palette = palettes[appearance] else {
                continue
            }
            lines[lines.count - 1] += ","
            lines.append("  \"\(appearance.rawValue)\": {")
            let roles = palette.colours.keys.sorted()
            for (index, role) in roles.enumerated() {
                let colour = palette.colours[role].map(ThemeColourText.text) ?? ""
                lines.append("    \(Self.quoted(role)): \(Self.quoted(colour))" + (index < roles.count - 1 ? "," : ""))
            }
            lines.append("  }")
        }
        if !adjustments.isEmpty {
            lines[lines.count - 1] += ","
            lines.append("  \"adjusted\": [")
            for (index, adjustment) in adjustments.enumerated() {
                let entry = "{\"palette\": \(Self.quoted(adjustment.appearance.rawValue)), \"role\": \(Self.quoted(adjustment.role)), "
                    + "\"from\": \(Self.quoted(ThemeColourText.text(adjustment.from)))}"
                lines.append("    " + entry + (index < adjustments.count - 1 ? "," : ""))
            }
            lines.append("  ]")
        }
        lines.append("}")
        return lines.joined(separator: "\n") + "\n"
    }

    /// `text` as a JSON string: quotes and backslashes escaped; a theme's text holds no control character (`ThemeFile`
    /// refuses one), so nothing else needs escaping.
    static func quoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}

/// The appearances a theme can give a palette for. Increase Contrast is not one: it keeps Fabric's own colours.
nonisolated package enum ThemeAppearance: String, CaseIterable, Sendable, Hashable {
    /// Light.
    case light
    /// Dark.
    case dark

    /// The design appearance the palette paints.
    package var appearance: DesignAppearance {
        switch self {
        case .light: .light
        case .dark: .dark
        }
    }
}

/// One palette of a theme: colours by role name, every name one a theme may set (`ThemeRoleCatalog`).
nonisolated package struct ThemePalette: Sendable, Equatable {
    /// The colours, by role name.
    package var colours: [String: SRGBValue]

    /// A palette of `colours`.
    package init(_ colours: [String: SRGBValue]) {
        self.colours = colours
    }
}

/// A colour Fabric moved to its nearest passing value because the person chose so (2.6.12's floors; 2.7.6).
nonisolated package struct ThemeAdjustment: Sendable, Equatable {
    /// The palette.
    package let appearance: ThemeAppearance
    /// The role.
    package let role: String
    /// The colour the file gave.
    package let from: SRGBValue

    /// An adjustment of its parts.
    package init(appearance: ThemeAppearance, role: String, from: SRGBValue) {
        self.appearance = appearance
        self.role = role
        self.from = from
    }
}

/// A colour as a theme file writes it: `#RRGGBB`, or `#RRGGBBAA` when it is translucent.
nonisolated package enum ThemeColourText {
    /// The colour of `text`, or nil when it is not written so.
    package static func colour(_ text: String) -> SRGBValue? {
        let digits = Array(text.utf8)
        guard digits.first == UInt8(ascii: "#"), digits.count == 7 || digits.count == 9 else {
            return nil
        }
        var bytes: [CGFloat] = []
        var index = 1
        while index < digits.count {
            guard let high = nibble(digits[index]), let low = nibble(digits[index + 1]) else {
                return nil
            }
            bytes.append(CGFloat(high * 16 + low) / 255)
            index += 2
        }
        return SRGBValue(red: bytes[0], green: bytes[1], blue: bytes[2], alpha: bytes.count == 4 ? bytes[3] : 1)
    }

    /// `colour` as the file writes it.
    package static func text(_ colour: SRGBValue) -> String {
        let alpha = UInt32((min(max(colour.alpha, 0), 1) * 255).rounded())
        let base = "#" + hex(colour.hex, digits: 6)
        return alpha == 255 ? base : base + hex(alpha, digits: 2)
    }

    /// `value` in uppercase hex, padded with zeros to `digits`.
    private static func hex(_ value: UInt32, digits: Int) -> String {
        let text = String(value, radix: 16, uppercase: true)
        return String(repeating: "0", count: max(0, digits - text.count)) + text
    }

    /// The value of one hex digit.
    private static func nibble(_ digit: UInt8) -> Int? {
        switch digit {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): Int(digit - UInt8(ascii: "0"))
        case UInt8(ascii: "A")...UInt8(ascii: "F"): Int(digit - UInt8(ascii: "A")) + 10
        case UInt8(ascii: "a")...UInt8(ascii: "f"): Int(digit - UInt8(ascii: "a")) + 10
        default: nil
        }
    }
}
