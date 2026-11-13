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
//   axdrive audit <pid> [depth]             the windows' elements as JSON lines for an accessibility audit: each
//                                           element once, with how its parent reaches it (`via`: children, rows or
//                                           navigation, the parent's AXChildren, AXRows or AXChildrenInNavigationOrder),
//                                           whether its AXParent names that parent, the parent's raw counts of each,
//                                           its frame, its AXTitleUIElement's text and which attributes are settable
//   axdrive press <pid> <query>             performs AXPress on the first element matching <query>
//   axdrive action <pid> <query> <action>   performs <action> on it
//   axdrive set <pid> <query> <text>        sets its AXValue
//   axdrive focus <pid> <query>             sets its AXFocused
//   axdrive select <pid> <query>            selects the row of the match (a row, or a cell inside one): sets the
//                                           AXSelectedRows of its table to it
//   axdrive menu <pid> <item>[/<item>...]   presses a menu bar item by its titles, such as "Fabric/Quit Fabric"; never
//                                           the Apple menu. No walk (tree, frames, audit, a query) enters the menu bar
//   axdrive dock <app>                      the Dock's item of the application bundle <app> as a JSON line: title, badge
//                                           (AXStatusLabel, empty when none) and whether it runs; exit 3 when the Dock
//                                           shows no item of it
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
//   axdrive find <pid> <query>              prints the tree's JSON line of the element <query> matches
//   axdrive --in-app <socket> <command> ... the in-app backend: a test copy of the bundle started with
//                                           FABRIC_SUITE_DRIVER=<socket> answers tree, find, press, action, set, focus,
//                                           select, menu, onscreen and windows itself, walking its own accessibility
//                                           tree, with the same output and exit statuses (onscreen and windows count
//                                           only its own windows). It works while the screen is locked, when macOS
//                                           gives an outside process no windows; what it sees can differ from what
//                                           VoiceOver gets, so only the outside backend's results are the record
//   axdrive quit-event <pid> [logout]       sends <pid> the quit Apple event (with loginwindow's log-out reason when
//                                           `logout` is given), only after macOS says no consent would be asked for
//                                           (AEDeterminePermissionToAutomateTarget without asking): prints `sent`, or
//                                           `would ask <status>` and exits 5 without sending anything
//
// A query is `key=value` pairs joined by `;`: role, subrole, label (contained, ignoring case, in the title,
// description, value, placeholder, help or identifier), exact (the whole title or description), id (AXIdentifier),
// path (a path the tree printed) and nth (the n-th match, from 1). AppKit answers a press or a selection whose control
// goes away while it acts (an invitation's Accept) with kAXErrorFailure although it acted; that answer is printed and
// is not a failure, since every row checks the outcome from an independent side. Exit status: 0 done, 2 no windows,
// 3 no match, 4 the action failed, 5 the app did not answer Accessibility in time (busy), 64 bad arguments.
import AppKit
import ApplicationServices
import Foundation

func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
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
    return AXUIElementCopyActionNames(element, &names) == .success ? ((names as? [String]) ?? []) : []
}

