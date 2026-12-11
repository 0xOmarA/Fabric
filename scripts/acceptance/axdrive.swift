// The acceptance runner's driver: launches a bundle without activating it, and reads and operates one process's
// windows and menus through Accessibility, by process id. It never posts input events and never changes the focus of
// the person at the Mac. `scripts/acceptance.sh` compiles it once per checkout.
//
//   axdrive trusted                         prints yes or no: whether this process may use Accessibility (never prompts)
//   axdrive locked                          prints yes or no: whether the login session's screen is locked
//   axdrive capturable                      prints yes or no: whether this Mac already lets this process capture a
//                                           window's picture (CGPreflightScreenCaptureAccess; never prompts)
//   axdrive launch <app> [--hide] [--env K=V]... [--arg A]...
//                                           opens a new instance of <app> in the background (hidden with --hide)
//                                           and prints its pid
//   axdrive onscreen <pid>                  prints how many of the process's windows are on screen
//   axdrive windows                         every on-screen window as a JSON line: owner pid and name, layer, number, bounds,
//                                           and its Accessibility title. A sign-in sheet or browser window another
//                                           process draws for the app is found by diffing this list around the action
//                                           that opens it; every other command then drives it by that owner's pid
//   axdrive tree <pid> [depth]              the windows' elements as JSON lines: path, role, subrole, label, actions,
//                                           and frame ([x, y, width, height] in screen points) where the element has one
//   axdrive frames <pid> <query>            every element <query> matches as a JSON line: path, role, description,
//                                           width and height in points, frame, and the names of its custom actions
//   axdrive lines <pid> <query>            a text element's lines as VoiceOver reads them (its attributed text,
//                                           AXAttributedStringForRange over the whole value): one JSON line each
//                                           with its text, list prefix, index and level, quote level, the fonts and
//                                           whether a run is struck through or underlined; a read, no input
//   axdrive audit <pid> [depth]             the windows' elements as JSON lines for an accessibility audit: each
//                                           element once, with how its parent reaches it (`via`: children, rows or
//                                           navigation, the parent's AXChildren, AXRows or AXChildrenInNavigationOrder),
//                                           whether its AXParent names that parent, the parent's raw counts of each,
//                                           its frame, its AXTitleUIElement's text and which attributes are settable
//   axdrive press <pid> <query>             performs AXPress on the first element matching <query>
//   axdrive action <pid> <query> <action>   performs <action> on it
//   axdrive set <pid> <query> <text>        sets its AXValue
//   axdrive set-date <pid> <query> <secs>   sets its AXValue to the date <secs> after 1970 (a calendar's day)
//   axdrive focus <pid> <query>             sets its AXFocused
//   axdrive insert <pid> <query> <text>     sets its AXFocused, then inserts <text> at the selection of the element
//                                           that then has focus (a field's editor), as assistive tools type
//   axdrive select <pid> <query>            selects the row of the match (a row, or a cell inside one): sets the
//                                           AXSelectedRows of its table to it
//   axdrive menu <pid> <item>[/<item>...]   presses a menu bar item by its titles, such as "Fabric/Quit Fabric"; never
//                                           the Apple menu. No walk (tree, frames, audit, a query) enters the menu bar
//   axdrive click <pid> <query> [--at X,Y] [--modifiers command,shift,option,control] [--count N]
//                                           a real left click: mouse-down and mouse-up posted to <pid> alone, at the
//                                           middle of the match or X,Y points from its top-left, its window named, so
//                                           the app's hit testing decides what is reached; the pointer does not move
//   axdrive right-click <pid> <query> [--at X,Y] [--modifiers ...]
//                                           the same with the right button
//   axdrive drag <pid> <query> --from X,Y --to X,Y [--modifiers ...]
//                                           left down at --from, dragged events, left up at --to, within the match
//   axdrive popup-menu <pid> [--press <title> | --cancel]
//                                           the app's open context menu, found by a hit test inside its menu window:
//                                           its items as tree lines, or the press of the first item whose title starts
//                                           with <title>, or AXCancel on it
//   axdrive pointer                         prints where the real pointer is (x y, top-left global coordinates)
//   axdrive focused <pid>                   the element that has the keyboard in the app as a tree line (path "-"), with
//                                           its selected text range; status 3 when nothing has it
//   axdrive sounding <pid>                  prints yes or no: whether the process plays audio output now (CoreAudio)
//   axdrive dock <app>                      the Dock's item of the application bundle <app> as a JSON line: title, badge
//                                           (AXStatusLabel, empty when none) and whether it runs; exit 3 when the Dock
//                                           shows no item of it
//   axdrive open-menu <pid> <query>         opens the control's menu as an assistive client does (AXShowMenu or
//                                           AXPress), prints its items, closes it with AXCancel; only for a copy the row
//                                           brought to the front itself
//   axdrive hover <pid> <query> [--at X,Y]  moves the pointer, as the copy sees it, onto the element: mouse-moved events
//                                           posted to its own process with its window named (the real pointer stays)
//   axdrive frontmost                       prints the pid of the frontmost application
//   axdrive raise <pid>                     makes the process the frontmost application and its main window key, through
//                                           Accessibility (AXFrontmost, AXMain); the caller gives the focus back after
//   axdrive banners                         every notification Notification Center shows as a banner now, as JSON lines:
//                                           its texts and the actions it offers
//   axdrive banner <text> press             performs the default action (a click) on the banner showing <text>
//   axdrive banner <text> reply <reply>     presses the banner's Reply, sets <reply> into the field it opens and presses
//                                           its Send button (or confirms the field); never posts a key
//   axdrive place <pid> <slot> <slots> [--raise]
//                                           puts the process's standard windows at slot <slot> of <slots> on the
//                                           built-in display (never another display): un-minimised, top-left corners
//                                           on a diagonal of the display's visible area, a step of at least 12 by 8
//                                           points apart (a window larger than that leaves room for is shrunk), so
//                                           however test windows stack, each keeps its top-right and bottom-left
//                                           corners uncovered by the others and stays visible; with --raise also
//                                           raised (AXRaise orders it front without activating the app or taking the
//                                           keyboard focus). Prints `visible <percent>%` and what lies above it
//   axdrive area                            prints the built-in display's visible area as x y width height
//   axdrive scroll <pid> <query> --by POINTS [--times N] [--at X,Y]
//                                           posts N scroll-wheel events of POINTS each (positive: towards the end of a
//                                           list) to the process at the element's middle or at X,Y from its top-left,
//                                           the window under that point named, as a real click is posted; the pointer
//                                           does not move
//   axdrive resize <pid> <width> <height>   sets the app's standard window to that size through Accessibility, inside
//                                           the built-in display's visible area
//   axdrive system-note <name>              posts the distributed note <name> (app.fabric.test.<prefix>.willSleep,
//                                           didWake, pathLost or pathRestored), delivered at once: a test copy started
//                                           with FABRIC_SUITE_SYSTEM_EVENTS=<prefix> takes it as the sleep, the wake or
//                                           the network path change it names (rows E14 and G8); nothing else observes it
//   axdrive find <pid> <query>              prints the tree's JSON line of the element <query> matches, reading only
//                                           what the query tests and stopping at the match
//   axdrive texts <pid> [depth]             every element's non-empty title, description and value in the tree's order,
//                                           one JSON string a line (what the runner's App.texts() collects)
//   axdrive --in-app <socket> <command> ... the in-app backend: a test copy of the bundle started with
//                                           FABRIC_SUITE_DRIVER=<socket> answers tree, find, press, action, set, focus,
//                                           select, menu, onscreen and windows itself, walking its own accessibility
//                                           tree, with the same output and exit statuses (onscreen and windows count
//                                           only its own windows). It works while the screen is locked, when macOS
//                                           gives an outside process no windows; what it sees can differ from what
//                                           VoiceOver gets, so only the outside backend's results are the record
//   axdrive apps <bundle identifier>        the pids LaunchServices counts as applications of the identifier, one a line
//   axdrive open <app> [--env K=V]...       opens the bundle as the Finder and the Dock do (no new instance,
//                                           activating it; the environment applies only to a process LaunchServices
//                                           starts) and prints the pid LaunchServices answered
//   axdrive quit-event <pid> [logout]       sends <pid> the quit Apple event (with loginwindow's log-out reason when
//                                           `logout` is given), only after macOS says no consent would be asked for
//                                           (AEDeterminePermissionToAutomateTarget without asking), and sent with
//                                           kAEDoNotPromptForUserConsent: prints `sent`, or `would ask <status>` and
//                                           exits 5 without sending anything
//
// A query is `key=value` pairs joined by `;`: role, subrole, label (contained, ignoring case, in the title,
// description, value, placeholder, help or identifier), exact (the whole title or description), id (AXIdentifier), path
// (a path the tree printed), within (search only below that path; paths stay whole), text (contained, ignoring case, in
// the title, description, value, placeholder or identifier, as the runner's App.find matches a label) and nth (the n-th
// match, from 1). Each element's attributes come in one call, only those a command uses, and whole-tree commands keep
// several reads in flight (AXDRIVE_LANES); AXDRIVE_STATS prints the calls a command made. AppKit answers a press or a
// selection whose control goes away while it acts (an invitation's Accept) with kAXErrorFailure although it acted; that
// answer is printed and is not a failure, since every row checks the outcome from an independent side. A press on an
// element that is not enabled is refused before anything is sent: AppKit would answer it with the same kAXErrorFailure
// and do nothing, and the row would read a press that never acted as done. Exit status: 0 done, 2 no windows, 3 no
// match, 4 the action failed, 5 the app did not answer Accessibility in time (busy), 6 the element to press is not
// enabled, 8 the app did not answer a press or a select within AXDRIVE_ACTION_TIMEOUT (it may still act on it, so it is
// never sent again), 64 bad arguments.
import AppKit
import ApplicationServices
import CoreAudio
import Foundation

/// CoreGraphics' setter of an event's point within its window (not public; looked up by name once).
let windowLocationSetter: (@convention(c) (CGEvent, CGPoint) -> Void)? = {
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSetWindowLocation") else {
        return nil
    }
    return unsafeBitCast(symbol, to: (@convention(c) (CGEvent, CGPoint) -> Void).self)
}()

/// One command's run: its settings, what it prints, its error text, its status, and the Accessibility answers that
/// refused this process (kAXErrorAPIDisabled). A process started for one command (`axdrive <command> ...`) has one for
/// its whole life. The long-lived driver (`axdrive serve`) runs each request on a thread of its own with its own `Call`,
/// so what a command prints and how it ends go back to the runner, and its end ends only that thread: macOS checks a
/// process's Accessibility trust when it starts, and a freshly started process is now and then refused for a moment.
final class Call: @unchecked Sendable {
    /// The environment the command reads its settings from (AXDRIVE_TIMEOUT, ...).
    let environment: [String: String]
    /// Whether the command runs inside `axdrive serve`.
    let serving: Bool
    var out = Data()
    var err = Data()
    var status: Int32 = 0
    var refusals = 0
    /// Signalled when a served command has ended.
    let done = DispatchSemaphore(value: 0)

    init(environment: [String: String], serving: Bool) {
        self.environment = environment
        self.serving = serving
    }
}

/// The process's own call, for a process started for one command.
let processCall = Call(environment: ProcessInfo.processInfo.environment, serving: false)

/// The call this thread runs.
func currentCall() -> Call {
    (Thread.current.threadDictionary["axdrive.call"] as? Call) ?? processCall
}

/// A setting of the running call (its environment).
func setting(_ name: String) -> String? {
    currentCall().environment[name]
}

/// Prints `item` as the command's output: to standard output for a process started for one command, into the answer
/// for a served one.
func print(_ item: Any) {
    let call = currentCall()
    guard call.serving else {
        Swift.print(item)
        return
    }
    call.out.append(Data("\(item)\n".utf8))
}

/// Ends the command with `status`: the process for a process started for one command, the command's thread for a
/// served one (after handing its answer to `serve`).
func exit(_ status: Int32) -> Never {
    let call = currentCall()
    guard call.serving else {
        noteRefusals(of: call, command: CommandLine.arguments.dropFirst().first ?? "")
        Darwin.exit(status)
    }
    call.status = status
    call.done.signal()
    Thread.exit()
    fatalError("a served command's thread went on after it ended")
}

/// Counts an Accessibility answer that refused this process (kAXErrorAPIDisabled) for the running call.
func noteRefusal(_ answer: AXError) {
    if answer == .apiDisabled {
        currentCall().refusals += 1
    }
}

/// With AXDRIVE_REFUSALS=<file>, appends one line per command: its name and how many of its Accessibility answers
/// refused this process. What the runner's measurement of a process per call against one per run reads.
func noteRefusals(of call: Call, command: String) {
    guard let path = call.environment["AXDRIVE_REFUSALS"], let handle = FileHandle(forWritingAtPath: path) ?? {
        FileManager.default.createFile(atPath: path, contents: nil)
        return FileHandle(forWritingAtPath: path)
    }() else {
        return
    }
    handle.seekToEndOfFile()
    handle.write(Data("\(command)\t\(call.serving ? "served" : "process")\t\(call.refusals)\n".utf8))
    handle.closeFile()
}

/// With AXDRIVE_STATS set, how many calls of each kind the driver made into the app and how long they took, printed to
/// standard error when it exits: what a command costs across the process boundary.
nonisolated(unsafe) var callStats: [String: (count: Int, nanoseconds: UInt64)] = [:]
let statsWanted = ProcessInfo.processInfo.environment["AXDRIVE_STATS"] != nil
let statsLock = NSLock()

func counted<T>(_ kind: String, _ call: () -> T) -> T {
    guard statsWanted else {
        return call()
    }
    let start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
    let result = call()
    let took = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start
    statsLock.lock()
    let entry = callStats[kind] ?? (0, 0)
    callStats[kind] = (entry.count + 1, entry.nanoseconds + took)
    statsLock.unlock()
    return result
}

if statsWanted {
    atexit {
        let total = callStats.values.reduce(0) { $0 + $1.count }
        let time = callStats.values.reduce(UInt64(0)) { $0 + $1.nanoseconds }
        let parts = callStats.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value.count) in \($0.value.nanoseconds / 1_000_000) ms" }
        FileHandle.standardError.write(Data("axdrive stats: \(total) calls in \(time / 1_000_000) ms: \(parts.joined(separator: ", "))\n".utf8))
    }
}

