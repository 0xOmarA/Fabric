import FabricPresentation
import FabricUI
import Foundation
import Testing

/// A sentence that sends someone to a pane of Fabric's Settings spells the pane as its own title reads: "Settings ›" is
/// followed by exactly the title of a pane of the list (or the account rows' "Accounts"), the case of every letter
/// included, so "Settings › Privacy & Security" fails where the pane reads "Privacy & security". macOS's own panes
/// ("System Settings › Privacy & Security") are left alone. The titles come from the pane list itself
/// (`SettingsPaneKind.allCases`, `SettingsCopy.title`), so a renamed pane is checked against its new name.
struct SettingsPaneNamesTests {
    /// The repository root, from this file's location (`Tests/FabricUITests/Forms/`).
    static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    /// Every "Settings › …" in the string catalogue and in the string literals of `Sources/` names a pane by its title.
    @Test func everySentenceNamesAPaneByItsTitle() throws {
        // Arrange
        let titles = SettingsPaneKind.allCases.map(SettingsCopy.title) + [SettingsCopy.accounts]
        let catalogue = try String(contentsOf: Self.root.appending(path: "Localization/en.strings"), encoding: .utf8)
        let sources = try Self.swiftFiles(under: Self.root.appending(path: "Sources"))

        // Act
        var strings = Self.quoted(in: catalogue).map { ("Localization/en.strings", $0) }
        for file in sources {
            let text = try String(contentsOf: file, encoding: .utf8)
            let code = text.split(separator: "\n", omittingEmptySubsequences: false).filter { line in
                let trimmed = line.drop { $0 == " " }
                return !trimmed.hasPrefix("//") && !trimmed.hasPrefix("*") && !trimmed.hasPrefix("/*")
            }.joined(separator: "\n")
            strings += Self.quoted(in: code).map { (file.path.replacingOccurrences(of: Self.root.path + "/", with: ""), $0) }
        }
        let wrong = strings.flatMap { place, string in
            Self.paneNames(in: string).filter { named in !titles.contains { Self.names(named, $0) } }.map { "\(place): “…Settings › \($0.prefix(40))…”" }
        }

        // Assert
        #expect(titles.contains("Privacy & security"))
        #expect(wrong.isEmpty, "sentences that name no pane by its title: \(wrong)")
    }

    /// The text after each "Settings › " that is not "System Settings › ".
    static func paneNames(in string: String) -> [Substring] {
        var names: [Substring] = []
        var rest = string[...]
        while let found = rest.range(of: "Settings › ") {
            let before = rest[..<found.lowerBound]
            if !before.hasSuffix("System ") {
                names.append(rest[found.upperBound...])
            }
            rest = rest[found.upperBound...]
        }
        return names
    }

    /// Whether `named` (the text after "Settings › ") starts with `title` and the pane's name ends there.
    static func names(_ named: Substring, _ title: String) -> Bool {
        guard named.hasPrefix(title) else {
            return false
        }
        let after = named.dropFirst(title.count).first
        return after.map { !$0.isLetter } ?? true
    }

    /// The contents of the double-quoted strings in `text`.
    static func quoted(in text: String) -> [String] {
        var strings: [String] = []
        var current: String?
        var escaped = false
        for character in text {
            if var open = current {
                if escaped {
                    escaped = false
                    open.append(character)
                    current = open
                } else if character == "\\" {
                    escaped = true
                    current = open
                } else if character == "\"" {
                    strings.append(open)
                    current = nil
                } else if character == "\n" {
                    current = nil
                } else {
                    open.append(character)
                    current = open
                }
            } else if character == "\"" {
                current = ""
            }
        }
        return strings
    }

    /// The Swift files under `folder`.
    static func swiftFiles(under folder: URL) throws -> [URL] {
        let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)
        return (walker?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "swift" }
    }
}
