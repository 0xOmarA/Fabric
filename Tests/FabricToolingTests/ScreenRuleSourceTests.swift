import FabricTestScratchTesting
import Foundation
import Testing

/// The owner's rule of 2026-11-09 read off the source: no test and no tool posts global input (`GlobalInputTests`); the
/// test driver opens no other app's window while the run rules such windows out, each opening behind one check of
/// `SystemWindowGate` (`DriverBackstopTests`); and every platform check that reaches such a window carries the trait
/// that skips it then (`PlatformSkipTraitTests`). Each reads the repository's files and runs nothing.
enum ScreenRuleSource {
    /// The Swift files under `folder` of the repository, by path relative to the root, oldest path first.
    static func swiftFiles(under folder: String, excluding excluded: [String] = []) throws -> [(path: String, text: String)] {
        try files(under: folder, extensions: ["swift"], excluding: excluded)
    }

    /// The files under `folder` with one of `extensions`, by path relative to the root, sorted; paths starting with an
    /// entry of `excluded` are left out.
    static func files(under folder: String, extensions: Set<String>, excluding excluded: [String] = []) throws -> [(path: String, text: String)] {
        let root = Tooling.repositoryRoot.standardizedFileURL.path(percentEncoded: false)
        let base = Tooling.repositoryRoot.appending(path: folder, directoryHint: .isDirectory)
        guard let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else {
            return []
        }
        var found: [(path: String, text: String)] = []
        for case let url as URL in walker where extensions.contains(url.pathExtension) {
            let path = String(url.standardizedFileURL.path(percentEncoded: false).dropFirst(root.count)).trimmingPrefix("/")
            guard !excluded.contains(where: { path.hasPrefix($0) }) else {
                continue
            }
            found.append((String(path), try String(contentsOf: url, encoding: .utf8)))
        }
        return found.sorted { $0.path < $1.path }
    }
}

