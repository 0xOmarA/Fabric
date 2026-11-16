import FabricTestScratchTesting
import Foundation
import Testing

/// The owner's rule of 2026-11-09 read off the source of the opt-in suites and the code they start: the test driver
/// opens no other app's window and takes no focus while the run asks for the built-in display, each opening behind one
/// check of `SystemWindowGate` (`DriverBackstopTests`); every platform check that reaches such a window, takes the
/// person's focus or registers a background item carries the trait that skips it then (`PlatformSkipTraitTests`); and
/// the probe and the suites activate an app only where the run allows it, and every gui suite skips under the request
/// (`FocusSourceTests`). Each reads only folders whose changes select FabricToolingTests (scripts/test-runtime-edges.txt)
/// and runs nothing. What must hold wherever the code lies (no global input, no XCUI input or launch outside a class that
/// skips, no open without `-g`, no `activates = true` in test code) is lint L45, which the merge gate runs on every
/// change.
enum ScreenRuleSource {
    /// The Swift files under `folder` of the repository, by path relative to the root, sorted; paths starting with an
    /// entry of `excluded` are left out.
    static func swiftFiles(under folder: String, excluding excluded: [String] = []) throws -> [(path: String, text: String)] {
        let root = Tooling.repositoryRoot.standardizedFileURL.path(percentEncoded: false)
        let base = Tooling.repositoryRoot.appending(path: folder, directoryHint: .isDirectory)
        guard let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else {
            return []
        }
        var found: [(path: String, text: String)] = []
        for case let url as URL in walker where url.pathExtension == "swift" {
            let path = String(url.standardizedFileURL.path(percentEncoded: false).dropFirst(root.count)).trimmingPrefix("/")
            guard !excluded.contains(where: { path.hasPrefix($0) }) else {
                continue
            }
            found.append((String(path), try String(contentsOf: url, encoding: .utf8)))
        }
        return found.sorted { $0.path < $1.path }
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
/// may show, carries `.registersABackgroundItem`. Those four skip a check only while another display is attached. A check that
/// takes the person's focus carries `.takesFocus`, which skips it whenever the run asks for the built-in display, with
/// one display or more: its subject is activation or key state (a role activating itself or handing its activation on,
/// a Finder-style open, the glass shell, which the glass checks measure as the frontmost app and make key, put in full
/// screen or put back in front), or it drives System Settings or Control Center (which come forward), clicks, replies
/// to or acts on a notification (macOS activates the role that receives a click, and the reply field and the Options
/// menu take the keyboard), shows a notice or may raise a Keychain dialog (modal windows that come forward), or opens a
/// file in a new window of a named app (`open -a`, AA-P7's Terminal and iTerm2 legs), which becomes that app's key
/// window and takes the keystrokes when the person is typing in it. A posted banner takes no focus. A check reaches one directly or through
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

    /// What reaches System Settings or Control Center: a Login Items, notification, Focus or display setting, a tree
    /// dump that opens a pane or presses a menu-bar extra.
    static var settingsReaches: [Regex<Substring>] {
        [
            #/\breadLoginItem\(/#, #/\bsetLoginItem\(/#, #/\.setNotificationSetting\(/#, #/\bremoveNotificationSettings\(/#, #/\.setFocus\(/#, #/\breadFocus\(/#,
            #/\.setDisplaySetting\(/#, #/\bchange\(\s*\.(?:glassTint|sidebarIconSize|reduceTransparency|increaseContrast)\(/#, #/\.openURL\(/#, #/\.pressMenuExtra\(/#,
        ]
    }

    /// What answers a notification: a click (macOS activates the role that receives it), a reply (the banner's reply
    /// field takes the keyboard) or an action pressed through the banner's Options menu.
    static var answerReaches: [Regex<Substring>] {
        [#/\.clickNotification\(/#, #/\.replyToNotification\(/#, #/\.pressNotificationAction\(/#]
    }

    /// What may raise a Keychain dialog: the scratch bundle's login-keychain items read or written from a role, a probe
    /// or a shell-launched process.
    static var keychainReaches: [Regex<Substring>] {
        [#/perform\(\s*"keychain"/#, #/runFromShell\(\s*"keychain-/#, #/runThroughLaunchServices\(\s*"keychain-(?:read|write)"/#]
    }

    /// What opens a file in a new window of a named app (`open -a`, a Terminal or iTerm2 leg of AA-P7): the window
    /// becomes the app's key window and takes the keystrokes when the app is the one the person is typing in, which
    /// `-g` does not stop.
    static var namedAppOpens: Regex<Substring> {
        #/"\/usr\/bin\/open",\s*\[[^\]]*"-a"/#
    }

    /// The rules. `.takesFocus` is reached by an activation or key state of the scratch bundle, by an open into a named
    /// app, and by everything that opens System Settings or Control Center, answers a notification, raises a notice or
    /// may raise a Keychain dialog, since each takes the person's focus with one display or more.
    static var rules: [Rule] {
        [
            Rule(trait: ".opensSystemSettingsOrControlCenter", reaches: settingsReaches),
            Rule(
                trait: ".showsSystemNotificationUI",
                reaches: [#/perform\(\s*"post"/#, #/"requestAuthorization"/#, #/\banswerPermissionPrompt\(/#, #/\bSystemNotice\(/#] + answerReaches),
            Rule(trait: ".mayShowAKeychainDialog", reaches: keychainReaches),
            Rule(trait: ".registersABackgroundItem", reaches: [#/perform\(\s*"register"/#]),
            Rule(
                trait: ".takesFocus",
                reaches: [
                    #/perform\(\s*"(?:openFreshInstance|fullScreen|key|restoreFrame)"/#, #/mode:\s*\.likeFinder\b/#, #/"--platform-probe=glass-shell"/#,
                    #/\bSystemNotice\(/#, namedAppOpens,
                ] + settingsReaches + answerReaches + keychainReaches),
        ]
    }

    /// The rule of `trait`.
    static func rule(_ trait: String) -> Rule {
        rules.first { $0.trait == trait } ?? Rule(trait: trait, reaches: [])
    }

    /// Helpers that reach a window only on a path the backstops refuse, never a check's own: authorising the scratch
    /// bundle never asks for the permission (no check raises its prompt, product owner 2026-11-09) and opens System
    /// Settings only while the permission is denied, through the driver's `setNotificationSetting`, which
    /// `SystemWindowGate` refuses whenever the run asks for the built-in display, with one display or more
    /// (`ScratchBundle.ensureNotificationsAuthorized`, `everyBackstopOnlyHelperNeverAsksForThePermission`).
    static let backstopOnly: Set<String> = ["ensureNotificationsAuthorized"]

    /// Where each helper of `backstopOnly` lies, and what it must never reach: the request and the prompt's answer.
    static var backstopRefusals: [(file: String, function: String, asks: Regex<Substring>)] {
        [
            (file: "Tests/Platform/Support/ScratchBundle.swift", function: "ensureNotificationsAuthorized", asks: #/"requestAuthorization"|answerPermissionPrompt\(/#)
        ]
    }

    /// Each helper the trait analysis leaves out never asks for the permission or answers its prompt, so the only window
    /// it can reach is System Settings through the driver, whose backstop refuses it
    /// (`DriverBackstopTests.everyBackstopReturnsTheGatesRefusalBeforeItOpens`).
    @Test func everyBackstopOnlyHelperNeverAsksForThePermission() throws {
        // Arrange
        let root = Tooling.repositoryRoot

        // Act
        var asking: [String] = []
        var missing: [String] = []
        for refusal in Self.backstopRefusals {
            let text = try String(contentsOf: root.appending(path: refusal.file), encoding: .utf8)
            guard let body = SwiftDeclarations(text).functions.first(where: { $0.name == refusal.function })?.body else {
                missing.append("\(refusal.file):\(refusal.function)")
                continue
            }
            if body.firstRange(of: refusal.asks) != nil {
                asking.append("\(refusal.file):\(refusal.function)")
            }
        }

        // Assert
        #expect(Set(Self.backstopRefusals.map(\.function)) == Self.backstopOnly)
        #expect(missing.isEmpty, "\(missing)")
        #expect(asking.isEmpty, "\(asking)")
    }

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
    /// `fullScreen`, `key` and `restoreFrame`, a Finder-style open, each setting the driver changes or reads in System
    /// Settings or Control Center, a pane or menu-bar extra opened for a tree dump, a notification clicked, replied to or
    /// acted on, a notice, each login-keychain access and an open into a named app; and a registration. Not a
    /// new-instance open of a bundle, a posted banner or the delivered notifications listed, which take no focus, nor the
    /// permission asked, which `.showsSystemNotificationUI` covers.
    @Test func focusAndRegistrationRulesFindTheirCalls() {
        // Arrange
        let focus = Self.rule(".takesFocus")
        let registration = Self.rule(".registersABackgroundItem")
        let reaching = [
            #"bundle.perform("openFreshInstance", on: .agent, argument: "7")"#, #"shell.perform("fullScreen", argument: "on")"#,
            #"shell.perform("key", argument: nil)"#, #"shell.perform("restoreFrame", argument: before)"#, "driver.open(path, mode: .likeFinder)",
            #"configuration.arguments = ["--platform-probe=glass-shell"]"#, "driver.readLoginItem(bundle.loginItem)",
            "driver.change(.setLoginItem(item, enabled: false))", "driver.change(.setNotificationSetting(app: app, setting: setting))",
            "driver.removeNotificationSettings(of: app)", "driver.change(.setFocus(state: .off))", "driver.readFocus()",
            "driver.change(.setDisplaySetting(.reduceTransparency, on: true))", "driver.change(.glassTint(.clear))",
            #"driver.answer(to: .dumpTree(.openURL("x-apple.systempreferences:")))"#, #"driver.answer(to: .dumpTree(.pressMenuExtra("clock")))"#,
            ".clickNotification(match: match, scope: scope, watch: watch)", ".replyToNotification(match: match, scope: scope, text: text, watch: watch)",
            #".pressNotificationAction(match: match, scope: scope, action: "Mark as Read", watch: watch)"#, "let notice = try SystemNotice(text)",
            #"bundle.perform("keychain", on: .agent, argument: "read")"#, #"bundle.runFromShell("keychain-write")"#,
            #"bundle.runThroughLaunchServices("keychain-read")"#, #"try Processes.tool("/usr/bin/open", ["-g", "-a", app, script.path()])"#,
            #"try Processes.tool("/usr/bin/open", ["-g", "-a", "Terminal", path])"#,
        ]
        let other = [
            "driver.open(path, mode: .newInstance)", #"shell.perform("keyed", argument: nil)"#, #"bundle.perform("post", on: .app, argument: "n")"#,
            #"send("requestAuthorization", to: .app)"#, #"bundle.perform("listDelivered", on: .agent)"#,
            #"try Processes.tool("/usr/bin/open", ["-g", "-n"] + LaunchForwarding.openArguments() + [app.path()])"#,
        ]

        // Act
        let missed = reaching.filter { sample in !focus.reaches.contains { sample.contains($0) } }
        let wrong = other.filter { sample in focus.reaches.contains { sample.contains($0) } }
        let registers = registration.reaches.contains { #"_ = try await perform("register", on: .app)"#.contains($0) }

        // Assert
        #expect(missed.isEmpty, "\(missed)")
        #expect(wrong.isEmpty, "\(wrong)")
        #expect(registers)
    }

    /// A check that changes a setting in System Settings, clicks a notification or may raise a Keychain dialog needs
    /// `.takesFocus` besides the trait of the window it shows: the window trait alone skips it only while another
    /// display is attached, and the click, the pane and the dialog take the person's focus with the built-in display alone too.
    @Test func checksThatTakeFocusThroughAnotherAppNeedTakesFocus() {
        // Arrange
        let source = """
            struct Checks {
                @Test(.opensSystemSettingsOrControlCenter) func loginItem() async throws { _ = try driver.readLoginItem(item) }
                @Test(.showsSystemNotificationUI) func click() async throws { _ = try driver.answer(to: .clickNotification(match: m, scope: s, watch: w)) }
                @Test(.mayShowAKeychainDialog) func custody() async throws { _ = try await bundle.perform("keychain", on: .agent, argument: "read") }
                @Test(.showsSystemNotificationUI) func post() async throws { _ = try await bundle.perform("post", on: .app, argument: "n") }
                @Test(.opensSystemSettingsOrControlCenter, .takesFocus) func traced() async throws { _ = try driver.readLoginItem(item) }
            }
            """
        let files = [(path: "Checks.swift", text: source)]

        // Act
        let untraited = Self.untraited(Self.rule(".takesFocus"), in: files)

        // Assert
        #expect(untraited == ["Checks.swift:loginItem", "Checks.swift:click", "Checks.swift:custody"])
    }

    /// A platform function that opens a file in a new window of a named app records the focus skip first: it decides
    /// `UnplacedWindows.focusIsRuledOut` before the open, so a leg run without its check's trait (another caller, a trait
    /// dropped) still opens no window under the request.
    @Test func everyOpenIntoANamedAppChecksTheFocusRuleFirst() throws {
        // Arrange
        let files = try Self.platformFiles()

        // Act
        let openers = files.flatMap { file in
            SwiftDeclarations(file.text).functions.filter { $0.body.contains(Self.namedAppOpens) }.map { (path: file.path, function: $0) }
        }
        let unguarded = openers.filter { entry in
            guard let open = entry.function.body.firstRange(of: Self.namedAppOpens),
                let check = entry.function.body.firstRange(of: "UnplacedWindows.focusIsRuledOut ? UnplacedWindows.focusSkipReason")
            else {
                return true
            }
            return check.lowerBound > open.lowerBound
        }

        // Assert
        #expect(openers.map(\.path) == ["Tests/Platform/AgentAccess/Probes/HostKindLegs.swift"])
        #expect(unguarded.isEmpty, "\(unguarded.map { "\($0.path):\($0.function.name)" })")
    }

    /// Each trait of the rules skips on its condition with its recorded reason, as `Tests/Platform/Support/UnplacedWindows.swift`
    /// must write them: the focus trait runs only while the focus is not ruled out, the four window traits only while
    /// the windows are not; and the two rule-outs read the run's environment through `WindowScreenRequest`. The platform
    /// target runs only opt-in, so a dropped `!` would otherwise fail nothing.
    @Test func everySkipTraitSkipsOnItsCondition() throws {
        // Arrange
        let text = try String(
            contentsOf: Tooling.repositoryRoot.appending(path: "Tests/Platform/Support/UnplacedWindows.swift"), encoding: .utf8)
        let focus = #/\{\s*!UnplacedWindows\.focusIsRuledOut\s*\}/#
        let windows = #/\{\s*await MainActor\.run \{ !UnplacedWindows\.areRuledOut \}\s*\}/#
        let expected: [String: (reason: String, condition: Regex<Substring>)] = [
            ".takesFocus": ("skipped(takesFocus): ", focus), ".registersABackgroundItem": ("skipped(windowOffTheBuiltInDisplay): ", windows),
            ".mayShowAKeychainDialog": ("skipped(windowOffTheBuiltInDisplay): ", windows),
            ".showsSystemNotificationUI": ("skipped(windowOffTheBuiltInDisplay): ", windows),
            ".opensSystemSettingsOrControlCenter": ("skipped(windowOffTheBuiltInDisplay): ", windows),
        ]

        // Act
        let wrong = expected.keys.sorted().filter { trait in
            guard let body = Self.body(of: "static var \(trait.dropFirst()): Self", in: text), let want = expected[trait] else {
                return true
            }
            return !body.contains(".enabled(\n            \"" + want.reason) || !body.contains(want.condition)
        }
        let focusRule = Self.body(of: "static var focusIsRuledOut: Bool", in: text) ?? ""
        let windowRule = Self.body(of: "@MainActor static var areRuledOut: Bool", in: text) ?? ""

        // Assert
        #expect(Set(expected.keys) == Set(Self.rules.map(\.trait)))
        #expect(wrong.isEmpty, "\(wrong)")
        #expect(focusRule.contains(#/\{\s*!WindowScreenRequest\.allowsActivation\(ProcessInfo\.processInfo\.environment\)\s*\}/#))
        #expect(windowRule.contains(#/return WindowScreenRequest\.forbidsUnplacedWindows\(ProcessInfo\.processInfo\.environment, displays: displays\)/#))
    }

    /// The text from `head` to the brace that closes the body it opens, braces in comments and strings not counted;
    /// nil when `text` has no `head` followed by a body.
    static func body(of head: String, in text: String) -> String? {
        let characters = Array(text)
        let masked = SwiftDeclarations.masked(characters)
        guard let start = SwiftDeclarations.find(Array(head), in: characters, from: 0),
            let open = SwiftDeclarations.find(["{"], in: masked, from: start + head.count), let close = SwiftDeclarations.matching(masked, open)
        else {
            return nil
        }
        return String(characters[start...close])
    }

    /// AA-P7's `ssh` leg never asks an SSH agent, whose approval prompt (1Password's agent shows one) would come forward
    /// in a window of its own: every `ssh` the platform suite runs takes `HostLeg.sshOptions`, which pass
    /// `IdentityAgent=none` beside `BatchMode=yes`.
    @Test func everySshOfThePlatformSuiteAsksNoAgent() throws {
        // Arrange
        let files = try Self.platformFiles()

        // Act
        let functions = files.flatMap { file in SwiftDeclarations(file.text).functions.map { (path: file.path, function: $0) } }
        let runners = functions.filter { $0.function.body.contains(#""/usr/bin/ssh""#) }
        let without = runners.filter { !$0.function.body.contains("Self.sshOptions(scratch: scratch)") }.map { "\($0.path):\($0.function.name)" }
        let options = functions.first { $0.function.type == "HostLeg" && $0.function.name == "sshOptions" }?.function.body ?? ""

        // Assert
        #expect(!runners.isEmpty)
        #expect(without.isEmpty, "\(without)")
        #expect(options.contains(#""-o", "BatchMode=yes""#) && options.contains(#""-o", "IdentityAgent=none""#), "\(options)")
    }

    /// AA-P7's legs as the suite writes them: a check that runs its leg in a new window of a terminal app
    /// (`runInANewWindow`, which opens the script with `open -a`) needs `.takesFocus`, and the trait satisfies it; a
    /// check whose leg runs through `run`, which starts the windowless hosts, does not.
    @Test func aLegOpenedInATerminalAppsWindowNeedsTakesFocus() {
        // Arrange
        let source = """
            enum HostLeg {
                case terminal, tmux
                func run(listening: () async throws -> Listening) async throws -> LegOutcome {
                    try await measure(listening: listening, refusal: nil) { script, scratch in try start(script, scratch: scratch) }
                }
                func runInANewWindow(listening: () async throws -> Listening) async throws -> LegOutcome {
                    try await measure(listening: listening, refusal: nil) { script, _ in
                        try Processes.tool("/usr/bin/open", ["-g", "-a", app, script.path(percentEncoded: false)])
                    }
                }
                private func start(_ script: URL, scratch: URL) throws {
                    try Processes.tool("/opt/homebrew/bin/tmux", ["new-session", "-d", "/bin/sh " + script.path()])
                }
            }
            extension Outer.Probes {
                @Test(.registersABackgroundItem) func terminal() async throws { _ = try await HostLeg.terminal.runInANewWindow(listening: Self.listening) }
                @Test(.registersABackgroundItem) func tmux() async throws { _ = try await HostLeg.tmux.run(listening: Self.listening) }
                @Test(.registersABackgroundItem, .takesFocus) func traced() async throws { let leg = HostLeg.terminal; _ = try await leg.runInANewWindow(listening: Self.listening) }
            }
            """
        let files = [(path: "Checks.swift", text: source)]

        // Act
        let untraited = Self.untraited(Self.rule(".takesFocus"), in: files)

        // Assert
        #expect(untraited == ["Checks.swift:terminal"])
    }
}

/// Nothing of a run that asks for the built-in display takes the person's focus (the owner's rule of 2026-11-09): the
/// probe, the driver and the suites activate an app only where the run allows it (`ProbeFocus.mayActivate`, checked
/// first); the bundle checks launch the app as the acceptance runner does, never activated and never ended with an Apple
/// event, and the suites that would take focus (a second launch hands its activation on) or need a person are skipped
/// under the request (`.skippedUnderTheScreenRequest`) and named in scripts/expected-skips.txt. That every open passes `-g`
/// and no open configuration of test code activates unconditionally is lint L45's, since it holds in every folder.
@Suite
struct FocusSourceTests {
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

    /// The bundle checks that launch the app run in every check (the gui step, through the machine queue), so each
    /// launch is the acceptance runner's: `AppBundleRig.open` never activates and never adds to Recent Items, no other
    /// file of FabricSystemTests opens an app through LaunchServices, and none ends one with
    /// `NSRunningApplication.terminate()`, which sends the quit Apple event without the no-consent flag and so may ask the
    /// person at the Mac for Automation consent (`AppBundleRig.quitAwaitingExit` posts the app's own quit request). A suite
    /// still skipped under the request is one that needs the owner, and every test of it is named in
    /// scripts/expected-skips.txt with its reason.
    @Test func bundleChecksLaunchCopiesAsTheRunnerDoes() throws {
        // Arrange
        let files = try ScreenRuleSource.swiftFiles(under: "Tests/FabricSystemTests")
        let rig = try #require(files.first { $0.path.hasSuffix("AppRole/Support/AppBundleRig.swift") })
        let open = try #require(SwiftDeclarations(rig.text).functions.first { $0.type == "AppBundleRig" && $0.name == "open" })
        let allowed = try ExpectedSkips.read()

        // Act
        let launchers = files.filter { SwiftDeclarations.code($0.text).contains("NSWorkspace.shared.open") }.map(\.path)
        // `NSRunningApplication.terminate()` is synchronous; an awaited `terminate()` is a harness host's own stop path.
        let terminators = files.filter { file in
            SwiftDeclarations.code(file.text).split(separator: "\n").contains { $0.contains(#/\.terminate\(\s*\)/#) && !$0.contains("await ") }
        }.map(\.path)
        let ownersOnly = files.flatMap { file in
            Self.suiteAttributes(of: file.text).filter { $0.contains(".skippedUnderTheScreenRequest") }
                .compactMap { Self.suiteType(after: $0, in: file.text) }.map { (file, $0) }
        }
        let unlisted = ownersOnly.flatMap { file, suite in
            SwiftDeclarations(file.text).functions.filter { $0.isTest && $0.type == suite }.map { "FabricSystemTests.\(suite)/\($0.name)(" }
        }.filter { prefix in !allowed.keys.contains { $0.hasPrefix(prefix) } }

        // Assert
        #expect(open.body.contains("configuration.activates = false"))
        #expect(open.body.contains("configuration.addsToRecentItems = false"))
        #expect(launchers == ["Tests/FabricSystemTests/AppRole/Support/AppBundleRig.swift"], "\(launchers)")
        #expect(terminators.isEmpty, "\(terminators)")
        #expect(!ownersOnly.isEmpty)
        #expect(unlisted.isEmpty, "\(unlisted)")
    }

    /// The name of the type the suite attributes `attributes` of `text` mark.
    static func suiteType(after attributes: String, in text: String) -> String? {
        guard let range = text.range(of: attributes) else {
            return nil
        }
        return text[range.upperBound...].firstMatch(of: #/^\s*(?:struct|final class|class|enum|actor)\s+(\w+)/#).map { String($0.1) }
    }

    /// An opt-in keychain suite, whose tests would read and write the login keychain, skips whenever the run asks for
    /// the built-in display, as the platform suite's custody checks do: a Keychain dialog comes forward. The signed
    /// bundle's keychain self-tests are gone (nothing in the app dispatched them, and a test copy may not use the login
    /// keychain), so no such suite is left, and one added later is held to the same rule.
    @Test func theKeychainSuiteIsSkippedUnderTheRequest() throws {
        // Arrange
        let files = try ScreenRuleSource.swiftFiles(under: "Tests/FabricAccountTests")

        // Act
        let suites = files.flatMap { file in
            Self.suiteAttributes(of: file.text).filter { $0.contains(#"["FABRIC_OPT_IN_SUITE"] == "keychain""#) }.map { (file.path, $0) }
        }
        let unskipped = suites.filter { !$0.1.contains(#/\{\s*WindowScreenRequest\.allowsActivation\(ProcessInfo\.processInfo\.environment\)\s*\}/#) }.map(\.0)

        // Assert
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

    /// The scans find what they name: an activation of each kind and a suite's attributes; a dispatch source's
    /// activation is not found.
    @Test func theScansFindWhatTheyName() {
        // Arrange
        let activations = ["NSApplication.shared.activate()", "NSApp.activate()", "application.activate()", "target.activate(from: .current)"]
        let suite = "@Suite(.serialized, .enabled(if: GuiSuite.isOptedIn))\nstruct Checks {}"

        // Act
        let missed = activations.filter { !$0.contains(Self.activation) }

        // Assert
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
