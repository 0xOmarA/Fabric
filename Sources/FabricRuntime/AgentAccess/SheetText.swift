/// Text Fabric did not write, made safe to draw (agent access 4.5): the declared `clientInfo` name, an unsigned client's
/// executable path, a signed bundle's display name and the file step's File and Folder rows come from outside Fabric,
/// so before any sheet, notice or Settings row draws one it passes through here.
///
/// The bidirectional controls (U+202A to U+202E, U+2066 to U+2069, U+200E, U+200F, U+061C) are removed, so
/// `/Users/me/bin/‮edoc` cannot read backwards; every other control character, newline, tab and line or paragraph
/// separator is shown as a visible `⟨U+000A⟩` escape, so a declared name cannot add a fake second line; and the result
/// is capped, cut in the middle with "…" so a path keeps its start and its file name. Both roles read this one
/// definition (CR-W12-51).
///
/// ```swift
/// let line = SheetText.name(declared)      // at most 64 characters
/// let path = SheetText.path(executable)    // at most 256 characters
/// ```
package enum SheetText {
    /// The most characters of a name.
    package static let nameLimit = 64
    /// The most characters of a path.
    package static let pathLimit = 256

    /// The bidirectional controls that are removed.
    static let bidirectionalControls: Set<UInt32> = [0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068, 0x2069, 0x200E, 0x200F, 0x061C]

    /// A name (a declared or display name), escaped and capped at `nameLimit` characters.
    package static func name(_ text: String) -> String {
        capped(escaped(text), limit: nameLimit)
    }

    /// A path (an executable, a file or a folder), escaped and capped at `pathLimit` characters.
    package static func path(_ text: String) -> String {
        capped(escaped(text), limit: pathLimit)
    }

    /// The most characters of a path in a list row.
    package static let shortPathLimit = 48

    /// A path in a list row (agent access 16: the apps list tells two unsigned programs apart by where they live):
    /// escaped, the home folder written `~`, and capped at `shortPathLimit` characters, cut in the middle so the file
    /// name stays.
    package static func shortPath(_ text: String, home: String) -> String {
        var shown = escaped(text)
        let folder = home.hasSuffix("/") ? String(home.dropLast()) : home
        if !folder.isEmpty, shown == folder || shown.hasPrefix(folder + "/") {
            shown = "~" + shown.dropFirst(folder.count)
        }
        return capped(shown, limit: shortPathLimit)
    }

    /// `text` without bidirectional controls and with every other control shown as an escape.
    static func escaped(_ text: String) -> String {
        var result = ""
        for scalar in text.unicodeScalars {
            if bidirectionalControls.contains(scalar.value) {
                continue
            }
            switch scalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator:
                result += "⟨U+" + hex(scalar.value) + "⟩"
            default:
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    /// `text` cut in the middle with "…" so it has at most `limit` characters, keeping its start and its end.
    static func capped(_ text: String, limit: Int) -> String {
        guard text.count > limit else {
            return text
        }
        let kept = limit - 1
        let head = kept / 2
        let tail = kept - head
        return String(text.prefix(head)) + "…" + String(text.suffix(tail))
    }

    /// At least four upper-case hex digits of `value`.
    private static func hex(_ value: UInt32) -> String {
        let digits = String(value, radix: 16, uppercase: true)
        return String(repeating: "0", count: max(0, 4 - digits.count)) + digits
    }
}
