import FabricTestScratchTesting
import Foundation
import Testing

/// The owner's rule of 2026-11-09 read off the source: no test and no tool posts global input, and an XCUI class that
/// clicks or types skips while the run asks for the built-in display (`GlobalInputTests`); the test driver opens no
/// other app's window while the run rules such windows out, each opening behind one check of `SystemWindowGate`
/// (`DriverBackstopTests`); every platform check that reaches such a window, takes the person's focus or registers a
/// background item carries the trait that skips it then (`PlatformSkipTraitTests`); and nothing of the run activates an
/// app while the run asks for the built-in display (`FocusSourceTests`). Each reads the repository's files and runs
/// nothing.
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
///
/// XCUI's clicks and keys (`click()`, `typeKey(`, `typeText(`, a coordinate's press) are real pointer and key events
/// too: they move the person's pointer and land in whatever app is frontmost when they fire, and the XCUI app they
/// drive is launched and activated first, which takes the person's focus. They may stay only in a class of `Tests/XCUI`
/// whose `setUp` throws `XCTSkip` while the run asks for the built-in display (`FABRIC_WINDOW_SCREEN=builtin`, which the
/// machine queue sets) before it launches anything, so the queue never runs them.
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

    /// XCUI's input, which `Tests/XCUI` may keep only in a class that skips under the request (`XCUIRequestSkip`).
    static var xcuiPatterns: [(name: String, regex: Regex<Substring>)] {
        let patterns: [(name: String, regex: Regex<Substring>)] = [
            ("an XCUI pointer event", #/\.(?:click|doubleClick|rightClick|hover)\(\)|\.press\(forDuration:|\.scroll\(byDeltaX:|\bXCUICoordinate\b/#),
            ("an XCUI key event", #/\.typeKey\(|\.typeText\(/#),
        ]
        return patterns.map { ($0.name, $0.regex.wordBoundaryKind(.simple)) }
    }

    /// Words one of `xcuiPatterns` needs.
    static let xcuiMarkers = ["click()", "doubleClick()", "rightClick()", "hover()", "press(forDuration:", "scroll(byDeltaX:", "XCUICoordinate", "typeKey(", "typeText("]

    /// Words one of the patterns needs, looked for first so the patterns run only over the few files that have one.
    static let markers = [
        "tap:", "CGEventPost", "postToPSN", "keyboardEventSource", "CGEventCreateKeyboardEvent", "IOHIDPostEvent", "CGWarpMouseCursorPosition",
        "CGDisplayMoveCursorToPoint", "keystroke", "key code", "click at",
    ] + xcuiMarkers

    /// Where a global post may stay, by `path:pattern name`, each with its reason: none.
    static let allowed: [String: String] = [:]

    /// The folders scanned, and this file, which names the patterns.
    static let scanned = ["Sources", "Tests", "scripts"]
    static let ownPath = "Tests/FabricToolingTests/ScreenRuleSourceTests.swift"

    /// Every source of the repository that would post global input, as `path:pattern name`: any of `patterns`, and any
    /// of `xcuiPatterns` outside a class of `Tests/XCUI` that skips under the request.
    static func findings() throws -> [String] {
        var found: [String] = []
        for folder in scanned {
            for file in try ScreenRuleSource.files(
                under: folder, extensions: ["swift", "sh", "py", "applescript", "scpt", "m", "c"], excluding: ["scripts/research", Self.ownPath])
            where markers.contains(where: { file.text.range(of: $0) != nil }) {
                found += findings(in: file)
            }
        }
        return found
    }

    /// The findings of one file, as `path:pattern name`. XCUI's input is looked for in Swift code only (comments and
    /// string contents blanked), and is excused where every use lies in a function of a class that skips.
    static func findings(in file: (path: String, text: String)) -> [String] {
        var found = patterns.filter { file.text.contains($0.regex) }.map { "\(file.path):\($0.name)" }
        guard file.path.hasSuffix(".swift"), xcuiMarkers.contains(where: { file.text.range(of: $0) != nil }) else {
            return found
        }
        let code = SwiftDeclarations.code(file.text)
        let skipping = file.path.hasPrefix("Tests/XCUI/") ? XCUIRequestSkip.skippingTypes(in: file.text) : []
        let skippingFunctions = SwiftDeclarations(file.text).functions.filter { skipping.contains(SwiftDeclarations.lastComponent($0.type) ?? "") }
        for pattern in xcuiPatterns {
            let uses = code.matches(of: pattern.regex).count
            let excused = skippingFunctions.reduce(0) { $0 + SwiftDeclarations.code($1.body).matches(of: pattern.regex).count }
            if uses > excused {
                found.append("\(file.path):\(pattern.name)")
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
        let xcuiSamples = [#"app.menuBars.menuBarItems["Help"].click()"#, #"app.typeKey(",", modifierFlags: .command)"#]

        // Act
        let unmatched = zip(Self.patterns + Self.xcuiPatterns, samples + xcuiSamples).filter { !$0.1.contains($0.0.regex) }.map(\.0.name)
        let unmarked = (samples + xcuiSamples).filter { sample in !Self.markers.contains { sample.range(of: $0) != nil } }

        // Assert
        #expect(Self.patterns.count == samples.count)
        #expect(Self.xcuiPatterns.count == xcuiSamples.count)
        #expect(unmarked.isEmpty, "\(unmarked)")
        #expect(unmatched.isEmpty, "\(unmatched)")
        #expect(!"event.postToPid(pid)".contains(Self.patterns[0].regex))
        #expect(!"NotificationCenterUI.click(found)".contains(Self.xcuiPatterns[0].regex))
    }

    /// XCUI's input is excused only in a class of `Tests/XCUI` whose `setUp` skips under the request before it launches:
    /// the same class without the skip, with the skip after the launch, or with the skip in another folder is found;
    /// a click named in a comment is not.
    @Test func xcuiInputIsExcusedOnlyInAClassThatSkipsFirst() {
        // Arrange
        let skip = #"if environment["FABRIC_WINDOW_SCREEN"]?.lowercased() == "builtin" { throw XCTSkip("builtin") }"#
        func source(_ setUp: String) -> String {
            """
            final class Clicks: XCTestCase {
                override func setUp() async throws {
                    let environment = ProcessInfo.processInfo.environment
                    \(setUp)
                }
                /// Says app.typeKey(",") in its comment.
                func testClick() { app.buttons["Go"].click(); app.typeKey(",", modifierFlags: .command) }
            }
            """
        }
        let skipped = source(skip + "\n app.launch()")
        let late = source("app.launch()\n" + skip)
        let none = source("app.launch()")

        // Act
        let found = [
            GlobalInputTests.findings(in: (path: "Tests/XCUI/A/Clicks.swift", text: skipped)),
            GlobalInputTests.findings(in: (path: "Tests/XCUI/A/Clicks.swift", text: late)),
            GlobalInputTests.findings(in: (path: "Tests/XCUI/A/Clicks.swift", text: none)),
            GlobalInputTests.findings(in: (path: "Tests/Other/Clicks.swift", text: skipped)),
        ]

        // Assert
        let both = ["an XCUI pointer event", "an XCUI key event"]
        #expect(found[0].isEmpty, "\(found[0])")
        #expect(found[1] == both.map { "Tests/XCUI/A/Clicks.swift:\($0)" })
        #expect(found[2] == both.map { "Tests/XCUI/A/Clicks.swift:\($0)" })
        #expect(found[3] == both.map { "Tests/Other/Clicks.swift:\($0)" })
    }

    /// Every XCUI class that launches or activates an app skips under the request before it does: an XCUI launch
    /// activates the app, which takes the person's focus.
    @Test func everyXCUIClassThatLaunchesSkipsUnderTheRequest() throws {
        // Arrange
        let files = try ScreenRuleSource.swiftFiles(under: "Tests/XCUI")

        // Act
        let unskipped = files.flatMap { file in
            let skipping = XCUIRequestSkip.skippingTypes(in: file.text)
            return SwiftDeclarations(file.text).functions.filter { function in
                SwiftDeclarations.code(function.body).contains(XCUIRequestSkip.launches)
                    && !skipping.contains(SwiftDeclarations.lastComponent(function.type) ?? "")
            }.map { "\(file.path):\($0.name)" }
        }

        // Assert
        #expect(!files.isEmpty)
        #expect(unskipped.isEmpty, "\(unskipped)")
    }
}

/// The classes of an XCUI file that skip while the run asks for the built-in display: their `setUp` throws `XCTSkip`
/// when `FABRIC_WINDOW_SCREEN` is `builtin`, before any launch or activation in it.
enum XCUIRequestSkip {
    /// The skip, as the XCUI classes write it (the bundle imports no Fabric module, so it reads the variable itself).
    static var skip: Regex<Substring> {
        #/environment\["FABRIC_WINDOW_SCREEN"\]\?\.lowercased\(\)\s*==\s*"builtin"\s*\{\s*throw\s+XCTSkip\(/#
    }

    /// An XCUI launch or activation, which takes the person's focus.
    static var launches: Regex<Substring> {
        #/\.launch\(\s*\)|\.activate\(\s*\)/#
    }

    /// The names of the types of `text` whose `setUp` skips first.
    static func skippingTypes(in text: String) -> Set<String> {
        Set(
            SwiftDeclarations(text).functions.filter { $0.name == "setUp" }.compactMap { function -> String? in
                guard let skipped = function.body.firstMatch(of: skip) else {
                    return nil
                }
                // The blanked code keeps every character's place, so the two offsets compare.
                let code = SwiftDeclarations.code(function.body)
                let skipAt = function.body.distance(from: function.body.startIndex, to: skipped.range.lowerBound)
                if let launch = code.firstMatch(of: launches), code.distance(from: code.startIndex, to: launch.range.lowerBound) < skipAt {
                    return nil
                }
                return SwiftDeclarations.lastComponent(function.type)
            })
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
/// role or a probe, where macOS may show a Keychain dialog, carries `.mayShowAKeychainDialog`; one that registers the
/// job through `SMAppService` (every check that starts both roles), whose "Background Items Added" notification macOS
/// may show, carries `.registersABackgroundItem`. A check whose subject is activation or key state (a role activating
/// itself or handing its activation on, a Finder-style open, the glass shell, which the glass checks measure as the
/// frontmost app and make key, put in full screen or put back in front) carries `.takesFocus`, which skips it whenever
/// the run asks for the built-in display. A check reaches one directly or through
/// any helper of the suite: a helper that reaches one makes every caller reach it. A call is a helper's when it names
/// it on the helper's own type (`ResponseTrial.run(`), bare or on `self` or `Self` inside that type (an extension of
/// `PlatformChecks.AgentAccessProbes` is inside `AgentAccessProbes`), or, for a helper that is not static, on a value
/// (`run.measure(`); a helper passed by name on its type or `Self` (`leg.run(listening: Self.listening)`) counts as
/// called; a call on another type (`Processes.run(`) or on a value to a static helper (`process.run(`) is not.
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

    /// The rules.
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
            Rule(trait: ".registersABackgroundItem", reaches: [#/perform\(\s*"register"/#]),
            Rule(
                trait: ".takesFocus",
                reaches: [
                    #/perform\(\s*"(?:openFreshInstance|fullScreen|key|restoreFrame)"/#, #/mode:\s*\.likeFinder\b/#, #/"--platform-probe=glass-shell"/#,
                ]),
        ]
    }

    /// The rule of `trait`.
    static func rule(_ trait: String) -> Rule {
        rules.first { $0.trait == trait } ?? Rule(trait: trait, reaches: [])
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
    /// static. A type is named by its last component, so an extension of `Outer.Inner` is inside `Inner`. A callee
    /// named without a call on its own type or `Self` (`Self.listening` passed as a function) counts as called.
    static func call(in caller: SwiftDeclarations.Function, reaches callee: SwiftDeclarations.Function) -> Bool {
        let body = Array(caller.body)
        let ownType = SwiftDeclarations.lastComponent(callee.type)
        let sameType = SwiftDeclarations.lastComponent(caller.type) == ownType
        return calls(callee, in: body, ownType: ownType, sameType: sameType) || references(callee, in: body, ownType: ownType, sameType: sameType)
    }

    /// Whether `body` names `callee` as a function value on its own type or on `Self` inside it, not followed by `(`.
    private static func references(_ callee: SwiftDeclarations.Function, in body: [Character], ownType: String?, sameType: Bool) -> Bool {
        let needle = Array(callee.name)
        var start = 0
        while let found = SwiftDeclarations.find(needle, in: body, from: start) {
            start = found + needle.count
            let after = start < body.count ? body[start] : " "
            guard found > 1, body[found - 1] == ".", !SwiftDeclarations.isIdentifier(after), after != "(" else {
                continue
            }
            var qualifierStart = found - 1
            while qualifierStart > 0, SwiftDeclarations.isIdentifier(body[qualifierStart - 1]) {
                qualifierStart -= 1
            }
            let qualifier = String(body[qualifierStart..<(found - 1)])
            if (qualifier == "Self" && sameType) || (qualifier.first?.isUppercase == true && qualifier == ownType) {
                return true
            }
        }
        return false
    }

    /// Whether `body` calls `callee` as `call(in:reaches:)` describes.
    private static func calls(_ callee: SwiftDeclarations.Function, in body: [Character], ownType: String?, sameType: Bool) -> Bool {
        let needle = Array(callee.name + "(")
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

    /// A check in an extension of a nested type reaches a helper of that type called on `Self`, and one that passes the
    /// helper by name (`Self.listening`) reaches it as well; the trait satisfies both, and a value of the same name on
    /// another type reaches nothing.
    @Test func checksInAnExtensionOrPassingAHelperByNameNeedTheirTraits() {
        // Arrange
        let source = """
            extension Outer {
                struct Probes {
                    static func listening() async throws { _ = try await bundle.perform("register", on: .app) }
                }
            }
            extension Outer.Probes {
                @Test func viaSelf() async throws { _ = try await Self.listening() }
                @Test func byName() async throws { try await Leg.run(listening: Self.listening) }
                @Test func elsewhere() async throws { _ = Other.listening; _ = config.listening }
                @Test(.registersABackgroundItem) func traced() async throws { try await Leg.run(listening: Self.listening) }
            }
            """
        let files = [(path: "Checks.swift", text: source)]

        // Act
        let untraited = Self.untraited(Self.rule(".registersABackgroundItem"), in: files)

        // Assert
        #expect(untraited == ["Checks.swift:viaSelf", "Checks.swift:byName"])
    }

    /// The focus and registration rules find what they name: a role's activation, the glass shell's launch and its
    /// `fullScreen`, `key` and `restoreFrame`, a Finder-style open and a registration; not the `keychain` command or a
    /// new-instance open.
    @Test func focusAndRegistrationRulesFindTheirCalls() {
        // Arrange
        let focus = Self.rule(".takesFocus")
        let registration = Self.rule(".registersABackgroundItem")
        let reaching = [
            #"bundle.perform("openFreshInstance", on: .agent, argument: "7")"#, #"shell.perform("fullScreen", argument: "on")"#,
            #"shell.perform("key", argument: nil)"#, #"shell.perform("restoreFrame", argument: before)"#, "driver.open(path, mode: .likeFinder)",
            #"configuration.arguments = ["--platform-probe=glass-shell"]"#,
        ]
        let other = [#"bundle.perform("keychain", on: .agent, argument: "read")"#, "driver.open(path, mode: .newInstance)", #"shell.perform("keyed", argument: nil)"#]

        // Act
        let missed = reaching.filter { sample in !focus.reaches.contains { sample.contains($0) } }
        let wrong = other.filter { sample in focus.reaches.contains { sample.contains($0) } }
        let registers = registration.reaches.contains { #"_ = try await perform("register", on: .app)"#.contains($0) }

        // Assert
        #expect(missed.isEmpty, "\(missed)")
        #expect(wrong.isEmpty, "\(wrong)")
        #expect(registers)
    }
}

/// Nothing of a run that asks for the built-in display takes the person's focus (the owner's rule of 2026-11-09): every
/// LaunchServices open of a test, a tool or the driver keeps the app in the background (`open -g`); no
/// `NSWorkspace.OpenConfiguration` of the test code, the driver or the probe sets `activates` to `true`, so each asks
/// `WindowScreenRequest.allowsActivation` or `ProbeFocus.mayActivate`; the probe, the driver and the suites activate an
/// app only where that is checked first; and every suite of the opt-in `gui` system tests is skipped under the request
/// (`.skippedUnderTheScreenRequest`), since its checks launch the app, have it activate for a clicked notification or
/// hand its activation on, post real notifications and copy items into the login keychain.
@Suite
struct FocusSourceTests {
    /// The folders whose Swift and shell sources are read.
    static let scanned = ["Sources", "Tests", "scripts"]

    /// Every `/usr/bin/open` of a Swift source whose arguments (up to the list's first `]`) lack `-g`, and every shell
    /// line that runs `open` without `-g`, as `path:line`.
    static func backgroundlessOpens(in file: (path: String, text: String)) -> [String] {
        var found: [String] = []
        let lines = file.text.split(separator: "\n", omittingEmptySubsequences: false)
        if file.path.hasSuffix(".swift") {
            for match in file.text.matches(of: #/"/usr/bin/open"/#) {
                let rest = file.text[match.range.upperBound...]
                let arguments = rest[..<(rest.firstIndex(of: "]") ?? rest.endIndex)]
                if !arguments.contains(#""-g""#) {
                    found.append("\(file.path):\(file.text[..<match.range.lowerBound].count { $0 == "\n" } + 1)")
                }
            }
        } else {
            for (index, line) in lines.enumerated() where !line.trimmingPrefix(while: \.isWhitespace).hasPrefix("#") {
                if line.contains(shellOpen), !line.contains(#/\s-[A-Za-z]*g/#) {
                    found.append("\(file.path):\(index + 1)")
                }
            }
        }
        return found
    }

    /// A shell command that runs `open`: at the start of a line (after `run` or `exec`), or anywhere with a flag.
    static var shellOpen: Regex<Substring> {
        #/^\s*(?:run\s+|exec\s+)?(?:/usr/bin/)?open\s|(?:^|[\s;&|(])(?:/usr/bin/)?open\s+-[A-Za-z]/#
    }

    /// An activation of an app: the process's own, a running app's, or one ignoring the others.
    static var activation: Regex<Substring> {
        #/\b(?:NSApplication\.shared|NSApp)\.activate\(|\bapplication\.activate\(|\.activate\(\s*(?:from|options|ignoringOtherApps)\s*:/#
    }

    /// The functions that may activate, by `path:function`, each with its reason.
    static let activators: [String: String] = [
        "Sources/FabricPlatformProbe/Launch/ProbeFocus.swift:activate": "activates only while ProbeFocus.mayActivate holds",
        "Sources/FabricPlatformProbe/Probes/ActivationProbe.swift:perform":
            "the activation hand-over, which ActivationHandOver.start begins only while ProbeFocus.mayActivate holds",
    ]

    /// Every LaunchServices open in Sources, Tests and scripts passes `-g`.
    @Test func everyOpenKeepsTheAppInTheBackground() throws {
        // Arrange
        let files = try Self.scanned.flatMap { try ScreenRuleSource.files(under: $0, extensions: ["swift", "sh"], excluding: ["scripts/research"]) }

        // Act
        let found = files.filter { $0.path != GlobalInputTests.ownPath && $0.text.contains("open") }.flatMap(Self.backgroundlessOpens)

        // Assert
        #expect(found.isEmpty, "\(found)")
    }

    /// No test, tool, driver or probe opens an app activated without asking whether the run allows it.
    @Test func noOpenActivatesUnconditionally() throws {
        // Arrange
        let folders = ["Sources/FabricTestDriver", "Sources/FabricPlatformProbe", "Tests"]
        let files = try folders.flatMap { try ScreenRuleSource.swiftFiles(under: $0, excluding: [GlobalInputTests.ownPath]) }

        // Act
        let found = files.filter { $0.text.contains("activates") && SwiftDeclarations.code($0.text).contains(#/\.activates\s*=\s*true\b/#) }.map(\.path)

        // Assert
        #expect(found.isEmpty, "\(found)")
    }

    /// The probe, the driver, the platform suite and the system suites activate an app only in the allowed functions,
    /// and the probe's hand-over begins only after its check.
    @Test func activationHappensOnlyWhereTheRunAllowsIt() throws {
        // Arrange
        let folders = ["Sources/FabricPlatformProbe", "Sources/FabricTestDriver", "Tests/Platform", "Tests/FabricSystemTests"]
        let files = try folders.flatMap { try ScreenRuleSource.swiftFiles(under: $0) }

        // Act
        let found = Set(
            files.filter { $0.text.contains("activate(") }.flatMap { file in
                SwiftDeclarations(file.text).functions.filter { SwiftDeclarations.code($0.body).contains(Self.activation) }.map { "\(file.path):\($0.name)" }
            })
        let handOver = try String(
            contentsOf: Tooling.repositoryRoot.appending(path: "Sources/FabricPlatformProbe/Probes/ActivationProbe.swift"), encoding: .utf8)
        let start = SwiftDeclarations(handOver).functions.first { $0.type == "ActivationHandOver" && $0.name == "start" }

        // Assert
        #expect(found == Set(Self.activators.keys), "\(found.subtracting(Self.activators.keys))")
        #expect(start?.body.contains(#/guard ProbeFocus\.mayActivate else \{\s*return\s*\}/#) == true)
    }

    /// Every suite of the opt-in `gui` system tests carries the skip under the request.
    @Test func everyGuiSuiteIsSkippedUnderTheRequest() throws {
        // Arrange
        let files = try ScreenRuleSource.swiftFiles(under: "Tests/FabricSystemTests")

        // Act
        let suites = files.flatMap { file in Self.suiteAttributes(of: file.text).filter { $0.contains("GuiSuite.isOptedIn") }.map { (file.path, $0) } }
        let unskipped = suites.filter { !$0.1.contains(".skippedUnderTheScreenRequest") }.map(\.0)

        // Assert
        #expect(!suites.isEmpty)
        #expect(unskipped.isEmpty, "\(unskipped)")
    }

    /// The attributes of each `@Suite` of `text`: from `@Suite` to the declaration it marks.
    static func suiteAttributes(of text: String) -> [String] {
        text.ranges(of: "@Suite").map { range in
            let rest = text[range.lowerBound...]
            let end = rest.firstMatch(of: #/\b(?:struct|final class|class|enum|actor|extension)\s/#)?.range.lowerBound ?? rest.endIndex
            return String(rest[..<end])
        }
    }

    /// The scans find what they name: an open without `-g` in Swift and in a shell script, an activation of each kind,
    /// and a suite's attributes; an open with `-g` and a dispatch source's activation are not found.
    @Test func theScansFindWhatTheyName() {
        // Arrange
        let swift = #"try Processes.tool("/usr/bin/open", ["-n"] + arguments)"# + "\n" + #"try Processes.tool("/usr/bin/open", ["-g", "-n"])"#
        let shell = "open -n \"$app\"\n    open -g -n \"$app\"\necho \"cannot open $file\"\n# open -n \"$app\"\n"
        let activations = ["NSApplication.shared.activate()", "NSApp.activate()", "application.activate()", "target.activate(from: .current)"]
        let suite = "@Suite(.serialized, .enabled(if: GuiSuite.isOptedIn))\nstruct Checks {}"

        // Act
        let swiftFound = Self.backgroundlessOpens(in: (path: "A.swift", text: swift))
        let shellFound = Self.backgroundlessOpens(in: (path: "a.sh", text: shell))
        let missed = activations.filter { !$0.contains(Self.activation) }

        // Assert
        #expect(swiftFound == ["A.swift:1"])
        #expect(shellFound == ["a.sh:1"])
        #expect(missed.isEmpty, "\(missed)")
        #expect(!"source.activate()".contains(Self.activation))
        #expect(Self.suiteAttributes(of: suite) == ["@Suite(.serialized, .enabled(if: GuiSuite.isOptedIn))\n"])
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

    /// `text` with comments and string contents blanked (`masked`), every character in its place.
    static func code(_ text: String) -> String {
        String(masked(Array(text)))
    }

    /// The last component of a type's name (`Inner` of `Outer.Inner`), so an extension of a nested type names it as its
    /// declaration does.
    static func lastComponent(_ type: String?) -> String? {
        type?.split(separator: ".").last.map(String.init)
    }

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