func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
    var value: CFTypeRef?
    let answer = counted("copy") { AXUIElementCopyAttributeValue(element, name as CFString, &value) }
    noteRefusal(answer)
    noteTimeout(answer)
    return answer == .success ? value : nil
}

/// How many of the app's answers did not come within the messaging timeout (kAXErrorCannotComplete) since `tree`
/// started: such an answer reads as no value, so an element whose children timed out has none, and everything under it
/// is missing from the tree. Counted from the walk's lanes too, which run on threads of their own; served requests run
/// one at a time, so one count serves the running one.
nonisolated(unsafe) var timedOutAnswers = 0
let timedOutLock = NSLock()

func noteTimeout(_ answer: AXError) {
    if answer == .cannotComplete {
        timedOutLock.lock(); timedOutAnswers += 1; timedOutLock.unlock()
    }
}

func text(_ element: AXUIElement, _ name: String) -> String {
    switch attribute(element, name) {
    case let string as String: return string
    case let number as NSNumber: return number.stringValue
    default: return ""
    }
}

func children(_ element: AXUIElement) -> [AXUIElement] {
    let role = text(element, kAXRoleAttribute)
    var found = (attribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []
    if found.isEmpty, role == "AXTable" || role == "AXOutline" || role == "AXList" {
        found = (attribute(element, kAXRowsAttribute) as? [AXUIElement]) ?? []
    }
    return found
}

func actions(_ element: AXUIElement) -> [String] {
    var names: CFArray?
    return counted("actions") { AXUIElementCopyActionNames(element, &names) } == .success ? ((names as? [String]) ?? []) : []
}

func labels(_ element: AXUIElement) -> [String] {
    [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXPlaceholderValueAttribute, kAXHelpAttribute, kAXIdentifierAttribute]
        .map { text(element, $0) }.filter { !$0.isEmpty }
}

/// A gesture of the real pointer: a move onto the point from `from`, a left click there (`count` times, holding
/// `flags`), or wheel events there.
enum RealGesture {
    case hover(from: CGPoint)
    case click(count: Int, flags: CGEventFlags)
    case scroll(by: Int32, lines: Bool, times: Int)
}

/// The one place in the tree that moves the real pointer and posts input to the session: lint rule L45's single
/// exception (the owner's rule of 2026-11-09 forbids both everywhere else; his lift of 2026-11-21 allows this path while
/// he travels). It acts only when all three hold, checked here at the moment of the act, and otherwise fails with a
/// sentence and moves nothing: the row's runner was started with --may-come-forward (the kit passes `mayComeForward`
/// only then); the lead's marker that the owner is away (`awayMarker`, .build/owner-away) exists; and the window in front
/// under `point` is the app's own (`pid`), so the pointer never rests on or clicks another application's window. Keys are
/// never posted here: they go to the copy's own process only.
func realPointerAct(
    _ gesture: RealGesture, pid: pid_t, point: CGPoint, window number: Int, mayComeForward: Bool, awayMarker: String,
    listed: [[String: Any]], source: CGEventSource?
) -> Never {
    guard mayComeForward else {
        fail(6, "the real pointer moves only for a row whose runner was started with --may-come-forward; nothing moved")
    }
    guard awayMarker.hasSuffix("/.build/owner-away"), FileManager.default.fileExists(atPath: awayMarker) else {
        fail(6, "the real pointer moves only while the marker that the owner is away (.build/owner-away) exists; nothing moved")
    }
    let topmost = listed.first { entry in
        guard (entry[kCGWindowLayer as String] as? Int) == 0, let bounds = entry[kCGWindowBounds as String] as? [String: Double] else {
            return false
        }
        return CGRect(x: bounds["X"] ?? 0, y: bounds["Y"] ?? 0, width: bounds["Width"] ?? 0, height: bounds["Height"] ?? 0).contains(point)
    }
    guard let topmost, (topmost[kCGWindowOwnerPID as String] as? Int).map(pid_t.init) == pid else {
        fail(2, "the window in front at \(Int(point.x)),\(Int(point.y)) is not the app's; the real pointer did not move")
    }
    switch gesture {
    case .hover(let start):
        // Tracking areas' entered and exited events, and the transcript's own reading of the cursor, follow the real
        // cursor only: it moves onto the point in six steps.
        let steps = 6
        for step in 1...steps {
            let fraction = CGFloat(step) / CGFloat(steps)
            let at = CGPoint(x: start.x + (point.x - start.x) * fraction, y: start.y + (point.y - start.y) * fraction)
            CGWarpMouseCursorPosition(at)
            guard let event = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: at, mouseButton: .left) else {
                fail(4, "the event could not be made")
            }
            event.post(tap: .cghidEventTap)
            usleep(30_000)
        }
        print("hover: the real pointer moved to \(Int(point.x)),\(Int(point.y)) over window \(number)")
    case .click(let count, let flags):
        // A button tracks its click against the real cursor: the cursor goes to the point, the click to the session there.
        CGWarpMouseCursorPosition(point)
        usleep(30_000)
        for click in 1...count {
            for type in [CGEventType.leftMouseDown, .leftMouseUp] {
                guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left) else {
                    fail(4, "the event could not be made")
                }
                event.flags = flags
                event.setIntegerValueField(.mouseEventClickState, value: Int64(click))
                event.post(tap: .cghidEventTap)
                usleep(20_000)
            }
        }
        print("click: the real pointer clicked at \(Int(point.x)),\(Int(point.y)) over window \(number)")
    case .scroll(let by, let lines, let times):
        CGWarpMouseCursorPosition(point)
        usleep(30_000)
        for _ in 1...times {
            guard let event = CGEvent(scrollWheelEvent2Source: source, units: lines ? .line : .pixel, wheelCount: 1, wheel1: -by, wheel2: 0, wheel3: 0) else {
                fail(4, "the event could not be made")
            }
            event.location = point
            event.post(tap: .cghidEventTap)
            usleep(40_000)
        }
        print("scroll: the real pointer at \(Int(point.x)),\(Int(point.y)) scrolled \(times) event(s) of \(by) points over window \(number)")
    }
    exit(0)
}

/// The on-screen windows of the process `pid`, as the window server lists them, in the top-left global coordinates that
/// Accessibility frames use.
func onScreenWindows(of pid: pid_t) -> [CGRect] {
    let listed = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
    return listed.compactMap { entry in
        guard (entry[kCGWindowOwnerPID as String] as? Int).map(pid_t.init) == pid,
              let bounds = entry[kCGWindowBounds as String] as? [String: Double] else { return nil }
        return CGRect(x: bounds["X"] ?? 0, y: bounds["Y"] ?? 0, width: bounds["Width"] ?? 0, height: bounds["Height"] ?? 0)
    }
}

/// The element's frame in screen points (top-left origin) as [x, y, width, height], or nil when it reports none.
func frame(_ element: AXUIElement) -> [Double]? {
    guard let position = attribute(element, kAXPositionAttribute), let size = attribute(element, kAXSizeAttribute),
          CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else {
        return nil
    }
    var point = CGPoint.zero, extent = CGSize.zero
    guard AXValueGetValue(position as! AXValue, .cgPoint, &point), AXValueGetValue(size as! AXValue, .cgSize, &extent) else {
        return nil
    }
    return [Double(point.x), Double(point.y), Double(extent.width), Double(extent.height)]
}

func settable(_ element: AXUIElement, _ name: String) -> Bool {
    var flag = DarwinBoolean(false)
    return counted("settable") { AXUIElementIsAttributeSettable(element, name as CFString, &flag) } == .success && flag.boolValue
}

/// The elements an audit walks under `element`, each with how the parent offers it: its AXChildren first, then what
/// only its AXRows or only its AXChildrenInNavigationOrder add. VoiceOver moves through the children; an element offered
/// only as a row is one the tree reports but VoiceOver's own walk does not enter.
func auditKids(_ element: AXUIElement) -> (kids: [(AXUIElement, String)], children: Int, rows: Int, navigation: Int) {
    let own = (attribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []
    let rows = attribute(element, kAXRowsAttribute) as? [AXUIElement]
    let navigation = attribute(element, "AXChildrenInNavigationOrder") as? [AXUIElement]
    var kids = own.map { ($0, "children") }
    for (extra, via) in [(rows ?? [], "rows"), (navigation ?? [], "navigation")] {
        for kid in extra where !kids.contains(where: { CFEqual($0.0, kid) }) {
            kids.append((kid, via))
        }
    }
    return (kids, own.count, rows?.count ?? -1, navigation?.count ?? -1)
}

/// Prints the audit lines of `pid`'s windows (see `axdrive audit`); an element reached twice is printed once.
func audit(_ pid: pid_t, depth limit: Int) {
    struct Visit {
        let element: AXUIElement
        let parent: AXUIElement?
        let path: String
        let depth: Int
        let via: String
    }
    var seen: [CFHashCode: [AXUIElement]] = [:]
    var stack = windows(of: pid).1.enumerated().reversed().map {
        Visit(element: $0.element, parent: nil, path: "w\($0.offset)", depth: 0, via: "window")
    }
    while let visit = stack.popLast() {
        let element = visit.element
        let hash = CFHash(element)
        if leftOut(element) || seen[hash, default: []].contains(where: { CFEqual($0, element) }) {
            continue
        }
        seen[hash, default: []].append(element)
        let offered = auditKids(element)
        let parentOK: Bool = visit.parent.map { parent in
            attribute(element, kAXParentAttribute).map { CFEqual($0, parent) } ?? false
        } ?? true
        let labelled = attribute(element, kAXTitleUIElementAttribute).map { $0 as! AXUIElement }
        let value = text(element, kAXValueAttribute)
        print(json([
            "path": visit.path, "depth": visit.depth, "via": visit.via, "parentOK": parentOK,
            "role": text(element, kAXRoleAttribute), "subrole": text(element, kAXSubroleAttribute),
            "roleDescription": text(element, kAXRoleDescriptionAttribute), "title": text(element, kAXTitleAttribute),
            "description": text(element, kAXDescriptionAttribute), "value": String(value.prefix(400)),
            "placeholder": text(element, kAXPlaceholderValueAttribute), "help": text(element, kAXHelpAttribute),
            "identifier": text(element, kAXIdentifierAttribute),
            "titleElement": labelled.map { text($0, kAXTitleAttribute) + text($0, kAXValueAttribute) } ?? "",
            "enabled": text(element, kAXEnabledAttribute) != "0", "focused": text(element, kAXFocusedAttribute) == "1",
            "selected": text(element, kAXSelectedAttribute) == "1", "actions": actions(element),
            "valueSettable": settable(element, kAXValueAttribute), "selectedSettable": settable(element, kAXSelectedAttribute),
            "frame": frame(element) ?? [0, 0, 0, 0], "children": offered.children, "rows": offered.rows,
            "navigation": offered.navigation,
        ]))
        guard visit.depth < limit else {
            continue
        }
        for (index, kid) in offered.kids.enumerated().reversed() {
            stack.append(Visit(element: kid.0, parent: element, path: visit.path + "/\(index)", depth: visit.depth + 1, via: kid.1))
        }
    }
}

/// One element and its path from the application: `w<window>/<child>/<child>...`.
/// Attributes of one element read in one call (AXUIElementCopyMultipleAttributeValues) instead of one call each: every
/// call crosses into the app, and on a loaded Mac one costs up to a millisecond. An attribute the read did not ask for
/// is read on its own when asked, so the answers stay what single reads give.
struct Values {
    let element: AXUIElement
    private var map: [String: AnyObject] = [:]
    private let asked: Set<String>
    /// Whether the app did not answer this read, or its children, within the messaging timeout: the element then has no
    /// children here, and every element under it is missing (`noteTimeout`).
    private(set) var timedOut = false

    init(_ element: AXUIElement, _ names: [String]) {
        self.element = element
        asked = Set(names)
        var answer: CFArray?
        let status = counted("multi") {
            AXUIElementCopyMultipleAttributeValues(element, names as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &answer)
        }
        noteTimeout(status)
        guard status == .success, let list = answer as [AnyObject]?, list.count == names.count else {
            _ = counted("multi failed \(status.rawValue)") { 0 }
            timedOut = status == .cannotComplete
            return
        }
        for (name, value) in zip(names, list) {
            // A failed attribute comes back as an AXValue wrapping its AXError: the same as no value.
            if CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetType(value as! AXValue) == .axError {
                var error = AXError.success
                if AXValueGetValue(value as! AXValue, .axError, &error), error == .cannotComplete {
                    noteTimeout(error)
                    if name == kAXChildrenAttribute {
                        timedOut = true
                    }
                }
                continue
            }
            map[name] = value
        }
    }

    func value(_ name: String) -> AnyObject? {
        asked.contains(name) ? map[name] : attribute(element, name)
    }

    func text(_ name: String) -> String {
        switch value(name) {
        case let string as String: return string
        case let number as NSNumber: return number.stringValue
        default: return ""
        }
    }

    var role: String { text(kAXRoleAttribute) }

    /// The element's children, or a table's rows when it lists no children (as `children(_:)`).
    var kids: [AXUIElement] {
        var found = (value(kAXChildrenAttribute) as? [AXUIElement]) ?? []
        if found.isEmpty, ["AXTable", "AXOutline", "AXList"].contains(role) {
            found = (attribute(element, kAXRowsAttribute) as? [AXUIElement]) ?? []
        }
        return found
    }

    /// [x, y, width, height] in screen points, or nil (as `frame(_:)`).
    var frame: [Double]? {
        guard let position = value(kAXPositionAttribute), let size = value(kAXSizeAttribute),
              CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else {
            return nil
        }
        var point = CGPoint.zero, extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &point), AXValueGetValue(size as! AXValue, .cgSize, &extent) else {
            return nil
        }
        return [Double(point.x), Double(point.y), Double(extent.width), Double(extent.height)]
    }
}

/// What a walk always needs of an element: its role (to leave the menu bar out) and its children.
let walkAttributes = [kAXRoleAttribute, kAXChildrenAttribute]
/// What a tree line holds.
let treeAttributes = walkAttributes + [kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute,
                                       kAXPlaceholderValueAttribute, kAXIdentifierAttribute, kAXEnabledAttribute,
                                       kAXFocusedAttribute, kAXPositionAttribute, kAXSizeAttribute]

struct Node {
    let element: AXUIElement
    let path: String
    let depth: Int
    let values: Values
}