/// No source posts input to the window server, where it lands in whatever app has the person's focus or sits under the
/// pointer: no `CGEvent` posted to an event tap, no `CGEventPost` or `CGEventPostToPSN`, no keyboard event built to be
/// posted, no HID event, no pointer warp, no AppleScript keystroke or click. The allowlist is empty, and stays so: the
/// test driver presses controls through Accessibility actions and delivers its pointer gestures to the scratch bundle's
/// process alone (`PointerEvents`, `CGEvent.postToPid`).
@Suite
struct GlobalInputTests {
    /// The patterns that post global input, with simple word boundaries (`\b` between `.` and a letter, as in
    /// `event.post`; Unicode's word rules see none there).
    static var patterns: [(name: String, regex: Regex<Substring>)] {
        let patterns: [(name: String, regex: Regex<Substring>)] = [
            ("an event posted to a tap", #/\.post\(\s*tap:/#),
            ("CGEventPost", #/\bCGEventPost(?:ToPSN)?\s*\(/#),
            ("postToPSN", #/\.postToPSN\(/#),
            ("a keyboard event", #/CGEvent\(\s*keyboardEventSource:|\bCGEventCreateKeyboardEvent\b/#),
            ("a HID event", #/\bIOHIDPostEvent\b/#),
            ("a pointer warp", #/\bCGWarpMouseCursorPosition\b|\bCGDisplayMoveCursorToPoint\b/#),
            ("an AppleScript keystroke or click", #/\bkeystroke\s+"|\bkey code\s+\d|\bclick at\s*\{/#),
        ]
        return patterns.map { ($0.name, $0.regex.wordBoundaryKind(.simple)) }
    }

    /// Words one of the patterns needs, looked for first so the patterns run only over the few files that have one.
    static let markers = [
        "tap:", "CGEventPost", "postToPSN", "keyboardEventSource", "CGEventCreateKeyboardEvent", "IOHIDPostEvent", "CGWarpMouseCursorPosition",
        "CGDisplayMoveCursorToPoint", "keystroke", "key code", "click at",
    ]

    /// Where a global post may stay, by `path:pattern name`, each with its reason: none.
    static let allowed: [String: String] = [:]

    /// The folders scanned, and this file, which names the patterns.
    static let scanned = ["Sources", "Tests", "scripts"]
    static let ownPath = "Tests/FabricToolingTests/ScreenRuleSourceTests.swift"

    /// Every source of the repository that would post global input, as `path:pattern name`.
    static func findings() throws -> [String] {
        var found: [String] = []
        for folder in scanned {
            for file in try ScreenRuleSource.files(
                under: folder, extensions: ["swift", "sh", "py", "applescript", "scpt", "m", "c"], excluding: ["scripts/research", Self.ownPath])
            where markers.contains(where: { file.text.range(of: $0) != nil }) {
                for pattern in patterns where file.text.contains(pattern.regex) {
                    found.append("\(file.path):\(pattern.name)")
                }
            }
        }
        return found
    }

    /// Nothing in Sources, Tests or scripts posts global input, and the allowlist is empty.
    @Test func noSourcePostsGlobalInput() throws {
        // Arrange
        let allowed = Set(Self.allowed.keys)

        // Act
        let findings = try Self.findings().filter { !allowed.contains($0) }

        // Assert
        #expect(findings.isEmpty, "\(findings)")
        #expect(Self.allowed.isEmpty)
    }

    /// The patterns find each way of posting they name, so a scan that finds nothing means something.
    @Test func everyPatternFindsWhatItNames() {
        // Arrange
        let samples = [
            "event?.post(tap: .cghidEventTap)", "CGEventPost(.cghidEventTap, event)", "event.postToPSN(processSerialNumber: &psn)",
            "CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: true)", "IOHIDPostEvent(connect, type, location, data, 0, 0, 0)",
            "CGWarpMouseCursorPosition(point)", #"tell application "System Events" to keystroke "q""#,
        ]

        // Act
        let unmatched = zip(Self.patterns, samples).filter { !$0.1.contains($0.0.regex) }.map(\.0.name)
        let unmarked = samples.filter { sample in !Self.markers.contains { sample.range(of: $0) != nil } }

        // Assert
        #expect(Self.patterns.count == samples.count)
        #expect(unmarked.isEmpty, "\(unmarked)")
        #expect(unmatched.isEmpty, "\(unmatched)")
        #expect(!"event.postToPid(pid)".contains(Self.patterns[0].regex))
    }
}

/// The test driver's sessions that open another app's window each consult `SystemWindowGate` and return its refusal
/// before the step that opens the window: a System Settings pane, Control Center's panel, a menu-bar extra's panel
/// for a tree dump, the Notification Center history. And no other function of the driver opens those: System Settings
/// is opened by URL only in `withPane`, and a menu-bar extra is looked up only by these sessions and the closes that
/// press it again.
@Suite
struct DriverBackstopTests {
    /// One backstop: in `file`, the text from `anchor` to the first `opens` after it must return the gate's refusal.
    struct Backstop {
        /// The file, relative to the repository root.
        let file: String
        /// Where the session starts.
        let anchor: String
        /// The step that opens the window.
        let opens: String
    }

    /// The driver's backstops.
    static let backstops = [
        Backstop(file: "Sources/FabricTestDriver/Settings/SystemSettingsUI.swift", anchor: "static func withPane(", opens: "NSWorkspace.shared.open("),
        Backstop(file: "Sources/FabricTestDriver/Settings/ControlCenterUI.swift", anchor: "static func withFocusList(", opens: "MenuExtras.item("),
        Backstop(file: "Sources/FabricTestDriver/Accessibility/TreeDump.swift", anchor: "case .pressMenuExtra(", opens: "MenuExtras.item("),
        Backstop(
            file: "Sources/FabricTestDriver/Notifications/NotificationCenterUI.swift", anchor: "static func open(deadline: Deadline) -> HistoryOpening",
            opens: "MenuExtras.item("),
    ]

    /// The gate's check, as each backstop makes it.
    static var gateCheck: Regex<(Substring, Substring?)> {
        #/if let refusal = SystemWindowGate\.process\.refusal\(opening: [^\n]*\{\s*return (\.refused\()?refusal\)?\s*\}/#
    }

    /// The functions of the driver that may look up a menu-bar extra (`file:function`), and the files that may open a
    /// URL with `NSWorkspace`.
    static let extraLookups: Set<String> = [
        "Sources/FabricTestDriver/Settings/ControlCenterUI.swift:withFocusList", "Sources/FabricTestDriver/Settings/ControlCenterUI.swift:close",
        "Sources/FabricTestDriver/Accessibility/TreeDump.swift:dump", "Sources/FabricTestDriver/Notifications/NotificationCenterUI.swift:open",
    ]
    static let urlOpeners: Set<String> = ["Sources/FabricTestDriver/Settings/SystemSettingsUI.swift"]

    /// Each backstop returns the gate's refusal before it opens anything.
    @Test func everyBackstopReturnsTheGatesRefusalBeforeItOpens() throws {
        // Arrange
        let root = Tooling.repositoryRoot

        // Act
        var unguarded: [String] = []
        for backstop in Self.backstops {
            let text = try String(contentsOf: root.appending(path: backstop.file), encoding: .utf8)
            guard let anchor = text.range(of: backstop.anchor), let opens = text.range(of: backstop.opens, range: anchor.upperBound..<text.endIndex)
            else {
                unguarded.append("\(backstop.file): no \(backstop.anchor) followed by \(backstop.opens)")
                continue
            }
            if !text[anchor.upperBound..<opens.lowerBound].contains(Self.gateCheck) {
                unguarded.append("\(backstop.file): \(backstop.anchor)")
            }
        }

        // Assert
        #expect(unguarded.isEmpty, "\(unguarded)")
    }

    /// Menu-bar extras are looked up and URLs opened only where a backstop guards them (or a close presses again).
    @Test func onlyTheBackstopsOpenSystemSettingsOrAMenuBarExtra() throws {
        // Arrange
        let files = try ScreenRuleSource.swiftFiles(under: "Sources/FabricTestDriver")

        // Act
        let lookups = Set(
            files.flatMap { file in
                SwiftDeclarations(file.text).functions.filter { $0.body.contains("MenuExtras.item(") }.map { "\(file.path):\($0.name)" }
            })
        let openers = Set(files.filter { $0.text.contains("NSWorkspace.shared.open(") }.map(\.path))

        // Assert
        #expect(lookups == Self.extraLookups)
        #expect(openers == Self.urlOpeners)
    }
}

/// Every check of `Tests/Platform` that reaches a window another app shows on the main display carries the trait that
/// skips it while the run rules those windows out (`Tests/Platform/Support/UnplacedWindows.swift`): a check that drives
/// System Settings or Control Center (a Login Items, notification, Focus or display setting, a tree dump that opens a
/// pane or an extra) carries `.opensSystemSettingsOrControlCenter`; one that shows what `NotificationCenter` or
/// `UserNotificationCenter` draws (a posted notification, a press or reply on one, the permission asked or answered, a
/// notice) carries `.showsSystemNotificationUI`; one that reads or writes the scratch bundle's login-keychain items from a
/// role or a probe, where macOS may show a Keychain dialog, carries `.mayShowAKeychainDialog`. A check reaches one directly or through any helper of the suite: a
/// helper that reaches one makes every caller reach it. A call is a helper's when it names it on the helper's own type
/// (`ResponseTrial.run(`), bare or on `self` or `Self` inside that type, or, for a helper that is not static, on a value
/// (`run.measure(`); a call on another type (`Processes.run(`) or on a value to a static helper (`process.run(`) is
/// not.
@Suite
struct PlatformSkipTraitTests {
    /// The trait and what reaches it.
    struct Rule {
        /// The trait's spelling.
        let trait: String
        /// The calls that reach the windows, with simple word boundaries.
        let reaches: [Regex<Substring>]

        /// The rule for `trait` reached by `reaches`.
        init(trait: String, reaches: [Regex<Substring>]) {
            self.trait = trait
            self.reaches = reaches.map { $0.wordBoundaryKind(.simple) }
        }
    }

    /// The three rules.
    static var rules: [Rule] {
        [
            Rule(
                trait: ".opensSystemSettingsOrControlCenter",
                reaches: [
                    #/\breadLoginItem\(/#, #/\bsetLoginItem\(/#, #/\.setNotificationSetting\(/#, #/\bremoveNotificationSettings\(/#, #/\.setFocus\(/#,
                    #/\breadFocus\(/#, #/\.setDisplaySetting\(/#, #/\bchange\(\s*\.(?:glassTint|sidebarIconSize|reduceTransparency|increaseContrast)\(/#,
                    #/\.openURL\(/#, #/\.pressMenuExtra\(/#,
                ]),
            Rule(
                trait: ".showsSystemNotificationUI",
                reaches: [
                    #/perform\(\s*"post"/#, #/"requestAuthorization"/#, #/\banswerPermissionPrompt\(/#, #/\bSystemNotice\(/#, #/\.clickNotification\(/#,
                    #/\.replyToNotification\(/#, #/\.pressNotificationAction\(/#,
                ]),
            Rule(
                trait: ".mayShowAKeychainDialog",
                reaches: [#/perform\(\s*"keychain"/#, #/runFromShell\(\s*"keychain-/#, #/runThroughLaunchServices\(\s*"keychain-(?:read|write)"/#]),
        ]
    }

    /// Helpers that reach a window only on a path the backstops refuse, never a check's own: authorising the scratch
    /// bundle asks for the permission only while it is undecided and opens System Settings only while it is denied, and
    /// refuses both while the run rules the windows out (`ScratchBundle.ensureNotificationsAuthorized`,
    /// `SystemWindowGate`).
    static let backstopOnly: Set<String> = ["ensureNotificationsAuthorized"]

    /// The checks of `files` that reach `rule`'s windows and lack its trait, as `path:function`.
    static func untraited(_ rule: Rule, in files: [(path: String, text: String)]) -> [String] {
        let functions = files.flatMap { file in SwiftDeclarations(file.text).functions.map { (path: file.path, function: $0) } }
        var reaching = Set<String>()
        var reached = functions.filter { entry in
            !backstopOnly.contains(entry.function.name) && rule.reaches.contains { pattern in entry.function.body.contains(pattern) }
        }
        while !reached.isEmpty {
            reached.forEach { reaching.insert(Self.key($0.function)) }
            let callees = reached.map(\.function)
            reached = functions.filter { candidate in
                !reaching.contains(Self.key(candidate.function)) && !backstopOnly.contains(candidate.function.name)
                    && callees.contains { Self.call(in: candidate.function, reaches: $0) }
            }
        }
        return functions.filter { $0.function.isTest && reaching.contains(Self.key($0.function)) && !$0.function.attributes.contains(rule.trait) }
            .map { "\($0.path):\($0.function.name)" }
    }

    /// A function's key: its type and name.
    static func key(_ function: SwiftDeclarations.Function) -> String {
        "\(function.type ?? "").\(function.name)"
    }

    /// Whether `caller`'s body calls `callee` (`name(` not part of a longer name): on the callee's own type; bare, on
    /// `self` or on `Self` inside that type (or bare, for a function at file level); on a value when the callee is not
    /// static.
    static func call(in caller: SwiftDeclarations.Function, reaches callee: SwiftDeclarations.Function) -> Bool {
        let body = Array(caller.body)
        let needle = Array(callee.name + "(")
        let ownType = callee.type?.split(separator: ".").last.map(String.init)
        let sameType = caller.type == callee.type
        var start = 0
        while let found = SwiftDeclarations.find(needle, in: body, from: start) {
            start = found + needle.count
            guard found == 0 || !SwiftDeclarations.isIdentifier(body[found - 1]) else {
                continue
            }
            guard found > 0, body[found - 1] == "." else {
                if sameType || callee.type == nil {
                    return true
                }
                continue
            }
            var qualifierStart = found - 1
            while qualifierStart > 0, SwiftDeclarations.isIdentifier(body[qualifierStart - 1]) {
                qualifierStart -= 1
            }
            let qualifier = String(body[qualifierStart..<(found - 1)])
            let matches = switch qualifier {
            case "self", "Self": sameType
            case _ where qualifier.first?.isUppercase == true: qualifier == ownType
            default: !callee.isStatic
            }
            if matches {
                return true
            }
        }
        return false
    }

    /// The platform suite's Swift files.
    static func platformFiles() throws -> [(path: String, text: String)] {
        try ScreenRuleSource.swiftFiles(under: "Tests/Platform", excluding: ["Tests/Platform/Fixtures", "Tests/Platform/Tools"])
    }

    /// Every check of the platform suite that reaches a window of another app carries the trait that skips it.
    @Test func everyCheckReachingAnotherAppsWindowCarriesItsSkipTrait() throws {
        // Arrange
        let files = try Self.platformFiles()

        // Act
        let missing = Self.rules.flatMap { rule in Self.untraited(rule, in: files).map { "\($0) lacks \(rule.trait)" } }

        // Assert
        #expect(missing.isEmpty, "\(missing)")
    }

    /// The analysis sees through helpers: a check that reaches System Settings through two helper levels (a value's
    /// method, then a bare call inside its type) and a check that posts through a static helper called on its type need
    /// their traits, and the trait (never a comment naming it) satisfies it; a call of the same name on another type or a
    /// static helper's name called on a value reaches nothing.
    @Test func checksReachingThroughHelpersNeedTheirTraits() {
        // Arrange
        let source = """
            struct GlassRun {
                func measure() async throws { try await settle() }
                private func settle() async throws { _ = try await driver.change(.glassTint(.clear)) }
            }
            enum Other {
                static func settle() {}
            }
            enum Trial {
                static func run() async throws { _ = try await bundle.perform("post", on: .agent, argument: "n") }
            }
            enum Processes {
                static func run(_ path: String) throws {}
            }
            struct Checks {
                /// Says `.opensSystemSettingsOrControlCenter` in its comment only.
                @Test func glass() async throws { try await run.measure() }
                @Test func trial() async throws { _ = try await Trial.run() }
                @Test func plain() async throws { Other.settle(); _ = try Processes.run("x"); try process.run() }
                @Test(.opensSystemSettingsOrControlCenter) func tracedGlass() async throws { try await run.measure() }
            }
            """
        let files = [(path: "Checks.swift", text: source)]

        // Act
        let settings = Self.untraited(Self.rules[0], in: files)
        let notifications = Self.untraited(Self.rules[1], in: files)

        // Assert
        #expect(settings == ["Checks.swift:glass"])
        #expect(notifications == ["Checks.swift:trial"])
    }
}

/// The functions of one Swift file, found by matching braces over the text with comments and string literals blanked:
/// each with its name, the innermost type or extension it is declared in, the attributes before it (`@Test(...)`) and
/// its body.
struct SwiftDeclarations {
    /// One function.
    struct Function {
        /// Its name.
        let name: String
        /// The type or extension it is declared in, nil at file level.
        let type: String?
        /// The text from the end of the previous declaration to `func` with comments and string contents blanked: its
        /// attributes and modifiers.
        let attributes: String
        /// The text of its body, braces included.
        let body: String

        /// Whether it is a Swift Testing test.
        var isTest: Bool {
            attributes.contains("@Test")
        }

        /// Whether it is a static (or class) function, called on its type rather than on a value.
        var isStatic: Bool {
            attributes.contains("static ") || attributes.contains("class ")
        }
    }

    /// The file's functions in order.
    let functions: [Function]

    /// The functions of `text`.
    init(_ text: String) {
        let original = Array(text)
        let masked = Self.masked(original)
        let types = Self.typeRanges(masked)
        var functions: [Function] = []
        var index = 0
        while let found = Self.find(Array("func "), in: masked, from: index) {
            index = found + 5
            guard found == 0 || !Self.isIdentifier(masked[found - 1]) else {
                continue
            }
            let nameStart = index
            var nameEnd = nameStart
            while nameEnd < masked.count, Self.isIdentifier(masked[nameEnd]) {
                nameEnd += 1
            }
            guard nameEnd > nameStart, let open = Self.bodyOpen(masked, after: nameEnd), let close = Self.matching(masked, open) else {
                continue
            }
            let previous = Self.previousBoundary(masked, before: found)
            let type = types.filter { $0.open < found && found < $0.close }.max { $0.open < $1.open }?.name
            functions.append(
                Function(
                    name: String(original[nameStart..<nameEnd]), type: type, attributes: String(masked[previous..<found]),
                    body: String(original[open...close])))
        }
        self.functions = functions
    }

    /// `text` with every comment and the contents of every string literal replaced by spaces, so braces in them count
    /// for nothing. Lines and positions are kept.
    static func masked(_ text: [Character]) -> [Character] {
        var out = text
        var index = 0
        func blank(_ range: Range<Int>) {
            for position in range where out[position] != "\n" {
                out[position] = " "
            }
        }
        while index < text.count {
            let rest = text[index...]
            if rest.starts(with: "//") {
                let end = text[index...].firstIndex(of: "\n") ?? text.count
                blank(index..<end)
                index = end
            } else if rest.starts(with: "/*") {
                let end = find(Array("*/"), in: text, from: index + 2).map { $0 + 2 } ?? text.count
                blank(index..<end)
                index = end
            } else if rest.starts(with: "\"\"\"") {
                let end = find(Array("\"\"\""), in: text, from: index + 3).map { $0 + 3 } ?? text.count
                blank((index + 3)..<max(index + 3, end - 3))
                index = end
            } else if text[index] == "\"" {
                var end = index + 1
                while end < text.count, text[end] != "\"", text[end] != "\n" {
                    end += text[end] == "\\" ? 2 : 1
                }
                blank((index + 1)..<min(end, text.count))
                index = end + 1
            } else if text[index] == "#", rest.starts(with: "#/") {
                let end = find(Array("/#"), in: text, from: index + 2).map { $0 + 2 } ?? text.count
                blank((index + 2)..<max(index + 2, end - 2))
                index = end
            } else {
                index += 1
            }
        }
        return out
    }

    /// The first index of `needle` in `text` at or after `start`.
    static func find(_ needle: [Character], in text: [Character], from start: Int) -> Int? {
        guard !needle.isEmpty, start <= text.count - needle.count else {
            return nil
        }
        return (start...(text.count - needle.count)).first { text[$0..<($0 + needle.count)].elementsEqual(needle) }
    }

    /// The opening brace of the body of a function whose name ends at `start`: the first `{` outside its parameter
    /// list, nil when a declaration without a body (a protocol requirement) ends first.
    static func bodyOpen(_ text: [Character], after start: Int) -> Int? {
        var depth = 0
        var index = start
        while index < text.count {
            switch text[index] {
            case "(", "[": depth += 1
            case ")", "]": depth -= 1
            case "{" where depth == 0: return index
            case "{":
                index = matching(text, index) ?? text.count
            case "}" where depth == 0: return nil
            case "\n" where depth == 0:
                let next = String(text[(index + 1)...].drop { $0 == " " || $0 == "\n" }.prefix(16))
                if declarationStarts.contains(where: { next.hasPrefix($0) }) {
                    return nil
                }
            default: break
            }
            index += 1
        }
        return nil
    }

    /// What a line that starts a new declaration or ends the type starts with: a function without a body is followed by
    /// one of these.
    static let declarationStarts = [
        "func ", "var ", "let ", "@", "static ", "case ", "init", "}", "private ", "public ", "package ", "internal ", "mutating ",
        "override ", "nonisolated ", "subscript", "associatedtype ", "typealias ",
    ]

    /// Whether `character` can be part of an identifier.
    static func isIdentifier(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "_"
    }

    /// The index of the brace that closes the one at `open`.
    static func matching(_ text: [Character], _ open: Int) -> Int? {
        var depth = 0
        for index in open..<text.count {
            if text[index] == "{" {
                depth += 1
            } else if text[index] == "}" {
                depth -= 1
                if depth == 0 {
                    return index
                }
            }
        }
        return nil
    }

    /// Where the declaration before `index` ends: just after the last `{`, `}` or `;` before it.
    static func previousBoundary(_ text: [Character], before index: Int) -> Int {
        var position = index - 1
        while position >= 0, !["{", "}", ";"].contains(text[position]) {
            position -= 1
        }
        return position + 1
    }

    /// Every type and extension of `text` with the range of its braces.
    static func typeRanges(_ text: [Character]) -> [(name: String, open: Int, close: Int)] {
        let string = String(text)
        let pattern = #/\b(?:enum|struct|class|actor|extension)\s+([A-Za-z_][A-Za-z0-9_.]*)/#
        return string.matches(of: pattern).compactMap { match in
            let start = string.distance(from: string.startIndex, to: match.range.upperBound)
            guard let open = find(["{"], in: text, from: start), let close = matching(text, open) else {
                return nil
            }
            return (String(match.output.1), open, close)
        }
    }
}
