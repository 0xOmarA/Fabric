import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The small key files the generator writes into the modules that show only a few strings, from the lists in
/// `Localization/module-keys` (FabricNotify and FabricAgentRole depend on FabricStringsBase alone, so a new string for
/// the window rebuilds neither).
@Suite(.scratchDirectory)
struct StringsGeneratorModuleTests {
    /// A package-shaped scratch folder: `Localization/en.strings`, `Localization/module-keys/`, and `Sources/` with the
    /// given module folders.
    struct Layout {
        /// The scratch root.
        let root: URL

        /// The base strings.
        var strings: URL { root.appending(path: "Localization/en.strings") }
        /// The file of every key.
        var everyKey: URL { root.appending(path: "Sources/FabricStrings/Generated/L10n.generated.swift") }

        /// The list of `module`.
        func list(_ module: String) -> URL {
            root.appending(path: "Localization/module-keys/\(module).txt")
        }

        /// The generated file of `module`.
        func generated(_ module: String) -> URL {
            root.appending(path: "Sources/\(module)/Generated/L10n.generated.swift")
        }

        /// Runs the generator on this folder's strings.
        func generate(_ options: [String] = []) throws -> ChildResult {
            try StringsFixtures.runGenerator(input: strings, output: everyKey, options: options)
        }
    }

    /// Three strings, the second with an argument.
    private static let strings = """
        /* The first line. */
        "alpha" = "Alpha";

        /* A line naming someone. */
        /* @args who:user */
        "bravo" = "Bravo %1$@";

        /* The last line. */
        "charlie" = "Charlie";
        """

    /// A scratch layout with the three strings, a `FabricThing` module folder and the given lists by module.
    private func layout(lists: [String: String], modules: [String] = ["FabricThing"]) throws -> Layout {
        let root = try TestScratch.newFolder(named: "strings-modules")
        let layout = Layout(root: root)
        try FileManager.default.createDirectory(at: root.appending(path: "Localization/module-keys"), withIntermediateDirectories: true)
        for module in modules + ["FabricStrings"] {
            try FileManager.default.createDirectory(at: root.appending(path: "Sources/\(module)"), withIntermediateDirectories: true)
        }
        try Self.strings.write(to: layout.strings, atomically: true, encoding: .utf8)
        for (module, list) in lists {
            try list.write(to: layout.list(module), atomically: true, encoding: .utf8)
        }
        return layout
    }

    /// A module's file holds exactly the keys listed for it, internal to the module, with the same typed functions as
    /// the file of every key, which still holds every key.
    @Test func aModulesFileHoldsOnlyItsListedKeys() throws {
        // Arrange
        let layout = try layout(lists: ["FabricThing": "# what FabricThing shows\nbravo\ncharlie\n"])

        // Act
        let result = try layout.generate()
        let module = try String(contentsOf: layout.generated("FabricThing"), encoding: .utf8)
        let everyKey = try String(contentsOf: layout.everyKey, encoding: .utf8)

        // Assert
        #expect(result.status == 0, "\(result.output)")
        #expect(module.contains("internal import FabricStringsBase"))
        #expect(module.contains("\nenum L10nKey: String, CaseIterable, Sendable, L10nKeyed {"))
        #expect(module.contains("    case bravo\n") && module.contains("    case charlie\n"))
        #expect(!module.contains("alpha"))
        #expect(module.contains("    static func bravo(who: UserText, resolver: L10nResolver = .main) -> String {"))
        #expect(module.contains("        resolver.render(.bravo, arguments: [.user(who)])"))
        #expect(!module.contains("package "))
        #expect(everyKey.contains("package import FabricStringsBase"))
        #expect(["alpha", "bravo", "charlie"].allSatisfy { everyKey.contains("    case \($0)\n") })
        #expect(everyKey.contains("    package static func bravo(who: UserText, resolver: L10nResolver = .main) -> String {"))
    }