/// Whether a walk must leave `element` out: the menu bar, whose Apple menu lists the owner's recent files and
/// applications, and the application element, which a locked session hands out in place of every window. No walk from
/// a window reaches either otherwise, so nothing of the system's menus can land in a row's evidence.
func leftOut(_ element: AXUIElement) -> Bool {
    ["AXMenuBar", "AXApplication"].contains(text(element, kAXRoleAttribute))
}

/// Walks `roots` (each with its path) depth first, reading `attributes` of each element in one call, and calls `visit`
/// until it returns false. The menu bar and application elements are left out (`leftOut`).
func walk(roots: [(AXUIElement, String)], depth limit: Int, attributes: [String] = walkAttributes, _ visit: (Node) -> Bool) {
    let wanted = attributes.contains(kAXChildrenAttribute) ? attributes : attributes + [kAXChildrenAttribute]
    var stack: [(AXUIElement, String, Int)] = roots.reversed().map { ($0.0, $0.1, 0) }
    while let (element, path, depth) = stack.popLast() {
        let node = Node(element: element, path: path, depth: depth, values: Values(element, wanted))
        if ["AXMenuBar", "AXApplication"].contains(node.values.role) {
            continue
        }
        guard visit(node) else {
            return
        }
        guard depth < limit else {
            continue
        }
        for (index, kid) in node.values.kids.enumerated().reversed() {
            stack.append((kid, path + "/\(index)", depth + 1))
        }
    }
}

/// How many reads a whole-tree command keeps in flight (AXDRIVE_LANES, default 8; 1 walks one element at a time). Each
/// read waits on the app, and on a loaded Mac the wait, not the app's work, is most of a read's time.
let lanes = max(1, Int(ProcessInfo.processInfo.environment["AXDRIVE_LANES"] ?? "") ?? 8)

/// The whole tree under `roots`, read level by level with up to `lanes` reads in flight at once (each read waits on the
/// app; the waits overlap), as the nodes a depth-first walk would visit, in that order.
func readTree(roots: [(AXUIElement, String)], depth limit: Int, attributes: [String], lanes: Int) -> [Node] {
    let wanted = attributes.contains(kAXChildrenAttribute) ? attributes : attributes + [kAXChildrenAttribute]
    final class Box: @unchecked Sendable { var nodes: [Node?] = [] }
    var level: [(AXUIElement, String, Int)] = roots.map { ($0.0, $0.1, 0) }
    var kept: [String: Node] = [:]
    var order: [String: [String]] = [:]
    while !level.isEmpty {
        let box = Box()
        box.nodes = Array(repeating: nil, count: level.count)
        let items = level
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: min(lanes, items.count)) { lane in
            var index = lane
            while index < items.count {
                let (element, path, depth) = items[index]
                let node = Node(element: element, path: path, depth: depth, values: Values(element, wanted))
                _ = node.values.kids
                lock.lock(); box.nodes[index] = node; lock.unlock()
                index += lanes
            }
        }
        var next: [(AXUIElement, String, Int)] = []
        for case let node? in box.nodes where !["AXMenuBar", "AXApplication"].contains(node.values.role) {
            kept[node.path] = node
            guard node.depth < limit else { continue }
            let kids = node.values.kids.enumerated().map { ($0.element, node.path + "/\($0.offset)", node.depth + 1) }
            order[node.path] = kids.map { $0.1 }
            next += kids
        }
        level = next
    }
    var result: [Node] = []
    var stack = roots.map { $0.1 }.reversed().map { $0 }
    while let path = stack.popLast() {
        guard let node = kept[path] else { continue }
        result.append(node)
        stack += (order[path] ?? []).reversed()
    }
    return result
}

func walk(_ windows: [AXUIElement], depth limit: Int, attributes: [String] = walkAttributes, _ visit: (Node) -> Bool) {
    walk(roots: windows.enumerated().map { ($0.element, "w\($0.offset)") }, depth: limit, attributes: attributes, visit)
}

/// The element at `path` (a path the tree printed), following its indexes from the window, or nil.
func element(at path: String, in windows: [AXUIElement]) -> AXUIElement? {
    var steps = path.split(separator: "/").map(String.init)
    guard let first = steps.first, first.hasPrefix("w"), let window = Int(first.dropFirst()), windows.indices.contains(window) else {
        return nil
    }
    steps.removeFirst()
    var current = windows[window]
    for step in steps {
        let kids = children(current)
        guard let index = Int(step), kids.indices.contains(index) else {
            return nil
        }
        current = kids[index]
    }
    return current
}

struct Query {
    var role: String?
    var subrole: String?
    var label: String?
    var exact: String?
    var identifier: String?
    var path: String?
    var within: String?
    var contains: String?
    var nth = 1

    init(_ source: String) {
        for pair in source.split(separator: ";") {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2 else {
                continue
            }
            switch parts[0] {
            case "role": role = parts[1]
            case "subrole": subrole = parts[1]
            case "label": label = parts[1]
            case "exact": exact = parts[1]
            case "id": identifier = parts[1]
            case "path": path = parts[1]
            case "within": within = parts[1]
            case "text": contains = parts[1]
            case "nth": nth = Int(parts[1]) ?? 1
            default: break
            }
        }
    }

    func matches(_ node: Node) -> Bool {
        let values = node.values
        if let path, node.path != path { return false }
        if let role, values.role != role { return false }
        if let subrole, values.text(kAXSubroleAttribute) != subrole { return false }
        if let identifier, values.text(kAXIdentifierAttribute) != identifier { return false }
        if let exact, values.text(kAXTitleAttribute) != exact, values.text(kAXDescriptionAttribute) != exact { return false }
        if let label, !Query.labelAttributes.map(values.text).contains(where: { !$0.isEmpty && $0.localizedCaseInsensitiveContains(label) }) {
            return false
        }
        if let contains {
            let wanted = contains.lowercased()
            if !Query.textAttributes.map(values.text).contains(where: { !$0.isEmpty && $0.lowercased().contains(wanted) }) { return false }
        }
        return true
    }

    /// What `label` reads: title, description, value, placeholder, help and identifier.
    static let labelAttributes = [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXPlaceholderValueAttribute,
                                  kAXHelpAttribute, kAXIdentifierAttribute]
    /// What `text` reads, as the runner's own search does: title, description, value, placeholder and identifier.
    static let textAttributes = [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXPlaceholderValueAttribute,
                                 kAXIdentifierAttribute]

    /// The attributes a walk must read to test this query: no more.
    var attributes: [String] {
        var names = walkAttributes
        if subrole != nil { names.append(kAXSubroleAttribute) }
        if identifier != nil { names.append(kAXIdentifierAttribute) }
        if exact != nil { names += [kAXTitleAttribute, kAXDescriptionAttribute] }
        if label != nil { names += Query.labelAttributes }
        if contains != nil { names += Query.textAttributes }
        var seen = Set<String>()
        return names.filter { seen.insert($0).inserted }
    }

    /// The roots a walk for this query starts from: the windows, or the element `within` names, under its own path.
    func roots(_ windows: [AXUIElement]) -> [(AXUIElement, String)]? {
        guard let within else {
            return windows.enumerated().map { ($0.element, "w\($0.offset)") }
        }
        return element(at: within, in: windows).map { [($0, within)] }
    }

    /// The `nth` element of `windows` this query matches, stopping the walk there.
    func first(in windows: [AXUIElement]) -> Node? {
        guard let roots = roots(windows) else {
            return nil
        }
        var seen = 0
        var hit: Node?
        walk(roots: roots, depth: 60, attributes: attributes) { node in
            guard matches(node) else {
                return true
            }
            seen += 1
            if seen == nth {
                hit = node
                return false
            }
            return true
        }
        return hit
    }
}

func json(_ value: Any) -> String {
    guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) else {
        return "{}"
    }
    return String(decoding: data, as: UTF8.self)
}

/// The tree's JSON line of `node`, with its frame where it has one.
func entry(of node: Node) -> [String: Any] {
    let element = node.element
    let values = node.values
    var entry: [String: Any] = [
        "path": node.path, "role": values.role, "subrole": values.text(kAXSubroleAttribute),
        "title": values.text(kAXTitleAttribute), "description": values.text(kAXDescriptionAttribute),
        "value": values.text(kAXValueAttribute), "placeholder": values.text(kAXPlaceholderValueAttribute),
        "identifier": values.text(kAXIdentifierAttribute), "enabled": values.text(kAXEnabledAttribute) != "0",
        "focused": values.text(kAXFocusedAttribute) == "1", "actions": actions(element),
        "valueSettable": settable(element, kAXValueAttribute), "children": values.kids.count,
    ]
    if let frame = values.frame {
        entry["frame"] = frame
    }
    return entry
}

/// The tree line of `node` with every tree attribute read in one call.
func fullEntry(of node: Node) -> [String: Any] {
    entry(of: Node(element: node.element, path: node.path, depth: node.depth, values: Values(node.element, treeAttributes)))
}

func fail(_ status: Int32, _ message: String) -> Never {
    let call = currentCall()
    if call.serving {
        call.err.append(Data((message + "\n").utf8))
    } else {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }
    exit(status)
}

/// How long one call into the app may take before it fails (AXDRIVE_TIMEOUT, seconds, default 5). A look at a process
/// that may be ending (the runner's check for a question at Quit) sets 1 and asks once: an ending process answers no
/// call, and every call to it would otherwise wait the whole timeout, three times over.
var messagingTimeout: Float { max(0.1, Float(setting("AXDRIVE_TIMEOUT") ?? "") ?? 5) }
var patient: Bool { messagingTimeout >= 5 }
/// How long a press or a select may take to be answered (AXDRIVE_ACTION_TIMEOUT, seconds, default 10; the runner passes
/// its TARGET_WAIT). A busy app acts on the call when its main thread gets to it, so the call waits for that answer:
/// sent again, it could act twice.
var actionTimeout: Float { max(0.1, Float(setting("AXDRIVE_ACTION_TIMEOUT") ?? "") ?? 10) }

/// Ends as `report` does, except that a press or a select the app did not answer within `actionTimeout` ends with
/// status 8, saying what was sent and how long the driver waited.
func reportAction(_ result: AXError, _ what: String, _ query: String) -> Never {
    if result == .cannotComplete {
        fail(8, "the app did not answer the \(what) of \(query) within \(actionTimeout) s (AXError \(result.rawValue)); it may still act on it")
    }
    report(result, what)
}

func windows(of pid: pid_t) -> (AXUIElement, [AXUIElement]) {
    let application = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(application, messagingTimeout)
    if !patient {
        // Every element made from now on takes the short timeout, not only the application's.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), messagingTimeout)
    }
    // A busy app can miss the messaging timeout (kAXErrorCannotComplete), and macOS refuses Accessibility to this
    // driver process for a moment now and then (kAXErrorAPIDisabled; `AXIsProcessTrusted()` answers false for that
    // moment, measured on 2026-11-13): ask again before calling it windowless, and name the error rather than "no
    // windows" when it persists.
    var listed: CFTypeRef?
    var answer = AXError.cannotComplete
    let attempts = patient ? 3 : 1
    let passing: Set<AXError> = [.cannotComplete, .notImplemented, .apiDisabled]
    for attempt in 0..<attempts {
        answer = AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &listed)
        noteRefusal(answer)
        guard passing.contains(answer), attempt < attempts - 1 else { break }
        usleep(500_000)
    }
    if answer == .cannotComplete {
        fail(5, "the app did not answer Accessibility within \(messagingTimeout) s, \(attempts) times (AXError \(answer.rawValue)); not a missing window")
    }
    if answer == .apiDisabled {
        fail(5, "macOS refused this driver Accessibility, \(attempts) times (AXError \(answer.rawValue)); not a missing window")
    }
    var found = ((listed as? [AXUIElement]) ?? []).filter { !leftOut($0) }
    // A process that draws a system alert or a remote sheet may list it among its children and not its windows.
    for child in (attribute(application, kAXChildrenAttribute) as? [AXUIElement]) ?? [] where !leftOut(child) {
        if !found.contains(where: { CFEqual($0, child) }) {
            found.append(child)
        }
    }
    guard !found.isEmpty else {
        fail(2, "no windows")
    }
    return (application, found)
}

func find(_ pid: pid_t, _ source: String) -> AXUIElement {
    let query = Query(source)
    // A query of a path alone follows the path's indexes (the walk's order) instead of walking the whole window.
    if let path = query.path, query.role == nil, query.subrole == nil, query.label == nil, query.exact == nil,
        query.identifier == nil, query.contains == nil, query.within == nil, query.nth == 1 {
        var steps = path.split(separator: "/").map(String.init)
        let all = windows(of: pid).1
        guard let first = steps.first, first.hasPrefix("w"), let window = Int(first.dropFirst()), all.indices.contains(window) else {
            fail(3, "no element matches \(source)")
        }
        steps.removeFirst()
        var element = all[window]
        for step in steps {
            let kids = children(element)
            guard let index = Int(step), kids.indices.contains(index) else {
                fail(3, "no element matches \(source)")
            }
            element = kids[index]
        }
        return element
    }
    guard let hit = query.first(in: windows(of: pid).1) else {
        fail(3, "no element matches \(source)")
    }
    return hit.element
}

/// Ends with status 6 when `element`, the match of `query`, says it is not enabled: a press on it acts on nothing, and
/// AppKit's answer to it reads like one that acted.
func refuseUnlessEnabled(_ element: AXUIElement, _ query: String) {
    guard text(element, kAXEnabledAttribute) == "0" else {
        return
    }
    let name = [kAXTitleAttribute, kAXDescriptionAttribute].map { text(element, $0) }.first { !$0.isEmpty } ?? ""
    fail(6, "press refused: the \(text(element, kAXRoleAttribute)) “\(name)” that \(query) matches is not enabled")
}

/// The front application's pid as LaunchServices records it (`lsappinfo front`), which a system prompt's agent holding the
/// front shows truly; nil when it cannot be read.
func launchServicesFront() -> pid_t? {
    func run(_ arguments: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/lsappinfo")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
    let asn = run(["front"]).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !asn.isEmpty else { return nil }
    // The record holds "pid = 123" among other fields, whatever `-only` asks for.
    let info = run(["info", "-only", "pid", asn])
    guard let label = info.range(of: "pid = ") else { return nil }
    return pid_t(String(info[label.upperBound...].prefix { $0.isNumber }))
}

/// Whether `pid` becomes the front application within `seconds`, read every tenth of a second.
func raised(_ pid: pid_t, within seconds: Double) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    repeat {
        if launchServicesFront() == pid { return true }
        usleep(100_000)
    } while Date() < deadline
    return launchServicesFront() == pid
}

