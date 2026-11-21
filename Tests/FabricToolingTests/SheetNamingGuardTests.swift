import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// No sheet can be nameless (docs/design, accessibility, "Sheets are named"): AppKit gives an attached sheet no
/// accessibility name, so every sheet must be a `SheetWindow`, a SwiftUI sheet built on `SheetShell`, an alert begun by
/// `SheetWindow.begin(_:on:ended:)`, or a `FormSheetController` presented by
/// `presentSheet(_:)`. The types see most of it (`WindowSheets.begin` and `AccountUIScope.attach` take a `SheetWindow`,
/// `presentSheet` a `FormSheetController`); this walk sees the rest. It finds with `grep` every line under `Sources`
/// that may attach a sheet and reports, by file and line:
///
/// - a raw `beginSheet(`, `beginSheetModal(`, `beginCriticalSheet(` or `presentAsSheet(` outside `SheetWindow.swift`
///   (the system's open and save panels in `FilePanels.swift` aside: AppKit's own windows, which the app does not build);
/// - a SwiftUI `.sheet(` presentation (`isPresented:` or `item:`, on its line or a later one) whose content is not a view
///   built on `SheetShell` directly or through the `FormSheet` adapter;
/// - a SwiftUI alert or confirmation dialog presentation, which presents an unnamed sheet of its own; an enum case named
///   `alert` is not one.
@Suite(.scratchDirectory)
struct SheetNamingGuardTests {
    /// The file that alone may attach a window as a sheet.
    static let sheetWindowFile = "Sources/FabricUI/Forms/SheetWindow.swift"
    /// Files that may begin a sheet AppKit names itself, with why.
    static let systemSheets = ["Sources/FabricUI/Frame/FilePanels.swift": "the system's open and save panels, AppKit's own windows"]
    /// What a line that may attach a sheet contains, as `grep -E` reads it.
    static let candidates = #"beginSheet|beginCriticalSheet|presentAsSheet|\.sheet\(|\.alert\(|\.confirmationDialog\("#

    /// One line `grep` found: its file relative to the root, its 1-based number and its text.
    struct Hit {
        /// The file, relative to the root.
        let path: String
        /// The line's number.
        let line: Int
        /// The line.
        let text: String
    }