func labels(_ element: AXUIElement) -> [String] {
    [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXPlaceholderValueAttribute, kAXHelpAttribute, kAXIdentifierAttribute]
        .map { text(element, $0) }.filter { !$0.isEmpty }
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
    return AXUIElementIsAttributeSettable(element, name as CFString, &flag) == .success && flag.boolValue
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
struct Node {
    let element: AXUIElement
    let path: String
    let depth: Int
}

/// Whether a walk must leave `element` out: the menu bar, whose Apple menu lists the owner's recent files and
/// applications, and the application element, which a locked session hands out in place of every window. No walk from
/// a window reaches either otherwise, so nothing of the system's menus can land in a row's evidence.
func leftOut(_ element: AXUIElement) -> Bool {
    ["AXMenuBar", "AXApplication"].contains(text(element, kAXRoleAttribute))
}

func walk(_ windows: [AXUIElement], depth limit: Int, _ visit: (Node) -> Bool) {
    var stack: [Node] = windows.enumerated().reversed().map { Node(element: $0.element, path: "w\($0.offset)", depth: 0) }
    while let node = stack.popLast() {
        if leftOut(node.element) {
            continue
        }
        guard visit(node) else {
            return
        }
        guard node.depth < limit else {
            continue
        }
        let kids = children(node.element)
        for (index, kid) in kids.enumerated().reversed() {
            stack.append(Node(element: kid, path: node.path + "/\(index)", depth: node.depth + 1))
        }
    }
}

struct Query {
    var role: String?
    var subrole: String?
    var label: String?
    var exact: String?
    var identifier: String?
    var path: String?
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
            case "nth": nth = Int(parts[1]) ?? 1
            default: break
            }
        }
    }

    func matches(_ node: Node) -> Bool {
        let element = node.element
        if let path, node.path != path { return false }
        if let role, text(element, kAXRoleAttribute) != role { return false }
        if let subrole, text(element, kAXSubroleAttribute) != subrole { return false }
        if let identifier, text(element, kAXIdentifierAttribute) != identifier { return false }
        if let exact, text(element, kAXTitleAttribute) != exact, text(element, kAXDescriptionAttribute) != exact { return false }
        if let label, !labels(element).contains(where: { $0.localizedCaseInsensitiveContains(label) }) { return false }
        return true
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
    var entry: [String: Any] = [
        "path": node.path, "role": text(element, kAXRoleAttribute), "subrole": text(element, kAXSubroleAttribute),
        "title": text(element, kAXTitleAttribute), "description": text(element, kAXDescriptionAttribute),
        "value": text(element, kAXValueAttribute), "placeholder": text(element, kAXPlaceholderValueAttribute),
        "identifier": text(element, kAXIdentifierAttribute), "enabled": text(element, kAXEnabledAttribute) != "0",
        "focused": text(element, kAXFocusedAttribute) == "1", "actions": actions(element),
        "valueSettable": settable(element, kAXValueAttribute), "children": children(element).count,
    ]
    if let frame = frame(element) {
        entry["frame"] = frame
    }
    return entry
}

func fail(_ status: Int32, _ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(status)
}

func windows(of pid: pid_t) -> (AXUIElement, [AXUIElement]) {
    let application = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(application, 5)
    // A busy app can miss the messaging timeout (kAXErrorCannotComplete): ask again before calling it windowless, and
    // name the error rather than "no windows" when it never answers.
    var listed: CFTypeRef?
    var answer = AXError.cannotComplete
    for attempt in 0..<3 {
        answer = AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &listed)
        guard answer == .cannotComplete || answer == .notImplemented, attempt < 2 else { break }
        usleep(500_000)
    }
    if answer == .cannotComplete {
        fail(5, "the app did not answer Accessibility within the timeout three times (AXError \(answer.rawValue)); not a missing window")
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
        query.identifier == nil, query.nth == 1 {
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
    var seen = 0
    var hit: AXUIElement?
    walk(windows(of: pid).1, depth: 60) { node in
        guard query.matches(node) else {
            return true
        }
        seen += 1
        if seen == query.nth {
            hit = node.element
            return false
        }
        return true
    }
    guard let hit else {
        fail(3, "no element matches \(source)")
    }
    return hit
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
    FileHandle.standardOutput.write(Data((answer["out"] as? String ?? "").utf8))
    FileHandle.standardError.write(Data((answer["err"] as? String ?? "").utf8))
    exit(Int32(status))
}

let given = Array(CommandLine.arguments.dropFirst())
if given.first == "--in-app" {
    guard given.count >= 3 else {
        fail(64, "usage: axdrive --in-app <socket> <command> ...")
    }
    inApp(socket: given[1], Array(given.dropFirst(2)))
}
let arguments = given
guard let command = arguments.first else {
    fail(64, "usage: axdrive trusted|launch|tree|press|action|set|focus|select|menu ...")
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
case "tree":
    guard arguments.count >= 2, let pid = pid_t(arguments[1]) else {
        fail(64, "usage: axdrive tree <pid> [depth]")
    }
    let limit = arguments.count > 2 ? Int(arguments[2]) ?? 60 : 60
    walk(windows(of: pid).1, depth: limit) { node in
        print(json(entry(of: node)))
        return true
    }
case "audit":
    guard arguments.count >= 2, let pid = pid_t(arguments[1]) else {
        fail(64, "usage: axdrive audit <pid> [depth]")
    }
    audit(pid, depth: arguments.count > 2 ? Int(arguments[2]) ?? 60 : 60)
case "press", "action", "set", "focus", "select":
    guard arguments.count >= 3, let pid = pid_t(arguments[1]) else {
        fail(64, "usage: axdrive \(command) <pid> <query> ...")
    }
    let element = find(pid, arguments[2])
    switch command {
    case "press":
        report(AXUIElementPerformAction(element, kAXPressAction as CFString), "press")
    case "action":
        guard arguments.count >= 4 else { fail(64, "usage: axdrive action <pid> <query> <action>") }
        report(AXUIElementPerformAction(element, arguments[3] as CFString), arguments[3])
    case "set":
        guard arguments.count >= 4 else { fail(64, "usage: axdrive set <pid> <query> <text>") }
        report(AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, arguments[3] as CFString), "set")
    case "focus":
        report(AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue), "focus")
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
        report(AXUIElementSetAttributeValue(table, kAXSelectedRowsAttribute as CFString, [row] as CFArray), "select")
    }