func report(_ result: AXError, _ what: String) -> Never {
    if result == .failure, ["press", "select"].contains(what) {
        print("\(what): answered kAXErrorFailure; the outcome is checked independently")
        exit(0)
    }
    guard result == .success else {
        fail(4, "\(what) failed: AXError \(result.rawValue)")
    }
    print("\(what): ok")
    exit(0)
}

/// Sends `argv` to the app listening at `socket` and ends as its answer says: its output, its error text, its status.
/// A plain Unix-socket connection: an app that is not listening yet answers "no windows" (2), as a process without
/// windows does on the outside backend, so a row's wait for the first window simply waits.
func inApp(socket path: String, _ argv: [String]) -> Never {
    let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { fail(4, "cannot create a socket: errno \(errno)") }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { fail(64, "socket path too long: \(path)") }
    withUnsafeMutableBytes(of: &address.sun_path) { buffer in
        for (index, byte) in bytes.enumerated() { buffer[index] = byte }
    }
    var timeout = timeval(tv_sec: 50, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    let connected = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    guard connected == 0 else {
        let reason = String(cString: strerror(errno))
        close(fd)
        fail(2, "no windows: the app's driver socket \(path) does not answer (\(reason))")
    }
    var request = (try? JSONSerialization.data(withJSONObject: ["argv": argv])) ?? Data()
    request.append(UInt8(ascii: "\n"))
    let sent = request.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
    guard sent == request.count else { close(fd); fail(4, "cannot send the request on \(path)") }
    var received = Data()
    var chunk = [UInt8](repeating: 0, count: 65536)
    while true {
        let count = read(fd, &chunk, chunk.count)
        if count > 0 { received.append(contentsOf: chunk[0..<count]); continue }
        if count < 0 { close(fd); fail(4, "the app did not answer on \(path) within 50 s (errno \(errno))") }
        break
    }
    close(fd)
    guard let answer = (try? JSONSerialization.jsonObject(with: received)) as? [String: Any], let status = answer["status"] as? Int else {
        fail(4, "the app's answer on \(path) is not JSON: \(String(decoding: received, as: UTF8.self).prefix(200))")
    }
    let call = currentCall()
    if call.serving {
        call.out.append(Data((answer["out"] as? String ?? "").utf8))
        call.err.append(Data((answer["err"] as? String ?? "").utf8))
    } else {
        FileHandle.standardOutput.write(Data((answer["out"] as? String ?? "").utf8))
        FileHandle.standardError.write(Data((answer["err"] as? String ?? "").utf8))
    }
    exit(Int32(status))
}

/// Runs the command `given` (its name and arguments) and ends it.
func perform(_ given: [String]) -> Never {
if given.first == "--in-app" {
    guard given.count >= 3 else {
        fail(64, "usage: axdrive --in-app <socket> <command> ...")
    }
    inApp(socket: given[1], Array(given.dropFirst(2)))
}
let arguments = given
guard let command = arguments.first else {
    fail(64, "usage: axdrive trusted|launch|tree|press|action|set|focus|select|menu|serve ...")
}

switch command {
case "trusted":
    print(AXIsProcessTrusted() ? "yes" : "no")
case "capturable":
    print(CGPreflightScreenCaptureAccess() ? "yes" : "no")
case "locked":
    let session = (CGSessionCopyCurrentDictionary() as? [String: Any]) ?? [:]
    print(session["CGSSessionScreenIsLocked"] as? Bool == true ? "yes" : "no")
case "launch":
    guard arguments.count >= 2 else {
        fail(64, "usage: axdrive launch <app> [--env K=V]... [--arg A]...")
    }
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.createsNewApplicationInstance = true
    configuration.activates = false
    configuration.addsToRecentItems = false
    var environment: [String: String] = [:]
    var launchArguments: [String] = []
    var index = 2
    if arguments.count > 2, arguments[2] == "--hide" {
        configuration.hides = true
        index = 3
    }
    while index + 1 < arguments.count {
        switch arguments[index] {
        case "--env":
            let pair = arguments[index + 1].split(separator: "=", maxSplits: 1).map(String.init)
            if pair.count == 2 { environment[pair[0]] = pair[1] }
        case "--arg":
            launchArguments.append(arguments[index + 1])
        default:
            fail(64, "unknown launch option \(arguments[index])")
        }
        index += 2
    }
    configuration.environment = environment
    configuration.arguments = launchArguments
    let done = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var outcome: Result<pid_t, any Error> = .failure(CocoaError(.featureUnsupported))
    NSWorkspace.shared.openApplication(at: URL(filePath: arguments[1]), configuration: configuration) { application, error in
        if let application {
            outcome = .success(application.processIdentifier)
        } else if let error {
            outcome = .failure(error)
        }
        done.signal()
    }
    guard done.wait(timeout: .now() + 60) == .success else {
        fail(4, "the launch did not finish within 60 s")
    }
    switch outcome {
    case .success(let pid) where pid <= 1:
        // NSRunningApplication answers -1 when the process ended at once (macOS refused it, or it crashed): a pid of -1
        // passed to kill(2) means every process of the user, so the launch fails instead of printing it.
        fail(4, "the app's process ended at launch (pid \(pid)); macOS may have refused to start it")
    case .success(let pid): print(pid)
    case .failure(let error): fail(4, "launch failed: \(error)")
    }
case "apps":
    // The processes LaunchServices counts as applications of a bundle identifier: what the Dock, the Finder, a quit
    // addressed to the identifier and an open of the bundle can reach.
    guard arguments.count == 2 else {
        fail(64, "usage: axdrive apps <bundle identifier>")
    }
    for application in NSRunningApplication.runningApplications(withBundleIdentifier: arguments[1]) where !application.isTerminated {
        print(application.processIdentifier)
    }
case "open":
    // Opens the bundle as the Finder and the Dock do: no new instance and no arguments, activating it, so a running
    // instance LaunchServices knows of the bundle receives the open. The --env pairs are the environment of a process
    // LaunchServices starts when none does (a test copy needs the runner's data root; without it, it refuses to start).
    guard arguments.count >= 2, arguments.count % 2 == 0 else {
        fail(64, "usage: axdrive open <app> [--env K=V]...")
    }
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.createsNewApplicationInstance = false
    configuration.activates = true
    configuration.addsToRecentItems = false
    var environment: [String: String] = [:]
    for index in stride(from: 2, to: arguments.count, by: 2) {
        guard arguments[index] == "--env" else {
            fail(64, "unknown open option \(arguments[index])")
        }
        let pair = arguments[index + 1].split(separator: "=", maxSplits: 1).map(String.init)
        if pair.count == 2 { environment[pair[0]] = pair[1] }
    }
    configuration.environment = environment
    let done = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var outcome: Result<pid_t, any Error> = .failure(CocoaError(.featureUnsupported))
    NSWorkspace.shared.openApplication(at: URL(filePath: arguments[1]), configuration: configuration) { application, error in
        if let application {
            outcome = .success(application.processIdentifier)
        } else if let error {
            outcome = .failure(error)
        }
        done.signal()
    }
    guard done.wait(timeout: .now() + 60) == .success else {
        fail(4, "the open did not finish within 60 s")
    }
    switch outcome {
    case .success(let pid): print(pid)
    case .failure(let error): fail(4, "open failed: \(error)")
    }
case "tree":
    guard arguments.count >= 2, let pid = pid_t(arguments[1]) else {
        fail(64, "usage: axdrive tree <pid> [depth]")
    }
    let limit = arguments.count > 2 ? Int(arguments[2]) ?? 60 : 60
    timedOutLock.lock(); timedOutAnswers = 0; timedOutLock.unlock()
    var cut: [String] = []
    if lanes > 1 {
        let nodes = readTree(roots: windows(of: pid).1.enumerated().map { ($0.element, "w\($0.offset)") }, depth: limit,
                             attributes: treeAttributes, lanes: lanes)
        final class Lines: @unchecked Sendable { var lines: [String] = [] }
        let out = Lines()
        out.lines = Array(repeating: "", count: nodes.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: min(lanes, nodes.count)) { lane in
            var index = lane
            while index < nodes.count {
                let line = json(entry(of: nodes[index]))
                lock.lock(); out.lines[index] = line; lock.unlock()
                index += lanes
            }
        }
        print(out.lines.joined(separator: "\n"))
        cut = nodes.filter { $0.values.timedOut }.map { $0.path }
    } else {
        walk(windows(of: pid).1, depth: limit, attributes: treeAttributes) { node in
            print(json(entry(of: node)))
            if node.values.timedOut {
                cut.append(node.path)
            }
            return true
        }
    }
    timedOutLock.lock(); let lost = timedOutAnswers; timedOutLock.unlock()
    if lost > 0 {
        // Status 7: a partial tree. Its lines are printed, but a reader must not take them for the whole window.
        fail(7, "the app did not answer \(lost) read(s) within the \(messagingTimeout) s messaging timeout, so this tree "
             + "is partial: the children of \(cut.count) element(s) and everything under them are missing"
             + (cut.isEmpty ? "" : " (\(cut.prefix(8).joined(separator: ", "))\(cut.count > 8 ? ", …" : ""))"))
    }
case "audit":
    guard arguments.count >= 2, let pid = pid_t(arguments[1]) else {
        fail(64, "usage: axdrive audit <pid> [depth]")
    }
    audit(pid, depth: arguments.count > 2 ? Int(arguments[2]) ?? 60 : 60)
case "press", "action", "set", "set-date", "focus", "insert", "select":
    guard arguments.count >= 3, let pid = pid_t(arguments[1]) else {
        fail(64, "usage: axdrive \(command) <pid> <query> ...")
    }
    let element = find(pid, arguments[2])
    switch command {
    case "press":
        refuseUnlessEnabled(element, arguments[2])
        AXUIElementSetMessagingTimeout(element, actionTimeout)
        reportAction(AXUIElementPerformAction(element, kAXPressAction as CFString), "press", arguments[2])
    case "action":
        guard arguments.count >= 4 else { fail(64, "usage: axdrive action <pid> <query> <action>") }
        report(AXUIElementPerformAction(element, arguments[3] as CFString), arguments[3])
    case "set":
        guard arguments.count >= 4 else { fail(64, "usage: axdrive set <pid> <query> <text>") }
        report(AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, arguments[3] as CFString), "set")
    case "set-date":
        // A date control's value as a date (a calendar's chosen day), as VoiceOver sets it: no keystroke, no click.
        guard arguments.count >= 4, let seconds = Double(arguments[3]) else {
            fail(64, "usage: axdrive set-date <pid> <query> <seconds since 1970>")
        }
        report(AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, Date(timeIntervalSince1970: seconds) as CFDate), "set-date")
    case "focus":
        report(AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue), "focus")
    case "insert":
        guard arguments.count >= 4 else { fail(64, "usage: axdrive insert <pid> <query> <text>") }
        _ = AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        let focused = attribute(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute).map { $0 as! AXUIElement }
        report(AXUIElementSetAttributeValue(focused ?? element, kAXSelectedTextAttribute as CFString, arguments[3] as CFString),
               "insert into \(focused.map { text($0, kAXRoleAttribute) + "/" + text($0, kAXSubroleAttribute) } ?? "the match")")
    default:
        var row: AXUIElement? = element
        while let current = row, text(current, kAXRoleAttribute) != "AXRow" {
            row = attribute(current, kAXParentAttribute).map { $0 as! AXUIElement }
        }
        var table: AXUIElement? = row
        while let current = table, !["AXTable", "AXOutline", "AXList"].contains(text(current, kAXRoleAttribute)) {
            table = attribute(current, kAXParentAttribute).map { $0 as! AXUIElement }
        }
        guard let row, let table else { fail(3, "the match is in no table row") }
        // A row's place: its AXIndex, else its place among the table's rows. A table may make its row elements again when
        // a selection reloads it (the sidebar does as the conversation opens), so the chosen row is known by its place,
        // read before the selection, not by the element.
        func place(_ element: AXUIElement, among rows: [AXUIElement]) -> Int? {
            (attribute(element, kAXIndexAttribute) as? NSNumber)?.intValue ?? rows.firstIndex { CFEqual($0, element) }
        }
        AXUIElementSetMessagingTimeout(table, actionTimeout)
        let chosen = place(row, among: (attribute(table, kAXRowsAttribute) as? [AXUIElement]) ?? [])
        let result = AXUIElementSetAttributeValue(table, kAXSelectedRowsAttribute as CFString, [row] as CFArray)
        if result == .cannotComplete {
            fail(8, "the app did not answer the select of \(arguments[2]) within \(actionTimeout) s (AXError \(result.rawValue)); it may still act on it")
        }
        // What the table holds now. AppKit's answer says nothing about the outcome: kAXErrorFailure comes for a
        // selection it made, and success for one the table refused (test_driver_press.py). So the select passes only
        // when the table holds the chosen row; before, any answer passed and a refused selection read as done.
        let rows = (attribute(table, kAXRowsAttribute) as? [AXUIElement]) ?? []
        let selectedRows = (attribute(table, kAXSelectedRowsAttribute) as? [AXUIElement]) ?? []
        let held = selectedRows.map { place($0, among: rows) }
        let holds = selectedRows.contains { CFEqual($0, row) } || (chosen != nil && held.contains(chosen))
        let state = "AXError \(result.rawValue); the row is place \(chosen.map(String.init) ?? "unknown") of \(rows.count); the "
            + "table holds places " + (held.isEmpty ? "none" : held.map { $0.map(String.init) ?? "?" }.joined(separator: ", "))
        guard [.success, .failure].contains(result), holds else {
            fail(4, "select did not take: \(state)")
        }
        print("select: ok; \(state)")
        exit(0)
    }