    /// Every place under `root/Sources` that attaches a sheet nothing names, as `path:line: what`. `grep` finds the lines
    /// that may attach one (scanning every file in Swift took half a minute); only their files, and the files declaring
    /// the views a `.sheet` presents, are read.
    static func unnamedSheets(under root: URL) async throws -> [String] {
        var texts: [String: String] = [:]
        async let declared = structFiles(under: root)
        var structs: [String: String]?
        var found: [String] = []
        func text(_ path: String) throws -> String {
            if let text = texts[path] {
                return text
            }
            let text = try String(contentsOf: root.appending(path: path), encoding: .utf8)
            texts[path] = text
            return text
        }
        for hit in try await grep(candidates, under: root) {
            let code = hit.text.components(separatedBy: "//").first ?? ""
            let place = "\(hit.path):\(hit.line)"
            for match in code.matches(of: /(?:^|[^A-Za-z0-9_])(beginSheet|beginSheetModal|beginCriticalSheet|presentAsSheet)\(/) {
                if hit.path != sheetWindowFile && systemSheets[hit.path] == nil {
                    found.append("\(place): \(match.output.1) outside SheetWindow: use SheetWindow.begin or presentSheet")
                }
            }
            for match in code.matches(of: /\.(sheet|alert|confirmationDialog)\(/) {
                let lines = try text(hit.path).split(separator: "\n", omittingEmptySubsequences: false)
                let call = presentedContent(in: lines, from: hit.line - 1, of: String(code[match.range]))
                guard call.arguments.contains(/(?:^|[^A-Za-z0-9_])(isPresented|item)\s*:/) else {
                    continue
                }
                guard match.output.1 == "sheet" else {
                    found.append("\(place): a SwiftUI alert or confirmation dialog presents an unnamed sheet: use a FormSheet in .sheet")
                    continue
                }
                if structs == nil {
                    structs = try await declared
                }
                let index = structs ?? [:]
                let names = try namesItself(call.whole) { name in
                    try index[name].flatMap { try structBody(named: name, in: try text($0)) }
                }
                if !names {
                    found.append("\(place): .sheet content must use SheetShell or FormSheet")
                }
            }
        }
        return found.sorted()
    }

    /// The lines of Swift files under `root/Sources` matching the extended regular expression `pattern`.
    static func grep(_ pattern: String, under root: URL) async throws -> [Hit] {
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/grep"), arguments: ["-rnE", "--include=*.swift", pattern, "Sources"], currentDirectory: root)
        guard result.status <= 1 else {
            throw ToolingError.scratchSetupFailed("grep: \(result.standardError)")
        }
        return result.standardOutput.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3, let number = Int(parts[1]) else {
                return nil
            }
            return Hit(path: String(parts[0]), line: number, text: String(parts[2]))
        }
    }

    /// Where under `root/Sources` each SwiftUI view (`struct Name: … View`) is declared, by name: one `grep` for them
    /// all, run beside the first, since a `grep` per name took most of the walk's time.
    static func structFiles(under root: URL) async throws -> [String: String] {
        var files: [String: String] = [:]
        for hit in try await grep(#"struct [A-Z][A-Za-z0-9_]*(<[^>]*>)?:[^{]*View"#, under: root) {
            for match in hit.text.matches(of: /struct ([A-Z][A-Za-z0-9_]*)/) where files[String(match.output.1)] == nil {
                files[String(match.output.1)] = hit.path
            }
        }
        return files
    }

    /// The source of `struct name` in `text`, from its declaration to its closing brace, or nil.
    static func structBody(named name: String, in text: String) throws -> String? {
        guard let found = text.firstMatch(of: try Regex("struct \(name)(?![A-Za-z0-9_])")),
            let open = text[found.range.upperBound...].firstIndex(of: "{")
        else {
            return nil
        }
        return balanced(text, from: open)
    }

    /// The text from `open` (a `{`) to its matching `}`.
    static func balanced(_ text: String, from open: String.Index) -> String {
        var depth = 0
        var index = open
        while index < text.endIndex {
            if text[index] == "{" {
                depth += 1
            } else if text[index] == "}" {
                depth -= 1
                if depth == 0 {
                    return String(text[open...index])
                }
            }
            index = text.index(after: index)
        }
        return String(text[open...])
    }

    /// The call `token` (`.sheet(`, `.alert(`) on line `index` of `lines`, read within the next 60 lines: its argument
    /// list (`arguments`, from the token to the matching parenthesis) and the call with its trailing closure (`whole`).
    static func presentedContent(in lines: [Substring], from index: Int, of token: String) -> (arguments: String, whole: String) {
        guard lines.indices.contains(index) else {
            return ("", "")
        }
        let rest = lines[index..<min(index + 60, lines.count)].joined(separator: "\n")
        guard let start = rest.range(of: token) else {
            return ("", "")
        }
        var depth = 0
        var cursor = start.upperBound
        var arguments: String?
        while cursor < rest.endIndex {
            let character = rest[cursor]
            if character == "(" || character == "{" {
                depth += 1
            } else if character == ")" || character == "}" {
                if depth == 0 {
                    if arguments != nil {
                        break
                    }
                    arguments = String(rest[start.lowerBound...cursor])
                    let after = rest[rest.index(after: cursor)...].drop { $0 == " " || $0 == "\n" }
                    guard after.first == "{" else {
                        break
                    }
                    cursor = after.startIndex
                    continue
                }
                depth -= 1
                if arguments != nil && depth == 0 && character == "}" {
                    return (arguments ?? "", String(rest[start.lowerBound...cursor]))
                }
            }
            cursor = rest.index(after: cursor)
        }
        let whole = String(rest[start.lowerBound..<min(cursor, rest.endIndex)])
        return (arguments ?? whole, whole)
    }

    /// Whether `content` names its sheet: it builds a `SheetShell` or `FormSheet`, or it builds views of the
    /// app (`body(name)` gives a view's source, nil for anything else) and every one of them names its sheet, followed
    /// `depth` views down (a sheet's content that picks one of two sheets names only when both do).
    static func namesItself(_ content: String, depth: Int = 4, body: (String) throws -> String?) rethrows -> Bool {
        if content.contains("FormSheet(") || content.contains("SheetShell(") {
            return true
        }
        guard depth > 0 else {
            return false
        }
        var views: [String] = []
        for name in Set(content.matches(of: /\b([A-Z][A-Za-z0-9_]*)\(/).map { String($0.output.1) }).sorted() {
            if let source = try body(name) {
                views.append(source)
            }
        }
        guard !views.isEmpty else {
            return false
        }
        for view in views where try !namesItself(view, depth: depth - 1, body: body) {
            return false
        }
        return true
    }

    /// The app's sources attach no sheet that nothing names; the walk saw sheets of every kind, so it is not vacuous.
    @Test func everySheetTheAppAttachesIsNamed() async throws {
        // Arrange
        let root = Tooling.repositoryRoot
        let sheets = try await Self.grep(#"\.sheet\(|\.beginSheet\(|\.beginSheetModal\(|presentAsSheet\("#, under: root)

        // Act
        let unnamed = try await Self.unnamedSheets(under: root)

        // Assert
        #expect(unnamed == [], "\(unnamed.joined(separator: "\n"))")
        #expect(sheets.contains { $0.text.contains(".sheet(isPresented:") })
        #expect(sheets.contains { $0.path == Self.sheetWindowFile && $0.text.contains(".beginSheet(") })
        #expect(sheets.contains { $0.path == Self.sheetWindowFile && $0.text.contains(".beginSheetModal(") })
        #expect(sheets.contains { $0.path == Self.sheetWindowFile && $0.text.contains("presentAsSheet(") })
    }

    /// Planted plain sheets of each kind are reported by file and line, among them a dialog and a sheet whose
    /// `isPresented:` is on a later line and a sheet showing one of a named and a plain view; the named ones beside them
    /// (one of two named views among them), and an enum case named `alert`, are not.
    @Test func plantedPlainSheetsAreReportedByFile() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "sheets")
        let folder = root.appending(path: "Sources/FabricUI/Planted", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let files = [
            "PlainSheet.swift": "func show(on window: NSWindow) {\n    window.beginSheet(NSWindow())\n}\n",
            "PlainAlert.swift": "func ask(_ alert: NSAlert, on window: NSWindow) {\n    alert.beginSheetModal(for: window) { _ in }\n}\n",
            "PlainPresented.swift": "func open(_ sheet: NSViewController, over tab: NSViewController) {\n    tab.presentAsSheet(sheet)\n}\n",
            "PlainSwiftUISheet.swift": """
                struct Pane: View {
                    var body: some View {
                        Text("Pane")
                            .sheet(isPresented: .constant(true)) {
                                PlainContent()
                            }
                    }
                }
                struct PlainContent: View {
                    var body: some View { VStack { Text("Unnamed") } }
                }
                struct Picker: View {
                    var body: some View {
                        Text("Picker")
                            .sheet(
                                isPresented: .constant(true)
                            ) {
                                OneOfTwo()
                            }
                    }
                }
                struct OneOfTwo: View {
                    var body: some View {
                        if Bool.random() { NamedContent() } else { PlainContent() }
                    }
                }
                """,
            "PlainSwiftUIAlert.swift": """
                struct Confirm: View {
                    var body: some View {
                        Text("Confirm").alert("Delete?", isPresented: .constant(true)) { Button("Delete") {} }
                    }
                }
                enum Kind { case alert(String) }
                let kind = Kind.alert("not a presentation")
                struct Later: View {
                    var body: some View {
                        Text("Later").confirmationDialog(
                            "Remove?",
                            isPresented: .constant(true)
                        ) { Button("Remove") {} }
                    }
                }
                """,
            "NamedSheets.swift": """
                struct Settings: View {
                    var body: some View {
                        Text("Settings")
                            .sheet(isPresented: .constant(true)) {
                                NamedContent()
                            }
                    }
                }
                struct NamedContent: View {
                    var body: some View { FormSheet("Named", close: {}) { Text("Named") } footer: { EmptyView() } }
                }
                struct BothNamed: View {
                    var body: some View {
                        Text("Both").sheet(item: .constant(Optional(1))) { _ in
                            if Bool.random() { NamedContent() } else { OtherNamed() }
                        }
                    }
                }
                struct OtherNamed: View {
                    var body: some View {
                        SheetShell("Other", size: .verification) { Text("Other") } close: { EmptyView() }
                        content: { Text("Body") } footer: { Text("Done") }
                    }
                }
                func show(_ sheet: SheetWindow, on window: NSWindow) {
                    sheet.begin(on: window)
                }
                func open(_ sheet: FormSheetController, over tab: NSViewController) {
                    tab.presentSheet(sheet)
                }
                """,
        ]
        for (name, text) in files {
            try text.write(to: folder.appending(path: name), atomically: true, encoding: .utf8)
        }

        // Act
        let unnamed = try await Self.unnamedSheets(under: root)

        // Assert
        #expect(unnamed.count == 7, "\(unnamed)")
        #expect(unnamed.contains { $0.hasPrefix("Sources/FabricUI/Planted/PlainSheet.swift:2: beginSheet") })
        #expect(unnamed.contains { $0.hasPrefix("Sources/FabricUI/Planted/PlainAlert.swift:2: beginSheetModal") })
        #expect(unnamed.contains { $0.hasPrefix("Sources/FabricUI/Planted/PlainSwiftUISheet.swift:4: .sheet content") })
        #expect(unnamed.contains { $0.hasPrefix("Sources/FabricUI/Planted/PlainSwiftUISheet.swift:15: .sheet content") })
        #expect(unnamed.contains { $0.hasPrefix("Sources/FabricUI/Planted/PlainPresented.swift:2: presentAsSheet") })
        #expect(unnamed.contains { $0.hasPrefix("Sources/FabricUI/Planted/PlainSwiftUIAlert.swift:3: a SwiftUI alert") })
        #expect(unnamed.contains { $0.hasPrefix("Sources/FabricUI/Planted/PlainSwiftUIAlert.swift:10: a SwiftUI alert") })
        #expect(!unnamed.contains { $0.contains("NamedSheets.swift") || $0.contains("PlainSwiftUIAlert.swift:7") })
    }
}