    /// One key list the generator must refuse, the reason it must name, and the line it names.
    struct BadList: Sendable, CustomTestStringConvertible {
        /// What is wrong with it.
        let name: String
        /// The module the list is for.
        let module: String
        /// The list's text.
        let contents: String
        /// The line of the list the diagnostic names.
        let line: Int
        /// The fragment of the diagnostic that names the reason.
        let reason: String

        /// The scenario, so a failing case names itself.
        var testDescription: String { name }
    }

    /// Lists that would let a module's file disagree with the strings file or with the module.
    private static let badLists: [BadList] = [
        BadList(name: "key the strings file lacks", module: "FabricThing", contents: "alpha\ndelta\n", line: 2, reason: "delta is not a key of the strings file"),
        BadList(name: "key listed twice", module: "FabricThing", contents: "alpha\nalpha\n", line: 2, reason: "alpha is listed twice"),
        BadList(name: "keys out of order", module: "FabricThing", contents: "charlie\nalpha\n", line: 2, reason: "out of alphabetical order"),
        BadList(name: "a line that is no key", module: "FabricThing", contents: "alpha beta\n", line: 1, reason: "is not a key"),
        BadList(name: "empty list", module: "FabricThing", contents: "# nothing\n", line: 1, reason: "the list has no keys"),
        BadList(name: "list for the file of every key", module: "FabricStrings", contents: "alpha\n", line: 1, reason: "FabricStrings holds every key"),
        BadList(name: "list for a module without a folder", module: "FabricGone", contents: "alpha\n", line: 1, reason: "there is no module FabricGone"),
    ]

    /// Every bad list stops generation with a diagnostic naming the list, the line and the reason, and nothing is
    /// written, neither the module's file nor the file of every key.
    @Test(arguments: badLists)
    func generatorRefusesABadList(_ bad: BadList) throws {
        // Arrange
        let layout = try layout(lists: [bad.module: bad.contents])

        // Act
        let result = try layout.generate()

        // Assert
        #expect(result.status == 1)
        #expect(result.output.contains("gen-strings: \(layout.list(bad.module).path()):\(bad.line): "), "\(result.output)")
        #expect(result.output.contains(bad.reason), "\(result.output)")
        #expect(!FileManager.default.fileExists(atPath: layout.everyKey.path()))
        #expect(!FileManager.default.fileExists(atPath: layout.generated(bad.module).path()))
    }

    /// `--check` fails on a module file edited by hand and on a module file whose list is gone, names each and changes
    /// neither; generating again rewrites the first and removes the second.
    @Test func checkCoversTheModuleFiles() throws {
        // Arrange
        let layout = try layout(lists: ["FabricThing": "alpha\n", "FabricOther": "charlie\n"], modules: ["FabricThing", "FabricOther"])
        let first = try layout.generate()
        let written = try String(contentsOf: layout.generated("FabricThing"), encoding: .utf8)
        let edited = written.replacingOccurrences(of: ".literal(\"Alpha\")", with: ".literal(\"Alpha!\")")
        try edited.write(to: layout.generated("FabricThing"), atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: layout.list("FabricOther"))

        // Act
        let check = try layout.generate(["--check"])
        let afterCheck = try String(contentsOf: layout.generated("FabricThing"), encoding: .utf8)
        let orphanKept = FileManager.default.fileExists(atPath: layout.generated("FabricOther").path())
        let regenerate = try layout.generate()

        // Assert
        #expect(first.status == 0, "\(first.output)")
        #expect(edited != written)
        #expect(check.status == 1)
        #expect(check.output.contains("\(layout.generated("FabricThing").path()) is out of date"), "\(check.output)")
        #expect(check.output.contains("\(layout.generated("FabricOther").path()) has no key list"), "\(check.output)")
        #expect(afterCheck == edited)
        #expect(orphanKept)
        #expect(regenerate.status == 0)
        #expect(try String(contentsOf: layout.generated("FabricThing"), encoding: .utf8) == written)
        #expect(!FileManager.default.fileExists(atPath: layout.generated("FabricOther").path()))
    }
}