case "click", "right-click", "drag", "hover", "mouse-down", "mouse-up":
    // A real click: mouse-down and mouse-up posted to the app's own process (CGEventPostToPid), never to the session, at
    // the element's middle or at --at X,Y points from its top-left, with the app's window under that point named in the
    // events, so the app's own hit testing decides what is reached. The real pointer does not move and the frontmost
    // application does not change. A private event source keeps keys the person at the Mac holds out of the click.
    guard arguments.count >= 3, let pid = pid_t(arguments[1]), pid > 1 else {
        fail(64, "usage: axdrive \(command) <pid> <query> [--at X,Y | --from X,Y --to X,Y] [--modifiers command,shift,option,control] [--count N]")
    }
    var offset: CGPoint?
    var dragTo: CGPoint?
    var flags: CGEventFlags = []
    var count = 1
    var realPointer = false
    var mayComeForward = false
    var awayMarker = ""
    var options = Array(arguments.dropFirst(3))
    while !options.isEmpty {
        let option = options.removeFirst()
        guard let value = options.first else { fail(64, "\(option) needs a value") }
        options.removeFirst()
        switch option {
        case "--at", "--from", "--to":
            let parts = value.split(separator: ",").compactMap { Double($0) }
            guard parts.count == 2, parts.allSatisfy({ $0 >= 0 }) else { fail(64, "\(option) takes X,Y, points from the element's top-left") }
            if option == "--to" {
                dragTo = CGPoint(x: parts[0], y: parts[1])
            } else {
                offset = CGPoint(x: parts[0], y: parts[1])
            }
        case "--modifiers":
            for name in value.split(separator: ",") {
                switch name {
                case "command": flags.insert(.maskCommand)
                case "shift": flags.insert(.maskShift)
                case "option": flags.insert(.maskAlternate)
                case "control": flags.insert(.maskControl)
                default: fail(64, "unknown modifier \(name); command, shift, option or control")
                }
            }
        case "--count":
            guard let number = Int(value), (1...3).contains(number) else { fail(64, "--count takes 1, 2 or 3") }
            count = number
        case "--pointer":
            guard command == "hover" || command == "click", value == "real" else {
                fail(64, "--pointer real is the hover's and the click's, for a copy in front")
            }
            realPointer = true
        case "--may-come-forward":
            mayComeForward = value == "yes"
        case "--away-marker":
            awayMarker = value
        default:
            fail(64, "unknown option \(option)")
        }
    }
    guard CGPreflightPostEventAccess() else {
        fail(6, "this driver may not post events (CGPreflightPostEventAccess); nothing was posted and nothing was asked")
    }
    let element = find(pid, arguments[2])
    guard var box = frame(element), box[2] > 0, box[3] > 0 else {
        fail(3, "the match has no frame on screen")
    }
    // A row of a list scrolled out of view keeps a frame outside its window (a message above the visible part of the
    // transcript reports a y above the screen): the pointer would be sent where no window of the app is. As VoiceOver
    // does before it acts on such an element, the element is asked to scroll itself into view, and its frame is read
    // again (rows K23 and K27, 2026-11-24: a hover sent 429 pt above the screen).
    if !onScreenWindows(of: pid).contains(where: { $0.contains(CGPoint(x: box[0] + box[2] / 2, y: box[1] + box[3] / 2)) }) {
        _ = AXUIElementPerformAction(element, "AXScrollToVisible" as CFString)
        usleep(400_000)
        if let moved = frame(element), moved[2] > 0, moved[3] > 0 {
            box = moved
        }
    }
    let inside = offset ?? CGPoint(x: box[2] / 2, y: box[3] / 2)
    guard command != "drag" || (offset != nil && dragTo != nil) else {
        fail(64, "drag takes --from X,Y and --to X,Y")
    }
    for given in [inside, dragTo ?? inside] where !(given.x < box[2] && given.y < box[3]) {
        fail(64, "\(Int(given.x)),\(Int(given.y)) lies outside the element (\(Int(box[2])) by \(Int(box[3])) points)")
    }
    let point = CGPoint(x: box[0] + inside.x, y: box[1] + inside.y)
    // The app's window under the point: the frontmost of its on-screen windows that contains it (a sheet before its
    // window). Window bounds and Accessibility positions share the top-left global coordinates.
    let listed = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
    let window = listed.first { entry in
        guard (entry[kCGWindowOwnerPID as String] as? Int).map(pid_t.init) == pid,
              let bounds = entry[kCGWindowBounds as String] as? [String: Double] else { return false }
        return CGRect(x: bounds["X"] ?? 0, y: bounds["Y"] ?? 0, width: bounds["Width"] ?? 0, height: bounds["Height"] ?? 0).contains(point)
    }
    guard let window, let number = window[kCGWindowNumber as String] as? Int else {
        fail(2, "no window of the app on screen under \(Int(point.x)),\(Int(point.y))")
    }
    let windowBounds = window[kCGWindowBounds as String] as? [String: Double] ?? [:]
    let windowOrigin = CGPoint(x: windowBounds["X"] ?? 0, y: windowBounds["Y"] ?? 0)
    // An event the window server routes carries its window and the point within it; one posted to a process has
    // neither, and AppKit then hands it to no window. CoreGraphics' own setter for the point within the window is not
    // public: it is looked up by name, and without it nothing is posted.
    guard let setWindowLocation = windowLocationSetter else {
        fail(4, "CGEventSetWindowLocation is not available; nothing was posted")
    }
    let source = CGEventSource(stateID: .privateState)
    if command == "drag", let dragTo {
        // Left down at --from, dragged events along the way, left up at --to, all within the element.
        let end = CGPoint(x: box[0] + dragTo.x, y: box[1] + dragTo.y)
        let steps = 4
        var path: [(CGEventType, CGPoint)] = [(.leftMouseDown, point)]
        for step in 1...steps {
            let fraction = CGFloat(step) / CGFloat(steps)
            path.append((.leftMouseDragged, CGPoint(x: point.x + (end.x - point.x) * fraction, y: point.y + (end.y - point.y) * fraction)))
        }
        path.append((.leftMouseUp, end))
        for (type, at) in path {
            guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: at, mouseButton: .left) else {
                fail(4, "the event could not be made")
            }
            event.flags = flags
            event.setIntegerValueField(.mouseEventClickState, value: 1)
            event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(number))
            event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(number))
            if let windowField = CGEventField(rawValue: 51) {
                event.setIntegerValueField(windowField, value: Int64(number))
            }
            setWindowLocation(event, CGPoint(x: at.x - windowOrigin.x, y: at.y - windowOrigin.y))
            event.postToPid(pid)
            usleep(20_000)
        }
        print("drag: posted from \(Int(point.x)),\(Int(point.y)) to \(Int(end.x)),\(Int(end.y)) in window \(number)")
        exit(0)
    }
    if realPointer {
        let gesture: RealGesture = command == "click" ? .click(count: count, flags: flags) : .hover(from: CGPoint(x: max(point.x - 80, windowOrigin.x + 2), y: point.y))
        realPointerAct(gesture, pid: pid, point: point, window: number, mayComeForward: mayComeForward, awayMarker: awayMarker, listed: listed, source: source)
    }
    if command == "hover" {
        // A pointer move, as the copy sees one: mouse-moved events (no button) posted to its own process along a path
        // from 80 pt before the point to the point, each naming the app's window and the point within it as a click's
        // events do. Without the window fields AppKit hands a posted event to no window, and no hover tracking sees it.
        let start = CGPoint(x: max(point.x - 80, windowOrigin.x + 2), y: point.y)
        let steps = 6
        for step in 1...steps {
            let fraction = CGFloat(step) / CGFloat(steps)
            let at = CGPoint(x: start.x + (point.x - start.x) * fraction, y: start.y + (point.y - start.y) * fraction)
            guard let event = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: at, mouseButton: .left) else {
                fail(4, "the event could not be made")
            }
            event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(number))
            event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(number))
            if let windowField = CGEventField(rawValue: 51) {
                event.setIntegerValueField(windowField, value: Int64(number))
            }
            setWindowLocation(event, CGPoint(x: at.x - windowOrigin.x, y: at.y - windowOrigin.y))
            event.postToPid(pid)
            usleep(30_000)
        }
        print("hover: moved to \(Int(point.x)),\(Int(point.y)) in window \(number)")
        exit(0)
    }
    let right = command == "right-click"
    let rightHold: UInt32 = 120_000
    let phases: [CGEventType]
    switch command {
    case "mouse-down": phases = [.leftMouseDown]
    case "mouse-up": phases = [.leftMouseUp]
    case "right-click": phases = [.rightMouseDown, .rightMouseUp]
    default: phases = [.leftMouseDown, .leftMouseUp]
    }
    for click in 1...count {
        for type in phases {
            guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point,
                                      mouseButton: right ? .right : .left) else {
                fail(4, "the event could not be made")
            }
            event.flags = flags
            event.setIntegerValueField(.mouseEventClickState, value: Int64(click))
            event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(number))
            event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(number))
            if let windowField = CGEventField(rawValue: 51) {
                event.setIntegerValueField(windowField, value: Int64(number))
            }
            setWindowLocation(event, CGPoint(x: point.x - windowOrigin.x, y: point.y - windowOrigin.y))
            event.postToPid(pid)
            // A right button is held as a person holds it (about 120 ms), so the menu its down opens is on screen and
            // tracking before the up arrives, as with a person's click. What lost a click on 2026-11-13 (A16) was not the
            // release: a click posted while a menu was still closing is the click that dismisses it, and AppKit swallows
            // it; a row waits for a menu's end (its window gone) before its next click.
            usleep(right && type == .rightMouseDown ? rightHold : 20_000)
        }
    }
    print("\(command): posted at \(Int(point.x)),\(Int(point.y)) in window \(number)" + (right ? ", held \(rightHold / 1000) ms" : ""))
case "sounding":
    // Whether the process is playing audio output now (CoreAudio's own record of the process): a read, for checking
    // that a real click made no sound. "no" also for a process that never opened audio.
    guard arguments.count >= 2, let pid = pid_t(arguments[1]), pid > 0 else {
        fail(64, "usage: axdrive sounding <pid>")
    }
    var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                                             mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var target = pid
    var object = AudioObjectID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, UInt32(MemoryLayout<pid_t>.size), &target,
                                     &size, &object) == noErr else {
        fail(4, "CoreAudio did not answer for pid \(pid)")
    }
    guard object != AudioObjectID(kAudioObjectUnknown) else {
        print("no")
        exit(0)
    }
    address.mSelector = kAudioProcessPropertyIsRunningOutput
    var running: UInt32 = 0
    size = UInt32(MemoryLayout<UInt32>.size)
    guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &running) == noErr else {
        fail(4, "CoreAudio did not say whether pid \(pid) plays")
    }
    print(running != 0 ? "yes" : "no")
case "lines":
    // A text element's lines as VoiceOver reads them: the attributed text of its whole value, one JSON line a paragraph
    // with its words and the attributes a list, a quote or a format gives it. A read: nothing is pressed or typed.
    guard arguments.count >= 3, let pid = pid_t(arguments[1]) else {
        fail(64, "usage: axdrive lines <pid> <query>")
    }
    let element = find(pid, arguments[2])
    let whole = text(element, kAXValueAttribute) as NSString
    if whole.length == 0 {
        // An empty value has no attributed text to ask for (AXError -25212): one empty line.
        print(json(["line": 0, "text": ""]))
        exit(0)
    }
    var range = CFRange(location: 0, length: whole.length)
    guard let asked = AXValueCreate(.cfRange, &range) else {
        fail(4, "lines: no range value")
    }
    var given: CFTypeRef?
    let status = AXUIElementCopyParameterizedAttributeValue(element, kAXAttributedStringForRangeParameterizedAttribute as CFString, asked, &given)
    guard status == .success, let attributed = given as? NSAttributedString else {
        fail(4, "lines: the element gives no attributed text (AXError \(status.rawValue))")
    }
    let all = attributed.string as NSString
    var number = 0
    all.enumerateSubstrings(in: NSRange(location: 0, length: all.length), options: [.byParagraphs, .substringNotRequired]) { _, line, _, _ in
        var entry: [String: Any] = ["line": number, "text": all.substring(with: line)]
        number += 1
        if line.length > 0 {
            let first = attributed.attributes(at: line.location, effectiveRange: nil)
            if let prefix = first[NSAttributedString.Key("AXListItemPrefix")] {
                entry["prefix"] = (prefix as? NSAttributedString)?.string ?? "\(prefix)"
            }
            for (key, name) in [("AXListItemIndex", "index"), ("AXListItemLevel", "level"), ("AXBlockQuoteLevel", "quote")] {
                if let value = first[NSAttributedString.Key(key)] as? NSNumber {
                    entry[name] = value.intValue
                }
            }
            var fonts = Set<String>()
            var struck = false
            var underlined = false
            attributed.enumerateAttributes(in: line) { values, _, _ in
                if let font = values[NSAttributedString.Key("AXFont")] as? [String: Any],
                   let name = font["AXFontName"] as? String {
                    fonts.insert(name)
                }
                if (values[NSAttributedString.Key("AXStrikethrough")] as? NSNumber)?.boolValue == true {
                    struck = true
                }
                if (values[NSAttributedString.Key("AXUnderline")] as? NSNumber)?.intValue ?? 0 != 0 {
                    underlined = true
                }
            }
            entry["fonts"] = fonts.sorted()
            entry["struck"] = struck
            entry["underlined"] = underlined
        }
        print(json(entry))
    }
    if all.length == 0 || all.hasSuffix("\n") {
        print(json(["line": number, "text": ""]))
    }
case "text-viewport":
    // Read the actual viewport and glyphs in the same screen coordinates, including after an editor scroll.
    guard arguments.count >= 3, let pid = pid_t(arguments[1]) else { fail(64, "usage: axdrive text-viewport <pid> <query> [offsets]") }
    let editor = find(pid, arguments[2])
    let length = (text(editor, kAXValueAttribute) as NSString).length
    var ancestor = attribute(editor, kAXParentAttribute).map { $0 as! AXUIElement }
    while let current = ancestor, text(current, kAXRoleAttribute) != kAXScrollAreaRole {
        ancestor = attribute(current, kAXParentAttribute).map { $0 as! AXUIElement }
    }
    guard let ancestor, let viewport = frame(ancestor) else { fail(4, "text-viewport: missing scroll area") }
    var selection = CFRange()
    guard let selected = attribute(editor, kAXSelectedTextRangeAttribute), CFGetTypeID(selected) == AXValueGetTypeID(),
          AXValueGetValue(selected as! AXValue, .cfRange, &selection) else { fail(4, "text-viewport: missing text selection") }
    let caret = selection.location + selection.length
    var glyphs: [String: [CGFloat]] = [:]
    for offset in Set([0, max(0, length - 1), caret - 1, caret] + arguments.dropFirst(3).compactMap { Int($0) }) where offset < length && offset >= 0 {
        var range = CFRange(location: offset, length: 1)
        var reply: CFTypeRef?
        var rect = CGRect.zero
        if let asked = AXValueCreate(.cfRange, &range),
           AXUIElementCopyParameterizedAttributeValue(editor, kAXBoundsForRangeParameterizedAttribute as CFString, asked, &reply) == .success,
           let reply, CFGetTypeID(reply) == AXValueGetTypeID(), AXValueGetValue(reply as! AXValue, .cgRect, &rect) {
            glyphs[String(offset)] = [rect.minX, rect.minY, rect.width, rect.height]
        }
    }
    print(json(["viewport": viewport, "glyphs": glyphs, "length": length, "caret": caret]))