case "find":
    guard arguments.count >= 3, let pid = pid_t(arguments[1]) else {
        fail(64, "usage: axdrive find <pid> <query>")
    }
    let query = Query(arguments[2])
    var seen = 0
    var hit: Node?
    walk(windows(of: pid).1, depth: 60) { node in
        guard query.matches(node) else { return true }
        seen += 1
        if seen == query.nth { hit = node; return false }
        return true
    }
    guard let hit else {
        fail(3, "no element matches \(arguments[2])")
    }
    print(json(entry(of: hit)))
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
    guard var current = attribute(application, kAXMenuBarAttribute).map({ $0 as! AXUIElement }) else {
        fail(3, "no menu bar")
    }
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
case "frontmost":
    print(NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0)
case "raise":
    guard arguments.count >= 2, let pid = pid_t(arguments[1]) else {
        fail(64, "usage: axdrive raise <pid>")
    }
    let application = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(application, 5)
    let front = AXUIElementSetAttributeValue(application, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    if let window = (attribute(application, kAXWindowsAttribute) as? [AXUIElement])?.first(where: { text($0, kAXSubroleAttribute) == "AXStandardWindow" }) {
        _ = AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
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
        fail(64, "usage: axdrive banner <text> press|reply <reply>")
    }
    guard let banner = banners.last(where: { $0.texts.contains { $0.localizedCaseInsensitiveContains(arguments[1]) } }) else {
        fail(3, "no banner shows \(arguments[1]); shown: \(banners.map(\.texts))")
    }
    switch arguments[2] {
    case "press":
        report(AXUIElementPerformAction(banner.element, kAXPressAction as CFString), "press")
    case "reply":
        guard arguments.count >= 4 else { fail(64, "usage: axdrive banner <text> reply <reply>") }
        Banners.reply(arguments[3], on: banner)
    default:
        fail(64, "unknown banner action \(arguments[2])")
    }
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
    guard let identifier = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier else {
        fail(3, "no application with pid \(pid)")
    }
    // Consent is kept per bundle identifier, so the check names the identifier; the event goes to the pid.
    let consent = NSAppleEventDescriptor(bundleIdentifier: identifier)
    let permission = AEDeterminePermissionToAutomateTarget(consent.aeDesc, AEEventClass(kCoreEventClass), AEEventID(kAEQuitApplication), false)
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
        _ = try event.sendEvent(options: [.noReply], timeout: 5)
        print("sent")
    } catch {
        fail(4, "the quit event was not sent: \(error)")
    }
default:
    fail(64, "unknown command \(command)")
}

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
func builtinArea() -> CGRect? {
    guard let primary = NSScreen.screens.first else {
        return nil
    }
    for screen in NSScreen.screens {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              CGDisplayIsBuiltin(number.uint32Value) != 0 else {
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
