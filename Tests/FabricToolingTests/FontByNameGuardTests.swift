import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// No code makes a font by name but the font table (`FontTable.named`, which finds each system face once per process):
/// a font made by name asks Core Text to find the face, and the main thread of a test process was seen inside font
/// creation for four minutes (2026-11-13) when every view made its fonts by name on each request. Every font Fabric
/// draws with comes from `Typeface`, made once per face and size. The walk finds with `grep` every line under `Sources`
/// that names a font-by-name interface outside a comment and reports it by file and line:
///
/// - `CTFontCreateWithName` (and `CTFontCreateWithNameAndOptions`), `CTFontDescriptorCreateWithNameAndSize`;
/// - `NSFont(name:size:)`, `NSFontDescriptor(name:size:)`, a descriptor from raw attributes
///   (`NSFontDescriptor(fontAttributes:)`, `kCTFontNameAttribute`, `kCTFontFamilyNameAttribute`);
/// - a family lookup (`NSFontManager.font(withFamily:…)`, `NSFontDescriptor.withFamily(_:)`) and SwiftUI's
///   `Font.custom(_:size:)`.
@Suite(.scratchDirectory)
struct FontByNameGuardTests {
    /// The file that alone may make a font by name.
    static let fontTableFile = "Sources/FabricTextLayout/Style/FontTable.swift"
    /// What a line that makes a font by name contains, as `grep -E` reads it.
    static let byName =
        #"CTFontCreateWithName|CTFontDescriptorCreateWithNameAndSize|NSFont\(name:|NSFontDescriptor\(name:|NSFontDescriptor\(fontAttributes:|font\(withFamily:|\.withFamily\(|Font\.custom\(|kCTFontNameAttribute|kCTFontFamilyNameAttribute"#

    /// Every place under `root/Sources` that makes a font by name outside the font table, as `path:line: what`.
    static func fontsMadeByName(under root: URL) async throws -> [String] {
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/grep"), arguments: ["-rnE", "--include=*.swift", byName, "Sources"], currentDirectory: root)
        guard result.status <= 1 else {
            throw ToolingError.scratchSetupFailed("grep: \(result.standardError)")
        }
        let pattern = try Regex(byName)
        return result.standardOutput.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3, String(parts[0]) != fontTableFile else {
                return nil
            }
            let code = parts[2].components(separatedBy: "//").first ?? ""
            guard let found = code.firstMatch(of: pattern) else {
                return nil
            }
            return "\(parts[0]):\(parts[1]): \(code[found.range]) makes a font by name: ask Typeface for it"
        }
    }

    /// No source makes a font by name but the font table, and the table's one creation by name is still found, so the
    /// walk reads the sources it means to.
    @Test func noSourceMakesAFontByNameButTheFontTable() async throws {
        // Arrange
        let root = Tooling.repositoryRoot
        let table = try String(contentsOf: root.appending(path: Self.fontTableFile), encoding: .utf8)

        // Act
        let found = try await Self.fontsMadeByName(under: root)

        // Assert
        #expect(found == [], "\(found.joined(separator: "\n"))")
        #expect(table.contains("CTFontCreateWithName(name as CFString, size, nil)"))
    }

    /// A font made by name in each of the interfaces' forms is reported by file and line; the same names in a comment,
    /// and the font table's own creation by name, are not.
    @Test func plantedFontsMadeByNameAreReportedByFileAndLine() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "fonts")
        let planted = root.appending(path: "Sources/FabricUI/Planted", directoryHint: .isDirectory)
        let table = root.appending(path: Self.fontTableFile)
        try FileManager.default.createDirectory(at: planted, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: table.deletingLastPathComponent(), withIntermediateDirectories: true)
        let files = [
            "CoreTextNames.swift": """
                let title = CTFontCreateWithName("Lato-Black" as CFString, 18, nil)
                // CTFontCreateWithName in a comment is no font
                let options = CTFontCreateWithNameAndOptions("Lato-Bold" as CFString, 15, nil, [])
                let described = CTFontDescriptorCreateWithNameAndSize("Lato-Regular" as CFString, 15)
                let raw = CTFontDescriptorCreateWithAttributes([kCTFontNameAttribute: "Lato-Italic"] as CFDictionary)
                let family = [kCTFontFamilyNameAttribute: "Lato"]
                """,
            "AppKitNames.swift": """
                let body = NSFont(name: "Lato-Regular", size: 15)
                let descriptor = NSFontDescriptor(name: "Lato-Bold", size: 15)
                let attributed = NSFontDescriptor(fontAttributes: [.family: "Lato"])
                let managed = NSFontManager.shared.font(withFamily: "Lato", traits: [], weight: 5, size: 15)
                let lato = NSFont.systemFont(ofSize: 15).fontDescriptor.withFamily("Lato")
                let swiftUI = Font.custom("Lato-Black", size: 18)
                """,
        ]
        for (name, text) in files {
            try text.write(to: planted.appending(path: name), atomically: true, encoding: .utf8)
        }
        try "let monaco = CTFontCreateWithName(\"Monaco\" as CFString, 13, nil)\n".write(to: table, atomically: true, encoding: .utf8)

        // Act
        let found = try await Self.fontsMadeByName(under: root).map { $0.components(separatedBy: " makes").first ?? $0 }

        // Assert
        #expect(
            found.sorted() == [
                "Sources/FabricUI/Planted/AppKitNames.swift:1: NSFont(name:",
                "Sources/FabricUI/Planted/AppKitNames.swift:2: NSFontDescriptor(name:",
                "Sources/FabricUI/Planted/AppKitNames.swift:3: NSFontDescriptor(fontAttributes:",
                "Sources/FabricUI/Planted/AppKitNames.swift:4: font(withFamily:",
                "Sources/FabricUI/Planted/AppKitNames.swift:5: .withFamily(",
                "Sources/FabricUI/Planted/AppKitNames.swift:6: Font.custom(",
                "Sources/FabricUI/Planted/CoreTextNames.swift:1: CTFontCreateWithName",
                "Sources/FabricUI/Planted/CoreTextNames.swift:3: CTFontCreateWithName",
                "Sources/FabricUI/Planted/CoreTextNames.swift:4: CTFontDescriptorCreateWithNameAndSize",
                "Sources/FabricUI/Planted/CoreTextNames.swift:5: kCTFontNameAttribute",
                "Sources/FabricUI/Planted/CoreTextNames.swift:6: kCTFontFamilyNameAttribute",
            ], "\(found.joined(separator: "\n"))")
    }
}