case "focused":
    // The element that has the keyboard in the app (its AXFocusedUIElement) as a tree line with its selected range, or
    // status 3 when nothing in the app has it: a read, for checking what a click gave the keyboard to.
    guard arguments.count >= 2, let pid = pid_t(arguments[1]), pid > 1 else {
        fail(64, "usage: axdrive focused <pid>")
    }
    let application = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(application, messagingTimeout)
    guard let focused = attribute(application, kAXFocusedUIElementAttribute).map({ $0 as! AXUIElement }) else {
        fail(3, "nothing in the app has the keyboard")
    }
    var line = fullEntry(of: Node(element: focused, path: "-", depth: 0, values: Values(focused, treeAttributes)))
    var range = CFRange()
    if let selected = attribute(focused, kAXSelectedTextRangeAttribute), CFGetTypeID(selected) == AXValueGetTypeID(),
       AXValueGetValue(selected as! AXValue, .cfRange, &range) {
        line["selectedRange"] = [range.location, range.length]
    }
    print(json(line))
case "popup-menu":
    // The context menu the app shows now (its window at the pop-up menu level, 101), found by Accessibility's hit test
    // inside that window: a menu the app pops up for a view outside the tree (NSMenu.popUpContextMenu) is the child of no
    // window and so missing from `tree`. Prints the menu's items as tree lines (paths "m/<index>"); with --press <title>
    // performs AXPress on the first item whose title starts with <title> (ignoring case), as a person's choice; with
    // --cancel performs AXCancel on the menu. Status 3 when the app shows no pop-up menu, 4 when the hit test inside it
    // finds no menu, 5 when no item matches --press.
    guard arguments.count >= 2, let pid = pid_t(arguments[1]), pid > 1 else {
        fail(64, "usage: axdrive popup-menu <pid> [--press <title> | --cancel]")
    }
    var pressTitle: String?
    var cancel = false
    var rest = Array(arguments.dropFirst(2))
    while let option = rest.first {
        rest.removeFirst()
        switch option {
        case "--press" where !rest.isEmpty:
            pressTitle = rest.removeFirst()
        case "--cancel":
            cancel = true
        default:
            fail(64, "usage: axdrive popup-menu <pid> [--press <title> | --cancel]")
        }
    }
    let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
    let menuWindows = list.filter {
        ($0[kCGWindowOwnerPID as String] as? Int).map(pid_t.init) == pid && ($0[kCGWindowLayer as String] as? Int) == 101
    }
    guard let bounds = menuWindows.compactMap({ entry -> CGRect? in
        guard let dictionary = entry[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: dictionary as CFDictionary)
    }).first else {
        fail(3, "the app shows no pop-up menu")
    }
    let application = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(application, messagingTimeout)
    // Points down the middle of the window, from the top: the first that lands in an element under a menu.
    var menu: AXUIElement?
    var y = bounds.minY + 10
    while menu == nil, y < bounds.maxY {
        var hit: AXUIElement?
        if AXUIElementCopyElementAtPosition(application, Float(bounds.midX), Float(y), &hit) == .success, var element = hit {
            for _ in 0..<6 {
                if text(element, kAXRoleAttribute) == "AXMenu" {
                    menu = element
                    break
                }
                guard let parent = attribute(element, kAXParentAttribute) else { break }
                element = parent as! AXUIElement
            }
        }
        y += 12
    }
    guard let menu else {
        fail(4, "the hit test inside the app's pop-up menu window (\(Int(bounds.width))×\(Int(bounds.height))) found no menu")
    }
    let items = (attribute(menu, kAXChildrenAttribute) as? [AXUIElement]) ?? []
    if cancel {
        let answer = AXUIElementPerformAction(menu, kAXCancelAction as CFString)
        print("cancel \(answer.rawValue)")
    } else if let pressTitle {
        guard let item = items.first(where: { text($0, kAXTitleAttribute).lowercased().hasPrefix(pressTitle.lowercased()) }) else {
            fail(5, "no item of the pop-up menu starts with \(pressTitle)")
        }
        let answer = AXUIElementPerformAction(item, kAXPressAction as CFString)
        print("pressed \(text(item, kAXTitleAttribute)) \(answer.rawValue)")
    } else {
        for (index, item) in items.enumerated() {
            print(json(fullEntry(of: Node(element: item, path: "m/\(index)", depth: 1, values: Values(item, treeAttributes)))))
        }
    }
case "pointer":
    // Where the real pointer is (top-left global coordinates): a read, for checking that a real click did not move it.
    let location = CGEvent(source: nil)?.location ?? .zero
    print("\(Int(location.x)) \(Int(location.y))")
case "find":
    guard arguments.count >= 3, let pid = pid_t(arguments[1]) else {
        fail(64, "usage: axdrive find <pid> <query>")
    }
    guard let hit = Query(arguments[2]).first(in: windows(of: pid).1) else {
        fail(3, "no element matches \(arguments[2])")
    }
    print(json(fullEntry(of: hit)))
case "texts":
    // What the runner's App.texts() collects from a tree, read in one call per element: each element's non-empty
    // title, description and value, in the tree's order, one JSON string a line.
    guard arguments.count >= 2, let pid = pid_t(arguments[1]) else {
        fail(64, "usage: axdrive texts <pid> [depth]")
    }
    let limit = arguments.count > 2 ? Int(arguments[2]) ?? 60 : 60
    let shownAttributes = walkAttributes + [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute]
    for node in readTree(roots: windows(of: pid).1.enumerated().map { ($0.element, "w\($0.offset)") }, depth: limit,
                         attributes: shownAttributes, lanes: lanes) {
        for name in [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute] {
            let shown = node.values.text(name)
            if !shown.isEmpty, let line = try? JSONSerialization.data(withJSONObject: shown, options: [.fragmentsAllowed]) {
                print(String(decoding: line, as: UTF8.self))
            }
        }
    }
case "windows":
    let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
    var titles: [pid_t: [String]] = [:]
    for entry in list {
        guard let owner = (entry[kCGWindowOwnerPID as String] as? Int).map(pid_t.init), titles[owner] == nil else { continue }
        let application = AXUIElementCreateApplication(owner)
        AXUIElementSetMessagingTimeout(application, 1)
        titles[owner] = ((attribute(application, kAXWindowsAttribute) as? [AXUIElement]) ?? []).map { text($0, kAXTitleAttribute) }
    }
    for entry in list {
        let owner = (entry[kCGWindowOwnerPID as String] as? Int) ?? 0
        let bounds = entry[kCGWindowBounds as String] as? [String: Any] ?? [:]
        print(json([
            "pid": owner, "owner": entry[kCGWindowOwnerName as String] as? String ?? "", "layer": entry[kCGWindowLayer as String] as? Int ?? 0,
            "number": entry[kCGWindowNumber as String] as? Int ?? 0,
            "x": bounds["X"] ?? 0, "y": bounds["Y"] ?? 0, "width": bounds["Width"] ?? 0, "height": bounds["Height"] ?? 0,
            "titles": titles[pid_t(owner)] ?? [],
        ]))
    }
case "onscreen":
    guard arguments.count >= 2, let pid = pid_t(arguments[1]) else {
        fail(64, "usage: axdrive onscreen <pid>")
    }
    let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
    print(list.filter { ($0[kCGWindowOwnerPID as String] as? Int).map(pid_t.init) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 }.count)
case "menu":
    guard arguments.count >= 3, let pid = pid_t(arguments[1]) else {
        fail(64, "usage: axdrive menu <pid> <item>[/<item>...]")
    }
    let application = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(application, 5)
    // The menu bar is out of reach for moments a person never meets: macOS refuses Accessibility to this driver
    // process now and then (kAXErrorAPIDisabled; `AXIsProcessTrusted()` answers false for that moment, measured on
    // 2026-11-13; the copy sets its menus once at launch), and a busy app misses the messaging timeout
    // (kAXErrorCannotComplete). Ask again for up to 5 s, and report a busy app (status 5, which
    // the runner asks again) rather than "no menu bar".
    let transient: Set<AXError> = [.cannotComplete, .notImplemented, .apiDisabled]
    var bar: CFTypeRef?
    var answer = AXError.cannotComplete
    for attempt in 0..<10 {
        answer = AXUIElementCopyAttributeValue(application, kAXMenuBarAttribute as CFString, &bar)
        noteRefusal(answer)
        guard transient.contains(answer), attempt < 9 else { break }
        usleep(500_000)
    }
    if transient.contains(answer) {
        fail(5, "the app's menu bar stayed out of reach of Accessibility for 5 s (AXError \(answer.rawValue)); not a missing menu bar")
    }
    guard answer == .success, let found = bar else {
        fail(3, "no menu bar (AXError \(answer.rawValue))")
    }
    var current = found as! AXUIElement
    for title in arguments[2].split(separator: "/").map(String.init) {
        var level = children(current)
        if level.count == 1, text(level[0], kAXRoleAttribute) == "AXMenu" {
            level = children(level[0])
        }
        // Never the Apple menu: it lists the owner's recent files and applications.
        if text(current, kAXRoleAttribute) == "AXMenuBar" {
            level = level.filter { text($0, kAXTitleAttribute) != "Apple" }
        }
        guard let next = level.first(where: { text($0, kAXTitleAttribute) == title }) else {
            fail(3, "no menu item \(title); found \(level.map { text($0, kAXTitleAttribute) })")
        }
        current = next
    }
    report(AXUIElementPerformAction(current, kAXPressAction as CFString), "menu")
case "dock":
    guard arguments.count >= 2 else {
        fail(64, "usage: axdrive dock <app>")
    }
    let wanted = URL(filePath: arguments[1]).resolvingSymlinksInPath().standardizedFileURL.path
    guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else {
        fail(2, "no Dock process")
    }
    let application = AXUIElementCreateApplication(dock.processIdentifier)
    AXUIElementSetMessagingTimeout(application, 5)
    for list in (attribute(application, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
        for item in (attribute(list, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
            guard let url = attribute(item, kAXURLAttribute) as? URL ?? (attribute(item, kAXURLAttribute) as? NSURL).map({ $0 as URL }),
                url.resolvingSymlinksInPath().standardizedFileURL.path == wanted
            else {
                continue
            }
            print(json([
                "title": text(item, kAXTitleAttribute), "badge": text(item, "AXStatusLabel"),
                "running": text(item, "AXIsApplicationRunning") == "1",
            ]))
            exit(0)
        }
    }
    fail(3, "the Dock shows no item of \(wanted)")
case "open-menu":
    // An outside assistive client opens the menu of a control and reads it, as VoiceOver does in a frontmost app:
    // AXShowMenu when the control lists it, else AXPress; then the AXMenu found under the control or the application,
    // its items' titles and whether each is enabled; then AXCancel on the menu, and the menu must close. A menu tracks
    // on the app's main thread, so the call that opens it may answer "cannot complete" (-25204) while the menu is open:
    // that answer is printed, never taken for a failure. Only for a copy the row brought to the front itself.
    guard arguments.count >= 3, let pid = pid_t(arguments[1]) else {
        fail(64, "usage: axdrive open-menu <pid> <query>")
    }
    let control = find(pid, arguments[2])
    refuseUnlessEnabled(control, arguments[2])
    let application = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(application, 2)
    AXUIElementSetMessagingTimeout(control, 1)
    let opener = actions(control).contains("AXShowMenu") ? "AXShowMenu" : kAXPressAction as String
    let opened = AXUIElementPerformAction(control, opener as CFString)
    func openMenu() -> AXUIElement? {
        (children(control) + children(application)).first { text($0, kAXRoleAttribute) == "AXMenu" }
    }
    var menu: AXUIElement?
    let opening = Date()
    while menu == nil, Date().timeIntervalSince(opening) < 3 {
        menu = openMenu()
        if menu == nil { usleep(100_000) }
    }
    guard let menu else {
        fail(3, "no menu opened after \(opener) (it answered \(opened.rawValue))")
    }
    let items = children(menu).filter { text($0, kAXRoleAttribute) == "AXMenuItem" }.map { item -> [String: Any] in
        ["title": text(item, kAXTitleAttribute), "enabled": (attribute(item, kAXEnabledAttribute) as? Bool) ?? false]
    }
    let cancelled = AXUIElementPerformAction(menu, kAXCancelAction as CFString)
    var closed = false
    let closing = Date()
    while !closed, Date().timeIntervalSince(closing) < 3 {
        closed = openMenu() == nil
        if !closed { usleep(100_000) }
    }
    print(json(["opener": opener, "answer": Int(opened.rawValue), "items": items, "cancel": Int(cancelled.rawValue), "closed": closed]))
    exit(closed ? 0 : 4)
case "frontmost":
    print(NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0)
case "raise":
    guard arguments.count >= 2, let pid = pid_t(arguments[1]) else {
        fail(64, "usage: axdrive raise <pid>")
    }
    let application = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(application, 5)
    // FABRIC_RAISE_WITHOUT_AXFRONTMOST=1 leaves AXFrontmost unset, as when a system prompt's agent keeps it from being
    // honoured, so the proof of the LaunchServices activation below can run whoever is in front.
    let skipAX = ProcessInfo.processInfo.environment["FABRIC_RAISE_WITHOUT_AXFRONTMOST"] == "1"
    let front = skipAX ? AXError.success : AXUIElementSetAttributeValue(application, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    if let window = (attribute(application, kAXWindowsAttribute) as? [AXUIElement])?.first(where: { text($0, kAXSubroleAttribute) == "AXStandardWindow" }) {
        _ = AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
    }
    // AXFrontmost is not honoured while a system prompt's agent (UserNotificationCenter's "Allow … to find devices on
    // local networks?") is the front application: the front is read from LaunchServices, never assumed, and a copy
    // that did not come forward is activated by LaunchServices through its own bundle path (each instance runs its own
    // copy, so the path names this process). The prompt is never touched.
    if !raised(pid, within: 1.0) {
        if let bundle = NSRunningApplication(processIdentifier: pid)?.bundleURL {
            // An activation takes the person's focus, so LaunchServices brings the copy forward only while the run does
            // not ask for the built-in display (WindowScreenRequest.allowsActivation), as the driver's own opens do.
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = ProcessInfo.processInfo.environment["FABRIC_WINDOW_SCREEN"]?.lowercased() != "builtin"
            let answered = DispatchSemaphore(value: 0)
            NSWorkspace.shared.openApplication(at: bundle, configuration: configuration) { _, _ in answered.signal() }
            _ = answered.wait(timeout: .now() + 5)
        }
        guard raised(pid, within: 3.0) else {
            fail(4, "raise: pid \(pid) is not frontmost after AXFrontmost and a LaunchServices activation; the front is pid \(launchServicesFront() ?? 0)")
        }
        print("raise: ok (activated through LaunchServices; AXFrontmost answered \(front.rawValue))")
        exit(0)
    }
    report(front, "raise")
case "banners", "banner":
    let banners = Banners.all()
    if command == "banners" {
        for banner in banners {
            print(json(["texts": banner.texts, "actions": banner.actions]))
        }
        exit(0)
    }
    guard arguments.count >= 3 else {
        fail(64, "usage: axdrive banner <text> press|action <title>|reply <reply>")
    }
    guard let banner = banners.last(where: { $0.texts.contains { $0.localizedCaseInsensitiveContains(arguments[1]) } }) else {
        fail(3, "no banner shows \(arguments[1])")
    }
    switch arguments[2] {
    case "press":
        report(AXUIElementPerformAction(banner.element, kAXPressAction as CFString), "press")
    case "action":
        guard arguments.count >= 4 else { fail(64, "usage: axdrive banner <text> action <title>") }
        let title = arguments[3]
        if let action = actions(banner.element).first(where: { Banners.actionTitle($0) == title }) {
            report(AXUIElementPerformAction(banner.element, action as CFString), "banner action")
        }
        if let button = Banners.descendants(of: banner.element).first(where: { Banners.isButton($0, title) }) {
            report(AXUIElementPerformAction(button, kAXPressAction as CFString), "banner action")
        }
        fail(3, "the matching banner offers no \(title); it offers \(banner.actions)")
    case "reply":
        guard arguments.count >= 4 else { fail(64, "usage: axdrive banner <text> reply <reply>") }
        Banners.reply(arguments[3], on: banner)
    default:
        fail(64, "unknown banner action \(arguments[2])")
    }
case "hit":
    // The element the app's own accessibility hit test answers at a screen point (top-left origin, points), with its
    // ancestors' roles and labels up to the window: what lies under a point, as VoiceOver's cursor finds it. Reads only.
    guard arguments.count >= 4, let pid = pid_t(arguments[1]), let x = Float(arguments[2]), let y = Float(arguments[3]) else {
        fail(64, "usage: axdrive hit <pid> <x> <y>")
    }
    let application = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(application, messagingTimeout)
    var hit: AXUIElement?
    guard AXUIElementCopyElementAtPosition(application, x, y, &hit) == .success, var element = hit else {
        fail(3, "nothing at \(x) \(y)")
    }
    var chain: [String] = []
    for _ in 0..<12 {
        let role = text(element, kAXRoleAttribute)
        let name = [kAXTitleAttribute, kAXDescriptionAttribute].map { text(element, $0) }.first { !$0.isEmpty } ?? ""
        chain.append("\(role)|\(name.prefix(60))")
        if role == "AXWindow" { break }
        guard let parent = attribute(element, kAXParentAttribute) else { break }
        element = parent as! AXUIElement
    }
    print(chain.joined(separator: "\t"))
case "frames":
    // Every element matching the query, with its size in points and the names of its custom actions: what a row needs
    // to tell drawn content apart where labels read the same (a typeset formula and its source text).
    guard arguments.count >= 3, let pid = pid_t(arguments[1]) else {
        fail(64, "usage: axdrive frames <pid> <query>")
    }
    let query = Query(arguments[2])
    walk(windows(of: pid).1, depth: 60) { node in
        guard query.matches(node) else {
            return true
        }
        let box = frame(node.element) ?? [0, 0, 0, 0]
        let custom = (attribute(node.element, "AXCustomActions") as? [AnyObject] ?? []).map { item -> String in
            if let entry = item as? [String: Any] {
                return (entry["AXCustomActionName"] ?? entry["name"]).map { "\($0)" } ?? "\(entry)"
            }
            return CFGetTypeID(item) == AXUIElementGetTypeID() ? text(item as! AXUIElement, kAXDescriptionAttribute) : "\(item)"
        }
        print(json([
            "path": node.path, "role": text(node.element, kAXRoleAttribute), "description": text(node.element, kAXDescriptionAttribute),
            "width": box[2], "height": box[3], "frame": box, "customActions": custom, "children": children(node.element).count,
        ]))
        return true
    }
case "place":
    guard arguments.count >= 4, let pid = pid_t(arguments[1]), let slot = Int(arguments[2]), let slots = Int(arguments[3]),
          slots > 0, (0..<slots).contains(slot) else {
        fail(64, "usage: axdrive place <pid> <slot> <slots> [--raise]")
    }
    place(pid, slot: slot, of: slots, raise: arguments.dropFirst(4).contains("--raise"))
case "scroll":
    // Real scrolling: scroll-wheel events in points posted to the app's own process (CGEventPostToPid), never to the
    // session, at the element's middle or at --at X,Y from its top-left, with the app's window under that point named in
    // each event as a click names it, so the app's own hit testing decides which view scrolls. The real pointer does not
    // move and the frontmost application does not change. --by is the distance of one event in points, positive to move
    // the content up (towards the end of a transcript), --times how many events, 40 ms apart. With --lines, --by counts a
    // mouse wheel's notches in lines (not precise, as a wheel's are), and 0 is a notch that moves nothing up or down, which
    // a one-line notch reads as under some of the Mac's scroll settings (row K16).
    guard arguments.count >= 3, let pid = pid_t(arguments[1]), pid > 1 else {
        fail(64, "usage: axdrive scroll <pid> <query> --by POINTS|LINES [--lines yes] [--times N] [--at X,Y]")
    }
    var offset: CGPoint?
    var by: Int32?
    var lines = false
    var times = 1
    var realPointer = false
    var mayComeForward = false
    var awayMarker = ""
    var options = Array(arguments.dropFirst(3))
    while !options.isEmpty {
        let option = options.removeFirst()
        guard let value = options.first else { fail(64, "\(option) needs a value") }
        options.removeFirst()
        switch option {
        case "--at":
            let parts = value.split(separator: ",").compactMap { Double($0) }
            guard parts.count == 2, parts.allSatisfy({ $0 >= 0 }) else { fail(64, "--at takes X,Y, points from the element's top-left") }
            offset = CGPoint(x: parts[0], y: parts[1])
        case "--by":
            guard let number = Int32(value), abs(number) <= 2000 else { fail(64, "--by takes points, not 0, at most 2000") }
            by = number
        case "--lines":
            guard value == "yes" else { fail(64, "--lines takes yes") }
            lines = true
        case "--pointer":
            guard value == "real" else { fail(64, "--pointer takes real") }
            realPointer = true
        case "--may-come-forward":
            mayComeForward = value == "yes"
        case "--away-marker":
            awayMarker = value
        case "--times":
            guard let number = Int(value), (1...200).contains(number) else { fail(64, "--times takes 1 to 200") }
            times = number
        default:
            fail(64, "unknown option \(option)")
        }
    }
    guard let by else { fail(64, "scroll needs --by POINTS") }
    guard by != 0 || lines else { fail(64, "--by takes points, not 0, at most 2000 (0 only as a wheel notch, with --lines yes)") }
    guard CGPreflightPostEventAccess() else {
        fail(6, "this driver may not post events (CGPreflightPostEventAccess); nothing was posted and nothing was asked")
    }
    let element = find(pid, arguments[2])
    guard let box = frame(element), box[2] > 0, box[3] > 0 else {
        fail(3, "the match has no frame on screen")
    }
    let inside = offset ?? CGPoint(x: box[2] / 2, y: box[3] / 2)
    guard inside.x < box[2], inside.y < box[3] else {
        fail(64, "\(Int(inside.x)),\(Int(inside.y)) lies outside the element (\(Int(box[2])) by \(Int(box[3])) points)")
    }
    let point = CGPoint(x: box[0] + inside.x, y: box[1] + inside.y)
    let listed = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
    let window = listed.first { entry in
        guard (entry[kCGWindowOwnerPID as String] as? Int).map(pid_t.init) == pid,
              let bounds = entry[kCGWindowBounds as String] as? [String: Double] else { return false }
        return CGRect(x: bounds["X"] ?? 0, y: bounds["Y"] ?? 0, width: bounds["Width"] ?? 0, height: bounds["Height"] ?? 0).contains(point)
    }
    guard let window, let number = window[kCGWindowNumber as String] as? Int else {
        fail(2, "no window of the app on screen under \(Int(point.x)),\(Int(point.y))")
    }
    let windowBounds = window[kCGWindowBounds as String] as? [String: Double] ?? [:]
    let windowOrigin = CGPoint(x: windowBounds["X"] ?? 0, y: windowBounds["Y"] ?? 0)
    guard let setWindowLocation = windowLocationSetter else {
        fail(4, "CGEventSetWindowLocation is not available; nothing was posted")
    }
    let source = CGEventSource(stateID: .privateState)
    if realPointer {
        realPointerAct(.scroll(by: by, lines: lines, times: times), pid: pid, point: point, window: number, mayComeForward: mayComeForward,
                       awayMarker: awayMarker, listed: listed, source: source)
    }
    for _ in 1...times {
        // A wheel delta of -by moves the content up, as a person's scroll towards the end of a list does.
        guard let event = CGEvent(scrollWheelEvent2Source: source, units: lines ? .line : .pixel, wheelCount: 1, wheel1: -by, wheel2: 0, wheel3: 0) else {
            fail(4, "the event could not be made")
        }
        event.location = point
        event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(number))
        event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(number))
        if let windowField = CGEventField(rawValue: 51) {
            event.setIntegerValueField(windowField, value: Int64(number))
        }
        setWindowLocation(event, CGPoint(x: point.x - windowOrigin.x, y: point.y - windowOrigin.y))
        event.postToPid(pid)
        usleep(40_000)
    }
    print("scroll: posted \(times) event(s) of \(by) points at \(Int(point.x)),\(Int(point.y)) in window \(number)")
case "restore-frame":
    // Measure the window without raising it. Only the acceptance copy may be repositioned.
    guard arguments.count == 3, let pid = pid_t(arguments[1]), pid > 1,
          NSRunningApplication(processIdentifier: pid)?.bundleIdentifier?.hasPrefix("app.fabric.mac.acceptance.") == true
    else { fail(64, "usage: axdrive restore-frame <acceptance PID> read|builtin|external") }
    let operation = arguments[2]
    let window = windows(of: pid).1.first { text($0, kAXSubroleAttribute) == "AXStandardWindow" }
    guard let window else { fail(2, "no standard window") }
    if operation == "areas" {
        let areas = [true, false].compactMap { screenArea(builtin: $0) }
        print(json(areas.map { [$0.minX, $0.minY, $0.width, $0.height] }))
        exit(0)
    }
    if operation != "read" {
        guard operation == "builtin" || operation == "external" else { fail(64, "unknown display") }
        guard let area = screenArea(builtin: operation == "builtin") else { fail(3, "display unavailable") }
        let extent = CGSize(width: min(operation == "builtin" ? 842 : 965, area.width - 60),
                            height: min(operation == "builtin" ? 558 : 653, area.height - 80))
        let target = CGPoint(x: area.minX + 37, y: area.minY + 53)
        setPoint(window, kAXPositionAttribute, target)
        setSize(window, kAXSizeAttribute, extent)
        print(json([target.x, target.y, extent.width, extent.height]))
        exit(0)
    }
    let origin = point(window, kAXPositionAttribute)
    let extent = size(window, kAXSizeAttribute)
    print("[\(origin.x),\(origin.y),\(extent.width),\(extent.height)]")
case "resize":
    // Sets the size of the app's standard window through Accessibility, as `place` does, kept inside the built-in
    // display's visible area (never another display): the window's top-left stays where it is unless the size would
    // reach past the area, then it moves in.
    guard arguments.count == 4, let pid = pid_t(arguments[1]), pid > 1, let width = Double(arguments[2]), let height = Double(arguments[3]),
          width >= 100, height >= 100 else {
        fail(64, "usage: axdrive resize <pid> <width> <height> (points, at least 100)")
    }
    guard let area = builtinArea() else {
        fail(4, "no built-in display")
    }
    let application = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(application, 5)
    let standard = ((attribute(application, kAXWindowsAttribute) as? [AXUIElement]) ?? [])
        .filter { text($0, kAXSubroleAttribute) == "AXStandardWindow" }
    guard let window = standard.first else {
        fail(2, "no standard window")
    }
    let target = CGSize(width: min(width, area.width), height: min(height, area.height))
    var origin = point(window, kAXPositionAttribute)
    origin.x = max(area.minX, min(origin.x, area.maxX - target.width))
    origin.y = max(area.minY, min(origin.y, area.maxY - target.height))
    setPoint(window, kAXPositionAttribute, origin)
    setSize(window, kAXSizeAttribute, target)
    let now = size(window, kAXSizeAttribute)
    print("resize: \(Int(now.width)) by \(Int(now.height)) at \(Int(origin.x)),\(Int(origin.y))")
case "system-note":
    // A test copy's stand-in for a sleep, a wake or the network path going and coming back (FABRIC_SUITE_SYSTEM_EVENTS):
    // a distributed note under the run's own prefix, delivered at once also to a copy that is not the active app. Only
    // names of the test namespace are posted, so no other process on the Mac observes them.
    let notes = ["willSleep", "didWake", "pathLost", "pathRestored"]
    guard arguments.count == 2, arguments[1].hasPrefix("app.fabric.test."), let note = arguments[1].split(separator: ".").last,
        notes.contains(String(note))
    else {
        fail(64, "usage: axdrive system-note app.fabric.test.<prefix>.<\(notes.joined(separator: "|"))>")
    }
    DistributedNotificationCenter.default().postNotificationName(
        Notification.Name(arguments[1]), object: nil, userInfo: nil, deliverImmediately: true)
    print("posted \(arguments[1])")
case "area":
    guard let area = builtinArea() else {
        fail(4, "no built-in display")
    }
    print("\(Int(area.minX)) \(Int(area.minY)) \(Int(area.width)) \(Int(area.height))")
case "quit-event":
    guard arguments.count >= 2, let pid = pid_t(arguments[1]), pid > 1 else {
        fail(64, "usage: axdrive quit-event <pid> [logout] (one process, above 1)")
    }
    let target = NSAppleEventDescriptor(processIdentifier: pid)
    guard NSRunningApplication(processIdentifier: pid) != nil else {
        fail(3, "no application with pid \(pid)")
    }
    // The consent check is addressed to the process the event goes to, by its pid, never by its bundle identifier: the
    // Apple event service may resolve an identifier to another process, as it did on 2026-11-17 for a test copy (a
    // stale record of an ended copy, whose port nobody read, so the check never answered). Consent is the target's
    // code identity's either way; the pid names the one process the event is sent to. The check never asks
    // (askUserIfNeeded false) and is bounded: no answer in 5 s is "would ask", nothing is sent, and the runner takes
    // the in-app path, which needs no consent.
    let answered = DispatchSemaphore(value: 0)
    var permission: OSStatus = noErr
    let check = Thread {
        permission = AEDeterminePermissionToAutomateTarget(target.aeDesc, AEEventClass(kCoreEventClass), AEEventID(kAEQuitApplication), false)
        answered.signal()
    }
    check.start()
    guard answered.wait(timeout: .now() + 5) == .success else {
        print("would ask (no answer in 5 s)")
        exit(5)
    }
    guard permission == noErr else {
        print("would ask \(permission)")
        exit(5)
    }
    let event = NSAppleEventDescriptor(
        eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEQuitApplication), targetDescriptor: target,
        returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
    if arguments.count >= 3, arguments[2] == "logout" {
        event.setAttribute(NSAppleEventDescriptor(typeCode: OSType(kAEReallyLogOut)), forKeyword: AEKeyword(kAEQuitReason))
    }
    do {
        // kAEDoNotPromptForUserConsent: should the check above be wrong, the send fails instead of asking.
        _ = try event.sendEvent(options: [.noReply, NSAppleEventDescriptor.SendOptions(rawValue: 0x0002_0000)], timeout: 5)
        print("sent")
    } catch {
        fail(4, "the quit event was not sent: \(error)")
    }
default:
    fail(64, "unknown command \(command)")
}
exit(0)
}

/// `axdrive serve`: the long-lived driver of one runner. Reads one request per line on standard input,
/// `{"argv": ["tree", "<pid>", "60"], "env": {"AXDRIVE_TIMEOUT": "1"}}`, runs it on a thread of its own as a process
/// started for that command would run, and answers one line, `{"status": 0, "out": "...", "err": ""}`, in order. It
/// ends when its standard input closes (the runner released its instance, or ended). Requests run one at a time.
func serve() -> Never {
    while let line = readLine(strippingNewline: true) {
        let request = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any]
        guard let argv = request?["argv"] as? [String], !argv.isEmpty, argv.first != "serve" else {
            answer(status: 64, out: Data(), err: Data("not a request: \(line.prefix(120))\n".utf8))
            continue
        }
        let added = request?["env"] as? [String: String] ?? [:]
        let call = Call(environment: ProcessInfo.processInfo.environment.merging(added) { _, given in given }, serving: true)
        let thread = Thread {
            Thread.current.threadDictionary["axdrive.call"] = call
            // A short timeout is the call's own: every element made from here takes the call's, or the default.
            AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), patient ? 0 : messagingTimeout)
            perform(argv)
        }
        thread.stackSize = 16 << 20
        thread.start()
        call.done.wait()
        noteRefusals(of: call, command: argv.first == "--in-app" ? "in-app" : argv[0])
        answer(status: call.status, out: call.out, err: call.err)
    }
    Darwin.exit(0)
}

/// Writes one answer line of `serve`.
func answer(status: Int32, out: Data, err: Data) {
    let object: [String: Any] = ["status": Int(status), "out": String(decoding: out, as: UTF8.self), "err": String(decoding: err, as: UTF8.self)]
    var line = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{\"status\": 4, \"out\": \"\", \"err\": \"unencodable answer\\n\"}".utf8)
    line.append(UInt8(ascii: "\n"))
    FileHandle.standardOutput.write(line)
}

if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "serve" {
    serve()
}
perform(Array(CommandLine.arguments.dropFirst()))

/// The banners Notification Center draws, read through the Accessibility tree of its process
/// (`com.apple.notificationcenterui`): an element whose subrole starts with `AXNotificationCenter`, or a group that offers
/// custom actions, the deepest one of each banner. Nothing here opens the Notification Center history: that would open
/// a panel on the main display.
enum Banners {
    /// One banner.
    struct Banner {
        let element: AXUIElement
        let texts: [String]
        let actions: [String]
    }

    /// The Notification Center process.
    static var process: pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui").first?.processIdentifier
    }

    /// Every banner shown now.
    static func all() -> [Banner] {
        guard let pid = process else {
            return []
        }
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 3)
        let windows = (attribute(application, kAXWindowsAttribute) as? [AXUIElement]) ?? []
        var found: [Banner] = []
        walk(windows, depth: 14) { node in
            let element = node.element
            let subrole = text(element, kAXSubroleAttribute)
            let named = actions(element).filter { $0.hasPrefix("Name:") }
            if subrole.hasPrefix("AXNotificationCenter") || (text(element, kAXRoleAttribute) == "AXGroup" && !named.isEmpty) {
                found.removeAll { banner in isAncestor(element, of: banner.element) == false && isAncestor(banner.element, of: element) }
                found.append(Banner(element: element, texts: allTexts(element), actions: actions(element).map(actionTitle)))
            }
            return true
        }
        return found
    }

    /// Whether `ancestor` contains `element`.
    static func isAncestor(_ ancestor: AXUIElement, of element: AXUIElement) -> Bool {
        var current = attribute(element, kAXParentAttribute).map { $0 as! AXUIElement }
        while let node = current {
            if CFEqual(node, ancestor) {
                return true
            }
            current = attribute(node, kAXParentAttribute).map { $0 as! AXUIElement }
        }
        return false
    }

    /// Every text of `element` and its descendants.
    static func allTexts(_ element: AXUIElement) -> [String] {
        var texts: [String] = []
        walk([element], depth: 8) { node in
            texts += labels(node.element)
            return true
        }
        var seen = Set<String>()
        return texts.filter { seen.insert($0).inserted }
    }

    /// The title of an action name: `Name:Reply\nTarget:...` reads `Reply`.
    static func actionTitle(_ raw: String) -> String {
        guard raw.hasPrefix("Name:") else {
            return raw
        }
        return String(raw.dropFirst(5).prefix { $0 != "\n" })
    }

    /// Presses Reply on `banner`, sets `reply` into the field that appears and sends it with the field's own controls.
    static func reply(_ reply: String, on banner: Banner) -> Never {
        let raw = actions(banner.element)
        if let action = raw.first(where: { actionTitle($0) == "Reply" }) {
            _ = AXUIElementPerformAction(banner.element, action as CFString)
        } else if let button = descendants(of: banner.element).first(where: { isButton($0, "Reply") }) {
            _ = AXUIElementPerformAction(button, kAXPressAction as CFString)
        } else {
            fail(3, "the banner offers no Reply; it offers \(banner.actions)")
        }
        var field: AXUIElement?
        for _ in 0..<40 {
            field = (descendants(of: banner.element) + windowsDescendants()).first { ["AXTextField", "AXTextArea"].contains(text($0, kAXRoleAttribute)) }
            if field != nil {
                break
            }
            usleep(100_000)
        }
        guard let field else {
            fail(3, "no reply field appeared")
        }
        _ = AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        guard AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, reply as CFString) == .success else {
            fail(4, "the reply could not be set into the field")
        }
        var parent = attribute(field, kAXParentAttribute).map { $0 as! AXUIElement }
        for _ in 0..<3 {
            guard let scope = parent else { break }
            if let send = descendants(of: scope).first(where: { isButton($0, "Send") }) {
                report(AXUIElementPerformAction(send, kAXPressAction as CFString), "reply")
            }
            parent = attribute(scope, kAXParentAttribute).map { $0 as! AXUIElement }
        }
        if actions(field).contains("AXConfirm") {
            report(AXUIElementPerformAction(field, "AXConfirm" as CFString), "reply")
        }
        fail(3, "no Send button and no AXConfirm on the reply field, which offers \(actions(field))")
    }

    /// Every descendant of `element`.
    static func descendants(of element: AXUIElement) -> [AXUIElement] {
        var found: [AXUIElement] = []
        walk([element], depth: 10) { node in
            found.append(node.element)
            return true
        }
        return Array(found.dropFirst())
    }

    /// Every element of the Notification Center process's windows.
    static func windowsDescendants() -> [AXUIElement] {
        guard let pid = process else {
            return []
        }
        let application = AXUIElementCreateApplication(pid)
        let windows = (attribute(application, kAXWindowsAttribute) as? [AXUIElement]) ?? []
        return windows.flatMap { [$0] + descendants(of: $0) }
    }

    /// Whether `element` is a button labelled `label`.
    static func isButton(_ element: AXUIElement, _ label: String) -> Bool {
        text(element, kAXRoleAttribute) == "AXButton" && labels(element).contains { $0.caseInsensitiveCompare(label) == .orderedSame }
    }
}

/// The built-in display's visible area (without the menu bar and Dock) in the global top-left coordinates
/// Accessibility and the window list use.
func builtinArea() -> CGRect? { screenArea(builtin: true) }

/// A display’s usable bounds in global AX coordinates.
func screenArea(builtin: Bool) -> CGRect? {
    guard let primary = NSScreen.screens.first else {
        return nil
    }
    for screen in NSScreen.screens {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              (CGDisplayIsBuiltin(number.uint32Value) != 0) == builtin else {
            continue
        }
        let visible = screen.visibleFrame
        return CGRect(x: visible.minX, y: primary.frame.height - visible.maxY, width: visible.width, height: visible.height)
    }
    return nil
}

func point(_ element: AXUIElement, _ name: String) -> CGPoint {
    var result = CGPoint.zero
    if let value = attribute(element, name), CFGetTypeID(value) == AXValueGetTypeID() {
        _ = AXValueGetValue(value as! AXValue, .cgPoint, &result)
    }
    return result
}

func size(_ element: AXUIElement, _ name: String) -> CGSize {
    var result = CGSize.zero
    if let value = attribute(element, name), CFGetTypeID(value) == AXValueGetTypeID() {
        _ = AXValueGetValue(value as! AXValue, .cgSize, &result)
    }
    return result
}

func setPoint(_ element: AXUIElement, _ name: String, _ value: CGPoint) {
    var copy = value
    if let boxed = AXValueCreate(.cgPoint, &copy) {
        AXUIElementSetAttributeValue(element, name as CFString, boxed)
    }
}

func setSize(_ element: AXUIElement, _ name: String, _ value: CGSize) {
    var copy = value
    if let boxed = AXValueCreate(.cgSize, &copy) {
        AXUIElementSetAttributeValue(element, name as CFString, boxed)
    }
}

/// The frame of slot `slot` of `slots` for a window of `extent` in `area`: top-left corners on the diagonal from the
/// area's top-left to its bottom-right, `step` apart, the extent shrunk to leave room for every step. Window n is never
/// covered by a window of a higher slot above and left of that one's corner, nor by one of a lower slot right of or
/// below that one's far edges, so its top-right and bottom-left step-sized corners belong to it alone.
func slotFrame(_ slot: Int, of slots: Int, extent: CGSize, in area: CGRect) -> CGRect {
    let minimum = CGSize(width: 12, height: 8)
    let gaps = CGFloat(max(slots - 1, 1))
    let width = min(extent.width, area.width - gaps * minimum.width)
    let height = min(extent.height, area.height - gaps * minimum.height)
    let step = CGSize(width: (area.width - width) / gaps, height: (area.height - height) / gaps)
    return CGRect(x: (area.minX + CGFloat(slot) * step.width).rounded(.down),
                  y: (area.minY + CGFloat(slot) * step.height).rounded(.down), width: width, height: height)
}

func place(_ pid: pid_t, slot: Int, of slots: Int, raise: Bool) -> Never {
    guard let area = builtinArea() else {
        fail(4, "no built-in display")
    }
    let application = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(application, 5)
    let standard = ((attribute(application, kAXWindowsAttribute) as? [AXUIElement]) ?? [])
        .filter { text($0, kAXSubroleAttribute) == "AXStandardWindow" }
    guard !standard.isEmpty else {
        fail(2, "no standard windows")
    }
    var frames: [CGRect] = []
    for window in standard {
        if text(window, kAXMinimizedAttribute) == "1" {
            AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        let extent = size(window, kAXSizeAttribute)
        let target = slotFrame(slot, of: slots, extent: extent, in: area)
        if target.size != extent {
            setSize(window, kAXSizeAttribute, target.size)
        }
        if point(window, kAXPositionAttribute) != target.origin {
            setPoint(window, kAXPositionAttribute, target.origin)
        }
        if raise {
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        }
        frames.append(CGRect(origin: point(window, kAXPositionAttribute), size: size(window, kAXSizeAttribute)))
    }
    // The window list runs front to back: what another process shows in front of ours, and how much of ours is left.
    let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
    var above: [CGRect] = []
    var covering: [String] = []
    var shares: [Int] = []
    for entry in list {
        let owner = (entry[kCGWindowOwnerPID as String] as? Int).map(pid_t.init) ?? 0
        let bounds = (entry[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) } ?? .zero
        if owner == pid {
            if let mine = frames.first(where: { abs($0.minX - bounds.minX) < 2 && abs($0.minY - bounds.minY) < 2 }) {
                var shown = 0
                var total = 0
                for x in stride(from: mine.minX + 2, to: mine.maxX, by: 4) {
                    for y in stride(from: mine.minY + 2, to: mine.maxY, by: 4) {
                        total += 1
                        if !above.contains(where: { $0.contains(CGPoint(x: x, y: y)) }) { shown += 1 }
                    }
                }
                shares.append(total == 0 ? 0 : (shown * 100 + total - 1) / total)
            }
            continue
        }
        if (entry[kCGWindowAlpha as String] as? Double ?? 1) > 0, frames.contains(where: { $0.intersects(bounds) }) {
            above.append(bounds)
            covering.append("\(entry[kCGWindowOwnerName as String] as? String ?? "?") \(owner)")
        }
    }
    let share = shares.min() ?? 0
    print("visible \(share)%" + (covering.isEmpty ? "" : ", under " + covering.joined(separator: ", ")))
    exit(0)
}
