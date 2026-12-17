package import AppKit
internal import FabricCore
internal import Foundation

/// The acceptance driver's commands as the app answers them itself (`axdrive --in-app <socket> <command> <pid> ...`):
/// the same commands, arguments, output lines and exit statuses as `scripts/acceptance/axdrive.swift` gives from
/// outside, computed by walking the app's own accessibility tree on the main thread (`AccessibilityElement`).
///
/// | Command | Answer |
/// |---------|--------|
/// | `tree <pid> [depth]` | one JSON line per element of the windows: path, role, subrole, title, description, value, placeholder, identifier, enabled, focused, actions, valueSettable, children |
/// | `find <pid> <query>` | the JSON line of the element the query matches |
/// | `press <pid> <query>`, `action <pid> <query> <action>` | performs the action, after the answer, so an action that opens a modal loop never holds the answer |
/// | `set <pid> <query> <text>`, `focus <pid> <query>`, `select <pid> <query>` | sets the value, the focus, the selected row; on a scroll area or its scroll bar, a fraction from 0 to 1 scrolls it there |
/// | `menu <pid> <item>[/<item>...]` | presses a menu bar item by its titles, after the answer |
/// | `popup-items <pid> <query>` | the items of the menu the element carries (`MenuCapture`), one JSON line each: path, title, enabled, state, separator, submenu, hidden, alternate; validated by the app, never shown |
/// | `popup-pick <pid> <query> <item>[/<item>...]` | performs that item of the menu the element opens, after the answer; refuses a disabled item |
/// | `press-pick <pid> <query> <item>[/<item>...]` | in-app only: for a control that builds its menu when pressed (`MenuBuiltAtPress`): waits for the menu the press builds, then presses the element after the answer; the app's pop-up call hands that menu over before it shows, and the item, found by its titles in the menu as the app validated it, is performed as a person's pick is; the menu never shows |
/// | `pressed-menu <pid>` | in-app only: what the last `press-pick` led to: one JSON line (control, item, the menu's titles) once the item was performed; status 3 while no menu came yet; 4 when the item was missing or disabled, no menu came within 5 s, or a menu began tracking past the catch |
/// | `watch-menu <pid> <item> <control>` | in-app only: prepares the same menu capture before a real click on a view without an accessibility press, such as a drawn link. Read the result with `pressed-menu`. |
/// | `keys <pid> <query> <key>...` | in-app only: the element's view (the text view it is, the control whose cell it is) takes its window's keyboard, then each key is pressed in order, handed to that window in process (`SuiteKeys`), never posted to the session: `text:<characters>` types each character; `[shift+][cmd+][opt+][ctrl+]<key>` presses one key (return, tab, backspace, escape, space, left, right, up, down, home, end, pageup, pagedown, or one character), a key with Command as a key equivalent (the window's views, then the copy's own menu bar item, no menu shown); one line per key with what took it, then the first responder; 4 at the first key equivalent nothing takes, 64 on a key it cannot read |
/// | `row-input <pid> <query> <inspect\|cursor\|swipe\|click> [distance or title]` | in-app only: a conversation row’s cursor, window-local title and action frames, or the wheel phases or native button release that change them. No input is posted and the window stays in the background. |
/// | `first-click <pid> <query> [x,y]` | in-app only: what a first click there meets, for a point in the element (its middle, or x,y from its top left): a summary line (the window, whether it is key, whether the app is active, the view the window's own hit test finds, whether that view takes a first click, so whether AppKit delivers a mouse-down to it in a window that is not key), then one line per view from it up through its superviews to the first row or control (class, whether it takes the first click, frame in the window) |
/// | `marks <pid> <query>` | in-app only: the text of every text field among the element's view and its descendants, one JSON line each with its runs drawn with a background colour (a search result's marks): start, length and text (`SuiteDrawnState.marks`) |
/// | `drawn <pid> <query>` | in-app only: what the element's view draws, read from its layers, never from pixels (`SuiteDrawnState`): one JSON line with the view's class, bounds, whether it is hidden, its layer's background colour (sRGB components, or null), its image's size, each direct sublayer's class, frame, whether it is hidden, its background colour and, for a shape layer, its fill and stroke colours and its path's bounding box, and each descendant view's class, screen frame from the top left, whether it is hidden, and its layer's background and border |
/// | `drop <pid> <query> <x,y\|middle> <file>...` | in-app only: a drop of the files (absolute paths of regular files) at a point of the element (its middle, or x,y from its top left), handed to the view AppKit would hand a drag from Finder there, through the same dragging-destination calls with a stand-in dragging info on a pasteboard of the drop's own (`SuiteDrop`): one JSON line with the window, the destination and each call's answer; no drag session, never the general or the drag pasteboard |
/// | `rows <pid>` | in-app only: every row the windows draw now that a view stands for (`SuiteRows`, the timeline's messages): one JSON line each with its row view's identity and configure count, label, cell kind, whether it draws text, its frame in its window, whether its list shows it, and the lines and marks it draws with their frames in the window; then one line per table with how many of its loaded row views are off their rows' rectangles and by how much at most (no "label" key) |
/// | `body-ink <pid> <event ID>` | in-app only: the mean sRGB ink of an event's text view drawn to a bitmap, as a JSON array of channels; status 3 before the view draws text |
/// | `look <pid> <query>` | in-app only: how the element's view looks now, from a render of its layers in the app (`SuitePictures.look`): one JSON line with its size, a digest of the render and its mean colour, so a row can tell that a hover changed a control's look; never a picture of the screen |
/// | `pictures <pid>` | in-app only: every person's or conversation's picture the windows draw now (`SuitePictures`): one JSON line each with whose it is (owner), whether it is a photo, a generated picture or a monogram, its frame in its window, the list it is in and its nearest labelled place, and its colour at one point, from a render of its own layers in the app, never from the screen |
/// | `rows-record <pid> start [pictures\|surfaces]\|stop` | in-app only: reads those rows at every tick of a 60 Hz timer from `start`, and with `pictures` the windows' pictures too (as `pictures` reads them, without their colour), with `surfaces` the drawn surfaces (`SuiteSurfaces`: rail tiles, the list pane's background, the list's header, with the animations on their layers); `stop` answers one JSON line per tick (number, seconds since the start, rows, the tables' placements with each list's frame and its frame as Core Animation draws it that tick, the layers carrying an animation, the search suggestions panels' rows, pictures or surfaces when asked) and stops; a recording ends by itself after a minute |
/// | `picture <pid> <name>` | in-app only: the first normal-level window's own drawing, frame view and all, drawn with `cacheDisplay(in:to:)` and written beside the socket as `<name>.bmp`, a 32-bit top-down BMP in sRGB (`SuitePicture`): one JSON line with its path, size in pixels, the window's frame in points, backing scale, appearance and layout direction; never the screen, so the window need not be in front or on a display |
/// | `onscreen <pid>` | how many of the app's windows show at the normal level |
/// | `windows` | the app's own windows as JSON lines (owner pid and name, layer, bounds, titles); other processes' windows are the outside backend's |
/// | `log-marker <pid> <text>` | in-app only: logs `text` once at debug level as a private value under the platform category, the marker a leak check of the real-app rows reads back before it trusts a log read that found no secret (`scripts/acceptance/kit.py`, `LeakScan`) |
/// | `quit-event <pid> [logout]` | in-app only: the copy sends its own process the quit Apple event (with loginwindow's log-out reason for `logout`), the event `tell application … to quit`, the Dock's Quit and a log out send, after the answer (`SuiteQuitEvent`); the sender is the app itself, so no Automation consent is involved, and the event is sent with `kAEDoNotPromptForUserConsent`, so it can never prompt |
/// | `pointer <pid> <query\|off> [x,y]` | in-app only: a stand-in pointer moves to a point of the element (its middle, or x,y from its top left) and the window's tracking areas are entered, exited and moved over as the window server would (`SuitePointer`); the window's and `NSEvent`'s pointer location read the stand-in; `off` exits every area; the real pointer never moves |
/// | `inventory <pid>` | in-app only: the first normal-level window drawn once while its string drawing is recorded (`SuiteInventory`): one JSON line per drawn text (text, frame in window points from the top left, each run's font, size, weight and colour) and per shown view (class, frame, layer background, corner radius, border, role, label, a text field's font and colour) |
/// | `key-look <pid> on\|off` | in-app only: the first normal-level window reads as the key and main window of an active app, and the notifications that announce it are posted, so views draw their active look; nothing is activated and the keyboard focus stays where it is (`SuitePointer.keyLook`) |
/// | `attention <pid> [attended\|idle]` | in-app only: switches the stand-in of a copy started with `FABRIC_SUITE_ATTENTION` to the value and prints what it does now (`SuiteAttention`); refuses (64) in a copy started without it |
///
/// Exit statuses: 0 done, 2 no windows, 3 no match, 4 the action failed, 6 the element to press is not enabled (a press on
/// it would act on nothing), 64 bad arguments or another process's pid.
@MainActor
package enum SuiteDriverCommands {
    /// The answer to one request.
    package struct Answer: Equatable, Sendable {
        /// The process exit status the driver ends with.
        package let status: Int32
        /// What it prints on standard output.
        package let out: String
        /// What it prints on standard error.
        package let err: String

        /// An answer that prints `out` and succeeds.
        static func done(_ out: String) -> Answer { Answer(status: 0, out: out, err: "") }

        /// An answer that fails with `status` and the message `err`.
        static func failed(_ status: Int32, _ err: String) -> Answer { Answer(status: status, out: "", err: err + "\n") }
    }

    /// An answer and the action that follows it once the answer is on its way.
    package struct Outcome {
        package let answer: Answer
        /// The action to perform after answering, if any.
        package let then: (@MainActor () -> Void)?
    }

    /// The deepest walk.
    static let defaultDepth = 60

    /// Answers `argv` (the driver's arguments after `--in-app <socket>`) for the process `pid`, over the application
    /// `app` gives, which it asks for only once the request names this process, and the process's attention reading
    /// `attention`; `pictures` is the folder a `picture` is written to (the socket's, strictly inside the data root),
    /// none where no picture may be written.
    package static func answer(
        _ argv: [String], pid: pid_t, attention: AttentionReading = .observed, pictures: URL? = nil, application app: () -> NSApplication
    ) -> Outcome {
        guard let command = argv.first else {
            return Outcome(answer: .failed(64, "usage: axdrive --in-app <socket> tree|find|press|action|set|focus|select|menu|onscreen|resize|windows ..."), then: nil)
        }
        if command == "windows" {
            return Outcome(answer: windows(of: app(), pid: pid), then: nil)
        }
        guard argv.count >= 2, let asked = pid_t(argv[1]) else {
            return Outcome(answer: .failed(64, "usage: axdrive \(command) <pid> ..."), then: nil)
        }
        guard asked == pid else {
            return Outcome(answer: .failed(64, "this socket answers for pid \(pid), not \(asked)"), then: nil)
        }
        let rest = Array(argv.dropFirst(2))
        let application = app()
        switch command {
        case "tree":
            let depth = rest.first.flatMap { Int($0) } ?? defaultDepth
            return Outcome(answer: tree(of: application, depth: depth), then: nil)
        case "find":
            guard let query = rest.first else { return usage(command) }
            return Outcome(answer: find(Query(query), in: application).map { .done(json(entry(of: $0)) + "\n") } ?? noMatch(query, application), then: nil)
        case "press", "action", "set", "focus", "select":
            guard let query = rest.first else { return usage(command) }
            return operate(command, query: query, arguments: Array(rest.dropFirst()), application: application)
        case "menu":
            guard let path = rest.first else { return usage(command) }
            return menu(path, application: application)
        case "popup-items", "popup-pick":
            guard let query = rest.first else { return usage(command) }
            return popup(command, query: query, arguments: Array(rest.dropFirst()), application: application)
        case "press-pick":
            guard rest.count >= 2 else { return usage(command) }
            return pressPick(query: rest[0], item: rest[1], application: application)
        case "pressed-menu":
            return Outcome(answer: pressedMenu(), then: nil)
        case "watch-menu":
            guard (rest.count == 2 || (rest.count == 3 && rest[2] == "picture")), !rest[0].isEmpty else { return usage(command) }
            MenuBuiltAtPress.captureItemDrawing = nil
            if rest.count == 3, let folder = pictures {
                MenuBuiltAtPress.captureItemDrawing = { menu in _ = SuiteMenuPicture.save(menu, into: folder) }
            }
            MenuBuiltAtPress.arm(titles: [rest[0]], control: rest[1])
            return Outcome(answer: .done("watch-menu: ready\n"), then: nil)
        case "drawn":
            guard let query = rest.first else { return usage(command) }
            guard let node = find(Query(query), in: application) else {
                return Outcome(answer: noMatch(query, application), then: nil)
            }
            guard let line = SuiteDrawnState.read(node.element.object, in: application.windows) else {
                return Outcome(answer: .failed(3, "the element \(query) matches is drawn by no view"), then: nil)
            }
            return Outcome(answer: .done(json(line) + "\n"), then: nil)
        case "keys":
            guard rest.count >= 2 else { return usage(command) }
            if rest[0] == "file-panel", rest[1] == "escape" {
                let panels = application.windows.compactMap { ($0 as? NSSavePanel) ?? ($0.attachedSheet as? NSSavePanel) }
                guard let panel = panels.first(where: { $0.isVisible }), let key = SuiteKeys.keys("escape")?.first,
                      let event = SuiteKeys.event(key, in: panel) else { return Outcome(answer: noMatch(rest[0], application), then: nil) }
                if !panel.performKeyEquivalent(with: event) {
                    panel.cancelOperation(nil)
                }
                return Outcome(answer: .done("cancelled by Escape\n"), then: nil)
            }
            let fromControl = rest[0].hasPrefix("window-of:")
            if rest[1] == "focus-state" || fromControl {
                let query = fromControl ? String(rest[0].dropFirst("window-of:".count)) : rest[0]
                guard let node = find(Query(query), in: application),
                      let window = (node.element.object as? NSWindow) ?? keyboardTarget(node.element.object, in: application.windows)?.window,
                      let view = window.firstResponder as? NSView else { return Outcome(answer: noMatch(query, application), then: nil) }
                if rest[1] != "focus-state" { return Outcome(answer: SuiteKeys.press(Array(rest.dropFirst()), into: view, in: window), then: nil) }
                return Outcome(answer: .done(json(["type": String(describing: type(of: view)), "id": view.accessibilityIdentifier(),
                                                  "label": view.accessibilityLabel() ?? view.toolTip ?? ""]) + "\n"), then: nil)
            }
            if rest[0].hasPrefix("view-id=") {
                // AppKit synthesizes accessibility children for table cells in the outside AX tree.
                let id = String(rest[0].dropFirst("view-id=".count))
                for window in application.windows {
                    let roots = inputRoots(of: window)
                    for root in roots {
                        let views = SuiteDrawnState.descendants(of: root, depth: defaultDepth, limit: .max)
                        if let target = views.first(where: { !$0.isHiddenOrHasHiddenAncestor && $0.accessibilityIdentifier() == id }) {
                            return Outcome(answer: SuiteKeys.press(Array(rest.dropFirst()), into: target, in: window), then: nil)
                        }
                    }
                }
                return Outcome(answer: noMatch(rest[0], application), then: nil)
            }
            guard let node = find(Query(rest[0]), in: application) else {
                return Outcome(answer: noMatch(rest[0], application), then: nil)
            }
            let object = node.element.object
            if let window = object as? NSWindow, let view = window.firstResponder as? NSView {
                return Outcome(answer: SuiteKeys.press(Array(rest.dropFirst()), into: view, in: window), then: nil)
            }
            guard let target = keyboardTarget(node.element.object, in: application.windows) else {
                return Outcome(answer: .failed(3, "the element \(rest[0]) matches is drawn by no view"), then: nil)
            }
            return Outcome(answer: SuiteKeys.press(Array(rest.dropFirst()), into: target.view, in: target.window), then: nil)
        case "test-appearance":
            guard let value = rest.first, ["light", "dark"].contains(value) else { return usage(command) }
            application.appearance = NSAppearance(named: value == "dark" ? .darkAqua : .aqua)
            return Outcome(answer: .done(value + "\n"), then: nil)
        case "text-input":
            guard let query = rest.first, let node = find(Query(query), in: application),
                  let target = keyboardTarget(node.element.object, in: application.windows),
                  let editor = target.view as? NSTextView ?? (target.view as? NSControl)?.currentEditor() as? NSTextView else { return usage(command) }
            return Outcome(answer: SuiteTextInput.perform(rest.dropFirst(), on: editor, in: target.window), then: nil)
        case "list-drag":
            guard rest.count == 3, let row = Int(rest[2]), let node = find(Query(rest[0]), in: application),
                  let list = keyboardTarget(node.element.object, in: application.windows)?.view as? any SuiteListDragging,
                  let result = list.suiteDrag(phase: rest[1], row: row) else { return usage(command) }
            return Outcome(answer: .done(result + "\n"), then: nil)
        case "row-input":
            return rowInput(rest, application: application)
        case "first-click":
            guard let query = rest.first else { return usage(command) }
            return Outcome(answer: firstClick(query: query, arguments: Array(rest.dropFirst()), application: application), then: nil)
        case "marks":
            guard let query = rest.first else { return usage(command) }
            guard let node = find(Query(query), in: application) else {
                return Outcome(answer: noMatch(query, application), then: nil)
            }
            guard let fields = SuiteDrawnState.marks(node.element.object, in: application.windows) else {
                return Outcome(answer: .failed(3, "the element \(query) matches is drawn by no view"), then: nil)
            }
            return Outcome(answer: .done(fields.map { json($0) + "\n" }.joined()), then: nil)
        case "drop":
            guard let query = rest.first else { return usage(command) }
            return Outcome(answer: drop(query: query, arguments: Array(rest.dropFirst()), application: application), then: nil)
        case "rows":
            /// The app's windows.
            let windows = application.windows
            /// The rows' lines, then one placement line a table.
            let lines = SuiteRows.rows(in: windows) + SuiteRows.placements(in: windows)
            return Outcome(answer: .done(lines.map(SuiteRows.line).map { $0 + "\n" }.joined()), then: nil)
        case "body-selection":
            guard let event = rest.first, let body = SuiteRows.bodyView(of: event, in: application.windows) as? any SuiteSelectableBody,
                  let board = SuiteTextInput.pasteboard else { return usage(command) }
            if rest.count == 3 {
                guard let start = Int(rest[1]), let length = Int(rest[2]), start >= 0, length >= 0, length <= Int.max - start,
                      body.suiteSelect(NSRange(location: start, length: length)) else { return usage(command) }
            } else if rest.count != 1 {
                return usage(command)
            }
            board.clearContents()
            guard body.writeSelection(to: board, types: [.string]), let text = board.string(forType: .string) else {
                return Outcome(answer: .failed(3, "the message has no copyable selection"), then: nil)
            }
            return Outcome(answer: .done(json(["text": text]) + "\n"), then: nil)
        case "body-ink":
            guard let event = rest.first else { return usage(command) }
            guard let view = SuiteRows.bodyView(of: event, in: application.windows), let ink = SuitePictures.ink(of: view) else {
                return Outcome(answer: .failed(3, "no message body draws ink for event \(event)"), then: nil)
            }
            return Outcome(answer: .done(json(ink) + "\n"), then: nil)
        case "look":
            guard let query = rest.first else { return usage(command) }
            guard let node = find(Query(query), in: application) else {
                return Outcome(answer: noMatch(query, application), then: nil)
            }
            guard let view = (node.element.object as? NSView) ?? SuiteDrawnState.control(holding: node.element.object, in: application.windows),
                let look = SuitePictures.look(of: view)
            else {
                return Outcome(answer: .failed(3, "the element \(query) matches is drawn by no view with a layer"), then: nil)
            }
            return Outcome(answer: .done(SuiteRows.line(look) + "\n"), then: nil)
        case "pictures":
            /// Every picture the windows draw now, one line each.
            let lines = SuitePictures.pictures(in: application.windows)
            return Outcome(answer: .done(lines.map(SuiteRows.line).map { $0 + "\n" }.joined()), then: nil)
        case "rows-record":
            return Outcome(answer: SuiteRows.record(rest.first, rest.dropFirst().first) { NSApplication.shared.windows }, then: nil)
        case "picture":
            guard let folder = pictures else {
                return Outcome(answer: .failed(64, "this socket writes no pictures"), then: nil)
            }
            let options = rest.dropFirst()
            var target: NSWindow?
            if let query = options.first(where: { $0 != "stack" }) {
                guard let node = find(Query(query), in: application) else {
                    return Outcome(answer: noMatch(query, application), then: nil)
                }
                let object = node.element.object
                guard let window = (object as? NSWindow) ?? keyboardTarget(object, in: application.windows)?.window else {
                    return Outcome(answer: .failed(3, "the element \(query) matches is drawn in no window"), then: nil)
                }
                target = window
            }
            return Outcome(answer: SuitePicture.write(named: rest.first, of: application, into: folder,
                                                      includingSheets: options.contains("stack"), target: target), then: nil)
        case "clicks":
            // The presses and releases this copy received (`SuiteClicks`), for the driver to know its click arrived.
            return Outcome(answer: .done(SuiteClicks.counts.line), then: nil)
        case "resize":
            guard rest.count == 2, let width = Int(rest[0]), let height = Int(rest[1]),
                  width >= 100, height >= 100 else { return usage(command) }
            guard let window = windows(of: application).compactMap({ $0.object as? NSWindow }).first(where: {
                $0.level == .normal && $0.styleMask.contains(.resizable) && !$0.isSheet
            }), let screen = window.screen else {
                return Outcome(answer: .failed(2, "no resizable window"), then: nil)
            }
            let area = screen.visibleFrame
            let w = min(CGFloat(width), area.width)
            let h = min(CGFloat(height), area.height)
            let x = min(max(area.minX, window.frame.minX), area.maxX - w)
            let y = min(max(area.minY, window.frame.maxY - h), area.maxY - h)
            window.setFrame(NSRect(x: x, y: y, width: w, height: h), display: true)
            let size = window.frame.size
            return Outcome(answer: .done("resize: \(Int(size.width)) by \(Int(size.height))\n"), then: nil)
        case "onscreen":
            let count = windowList(of: application).filter { $0.isVisible && $0.level == .normal }.count
            return Outcome(answer: .done("\(count)\n"), then: nil)
        case "attention":
            return Outcome(answer: switchAttention(of: attention, to: rest.first), then: nil)
        case "pointer":
            guard let query = rest.first else { return usage(command) }
            return Outcome(answer: hover(query: query, arguments: Array(rest.dropFirst()), application: application), then: nil)
        case "inventory":
            return Outcome(answer: SuiteInventory.take(of: application), then: nil)
        case "key-look":
            guard rest.count == 1, ["on", "off"].contains(rest[0]) else { return usage(command) }
            if rest[0] == "off" {
                SuitePointer.keyLook(nil)
                return Outcome(answer: .done("off\n"), then: nil)
            }
            guard let window = windowList(of: application).first(where: { $0.isVisible && $0.level == .normal }) else {
                return Outcome(answer: .failed(2, "no window shows at the normal level"), then: nil)
            }
            SuitePointer.keyLook(window)
            return Outcome(answer: .done("on \(window.windowNumber)\n"), then: nil)
        case "log-marker":
            guard let text = rest.first, !text.isEmpty else { return usage(command) }
            Log.platform.debug("suite driver log marker \(text, privacy: .private)")
            return Outcome(answer: .done("logged\n"), then: nil)
        case "quit-event":
            guard let reason = SuiteQuitEvent.Reason(rest) else {
                return Outcome(answer: .failed(64, "usage: axdrive quit-event <pid> [logout]"), then: nil)
            }
            let event = SuiteQuitEvent(pid: pid, reason: reason)
            return Outcome(answer: .done("sending \(reason.rawValue)\n"), then: { event.send() })
        default:
            return Outcome(answer: .failed(64, "unknown command \(command)"), then: nil)
        }
    }

    /// Switches the stand-in to `value` (when given) and answers its value; a copy started without a stand-in, or an
    /// unknown value, is refused.
    static func switchAttention(of attention: AttentionReading, to value: String?) -> Answer {
        guard case .standIn(let standIn) = attention else {
            return .failed(64, "this copy was started without \(SuiteAttendance.variable): its attention is the Mac's own")
        }
        if let value {
            guard let attendance = SuiteAttendance(rawValue: value) else {
                return .failed(64, "usage: axdrive attention <pid> [\(SuiteAttendance.allCases.map(\.rawValue).joined(separator: "|"))]")
            }
            standIn.set(attendance)
        }
        return .done(standIn.attendance.rawValue + "\n")
    }

    // MARK: The assistive client

    /// Whether this process was told an assistive client reads it.
    package static var announced = false

    /// The commands that read or act on the accessibility tree, the only ones that tell the application a client reads
    /// it: `attention` and `onscreen` read nothing of the tree.
    nonisolated package static let treeCommands: Set<String> = [
        "tree", "find", "press", "action", "set", "focus", "select", "menu", "popup-items", "popup-pick", "press-pick", "first-click", "drop",
        "drawn", "marks",
    ]

    /// The most main-queue turns the request that announces the client waits for SwiftUI's tree.
    static let treeTurns = 200

    /// Tells `application` once that an assistive client reads it, as VoiceOver does when it starts reading an app:
    /// it sets the application's `AXEnhancedUserInterface`. SwiftUI builds the accessibility tree of its hosted
    /// content only once it knows a client is there (an outside client's first request tells it; a request from
    /// inside the process does not), so without this the walk finds a hosted control without the label and the place
    /// SwiftUI gives it, or none of the hosted content at all. It changes how the app behaves (as under VoiceOver), so
    /// only the first request for the tree sends it (`prepare`), never the listener on its own. The windows' content is
    /// laid out again so the tree is built as soon as SwiftUI can.
    package static func announceClient(to application: NSApplication) {
        guard !announced else {
            return
        }
        announced = true
        AssistiveClient.announce()
        for window in application.windows {
            window.contentView?.layoutSubtreeIfNeeded()
        }
    }

    /// Runs `then` once the application's tree can be read: at once when a client was already announced; otherwise it
    /// announces one and waits main-queue turns, at most `treeTurns`, until every SwiftUI hosting view of its windows
    /// lists a child (`hostedTreesBuilt`), passing how many turns it waited.
    package static func prepare(_ application: NSApplication, then: @escaping @MainActor (Int) -> Void) {
        guard !announced else {
            then(0)
            return
        }
        announceClient(to: application)
        waitForTrees(application, turn: 0, then: then)
    }

    /// One turn of `prepare`'s wait.
    private static func waitForTrees(_ application: NSApplication, turn: Int, then: @escaping @MainActor (Int) -> Void) {
        if hostedTreesBuilt(in: application) || turn >= treeTurns {
            if turn >= treeTurns {
                Log.platform.error("SwiftUI's accessibility tree was not built within \(turn, privacy: .public) turns; the driver answers anyway")
            } else {
                Log.platform.notice("SwiftUI's accessibility tree was built \(turn, privacy: .public) turns after the client was announced")
            }
            then(turn)
            return
        }
        DispatchQueue.main.async {
            MainActor.assumeIsolated { waitForTrees(application, turn: turn + 1, then: then) }
        }
    }

    /// Whether SwiftUI has built the accessibility tree of every hosting view in `application`'s windows: a hosting view
    /// answers `accessibilityChildren` with nothing until SwiftUI built its tree, and with its content's elements after.
    package static func hostedTreesBuilt(in application: NSApplication) -> Bool {
        application.windows.allSatisfy { window in
            guard let content = window.contentView else {
                return true
            }
            return hostingViews(in: content).allSatisfy { view in
                !(AccessibilityElement(view)?.declaredChildren.isEmpty ?? true)
            }
        }
    }

    /// The SwiftUI hosting views below `view`, itself included.
    static func hostingViews(in view: NSView) -> [NSView] {
        let own = view.className.contains("NSHostingView") ? [view] : []
        return own + view.subviews.flatMap { hostingViews(in: $0) }
    }

    // MARK: Walking

    /// One element and its path from the application: `w<window>/<child>/<child>...`.
    package struct Node {
        package let element: AccessibilityElement
        package let path: String
        /// Its depth below its window.
        package let depth: Int
    }

    /// The application's windows as a client gets them: its accessibility windows, then its other children but the
    /// menu bar (an alert or sheet it lists only among its children); when it reports none (as AppKit does for some
    /// states), its visible windows, front to back.
    package static func windows(of application: NSApplication) -> [AccessibilityElement] {
        guard let app = AccessibilityElement(application) else {
            return []
        }
        var found = AccessibilityElement.elements(app.attribute("AXWindows"))
        for child in AccessibilityElement.elements(app.attribute("AXChildren")) where child.role != "AXMenuBar" {
            if !found.contains(where: { $0.same(as: child) }) {
                found.append(child)
            }
        }
        if found.isEmpty {
            found = application.orderedWindows.filter(\.isVisible).compactMap { AccessibilityElement($0) }
        }
        return found
    }

    /// Visits the elements below `windows` depth first, in order, down to `limit`, until `visit` returns false.
    package static func walk(_ windows: [AccessibilityElement], depth limit: Int, _ visit: (Node) -> Bool) {
        var stack = windows.enumerated().reversed().map { Node(element: $0.element, path: "w\($0.offset)", depth: 0) }
        while let node = stack.popLast() {
            guard visit(node) else {
                return
            }
            guard node.depth < limit else {
                continue
            }
            for (index, kid) in node.element.children.enumerated().reversed() {
                stack.append(Node(element: kid, path: node.path + "/\(index)", depth: node.depth + 1))
            }
        }
    }

    /// The tree's JSON line of `node`.
    package static func entry(of node: Node) -> [String: Any] {
        let element = node.element
        var entry: [String: Any] = ["path": node.path, "role": element.role, "subrole": element.subrole, "title": element.title]
        entry["description"] = element.label
        entry["value"] = element.value
        entry["placeholder"] = element.placeholder
        entry["identifier"] = element.identifier
        entry["enabled"] = element.enabled
        entry["focused"] = element.focused
        if element.role == "AXCell", element.selected {
            entry["selected"] = true
        }
        entry["actions"] = element.actions
        entry["valueSettable"] = element.valueSettable
        entry["children"] = element.children.count
        if let frame = frame(of: element) {
            entry["frame"] = frame
        }
        return entry
    }

    /// The element's frame as a client reads it (`AXPosition` and `AXSize`): x, y from the top left of the primary
    /// display, width, height; nil for an element without one.
    static func frame(of element: AccessibilityElement) -> [Double]? {
        guard let frame = element.frame, !frame.isEmpty || frame.origin != .zero else {
            return nil
        }
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        return [Double(frame.minX), Double(top - frame.maxY), Double(frame.width), Double(frame.height)]
    }

    static func tree(of application: NSApplication, depth: Int) -> Answer {
        let windows = windows(of: application)
        guard !windows.isEmpty else {
            return .failed(2, "no windows")
        }
        var lines = ""
        walk(windows, depth: depth) { node in
            lines += json(entry(of: node)) + "\n"
            return true
        }
        return .done(lines)
    }

    // MARK: Queries

    /// A query of the driver: `key=value` pairs joined by `;` (role, subrole, label, exact, id, path, nth).
    package struct Query {
        /// The role, exactly.
        var role: String?
        /// The subrole, exactly.
        var subrole: String?
        /// Text contained, ignoring case, in the title, description, value, placeholder, help or identifier.
        var label: String?
        /// The whole title or description.
        var exact: String?
        /// The identifier, exactly.
        var identifier: String?
        /// A path the tree printed.
        var path: String?
        /// The n-th match, from 1.
        var nth = 1

        /// The query `source` spells.
        package init(_ source: String) {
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

        @MainActor
        func matches(_ node: Node) -> Bool {
            let element = node.element
            if let path, node.path != path { return false }
            if let role, element.role != role { return false }
            if let subrole, element.subrole != subrole { return false }
            if let identifier, element.identifier != identifier { return false }
            if let exact, element.title != exact, element.label != exact { return false }
            if let label, !element.labels.contains(where: { $0.localizedCaseInsensitiveContains(label) }) { return false }
            return true
        }
    }

    /// The node `query` matches in `application`'s windows.
    static func find(_ query: Query, in application: NSApplication) -> Node? {
        var seen = 0
        var hit: Node?
        walk(windows(of: application), depth: defaultDepth) { node in
            guard query.matches(node) else {
                return true
            }
            seen += 1
            if seen == query.nth {
                hit = node
                return false
            }
            return true
        }
        return hit
    }

    /// The answer when nothing matches `source`: no windows, or no match.
    static func noMatch(_ source: String, _ application: NSApplication) -> Answer {
        windows(of: application).isEmpty ? .failed(2, "no windows") : .failed(3, "no element matches \(source)")
    }

    // MARK: Actions

    /// `press`, `action`, `set`, `focus` and `select` on the element `query` matches.
    static func operate(_ command: String, query: String, arguments: [String], application: NSApplication) -> Outcome {
        guard let node = find(Query(query), in: application) else {
            return Outcome(answer: noMatch(query, application), then: nil)
        }
        let element = node.element
        switch command {
        case "press":
            if let refusal = pressRefusal(of: element, query: query) {
                return Outcome(answer: refusal, then: nil)
            }
            return later("press", element, "AXPress")
        case "action":
            guard let name = arguments.first else { return usage(command) }
            return later(name, element, name)
        case "set":
            guard let text = arguments.first else { return usage(command) }
            return Outcome(answer: setText(text, on: element, application: application) ? .done("set: ok\n") : unsupported("set"), then: nil)
        case "focus":
            return Outcome(answer: element.set("AXFocused", to: NSNumber(value: true)) ? .done("focus: ok\n") : unsupported("focus"), then: nil)
        default:
            var row: AccessibilityElement? = element
            while let current = row, current.role != "AXRow" {
                row = current.parent
            }
            var table = row
            while let current = table, !AccessibilityElement.collections.contains(current.role) {
                table = current.parent
            }
            guard let row, let table else {
                return Outcome(answer: .failed(3, "the match is in no table row"), then: nil)
            }
            return Outcome(answer: table.set("AXSelectedRows", to: [row.object]) ? .done("select: ok\n") : unsupported("select"), then: nil)
        }
    }

    /// The refusal of a press on `element`, the match of `query`, when it is not enabled (status 6, as the outside driver
    /// answers): a press on it would act on nothing while the answer read like one that acted. Nil when it is enabled.
    package static func pressRefusal(of element: AccessibilityElement, query: String) -> Answer? {
        guard !element.enabled else {
            return nil
        }
        let name = element.title.isEmpty ? element.label : element.title
        return .failed(6, "press refused: the \(element.role) “\(name)” that \(query) matches is not enabled")
    }

    /// Sets the value of `element` to `text` as a client does. A set sent from inside the app reaches AppKit as the
    /// app configuring its own element rather than as a client's edit, so a text field's cell ignores it; when the
    /// value did not take on a text element, the text is typed into it instead: its control (the view whose cell the
    /// element is, or the text view it is) becomes its window's first responder, and the text replaces the field
    /// editor's contents through `insertText`, the path a keystroke takes, so the app's own change handling runs.
    /// False when a client may not set the value.
    package static func setText(_ text: String, on element: AccessibilityElement, application: NSApplication) -> Bool {
        if let fraction = Double(text), let scrollView = (element.object as? NSScrollView) ?? (element.object as? NSScroller)?.enclosingScrollView {
            return scroll(scrollView, to: fraction)
        }
        guard element.set("AXValue", to: text) else {
            return false
        }
        guard element.value != text, textRoles.contains(element.role) else {
            return true
        }
        for window in application.windows {
            guard let control = inputRoots(of: window).lazy.compactMap({ editable(element.object, in: $0) }).first else {
                continue
            }
            guard window.makeFirstResponder(control) else {
                return false
            }
            let editor = (control as? NSText) ?? (control as? NSControl)?.currentEditor()
            guard let editor else {
                return false
            }
            editor.selectAll(nil)
            editor.insertText(text)
            return true
        }
        return false
    }

    /// Scrolls `scrollView` to `fraction` of the way down, as its own scrolling does. False outside 0 to 1.
    private static func scroll(_ scrollView: NSScrollView, to fraction: Double) -> Bool {
        guard (0...1).contains(fraction), let document = scrollView.documentView else {
            return false
        }
        let clip = scrollView.contentView
        let range = max(document.frame.height - clip.bounds.height, 0)
        let y = document.isFlipped ? range * fraction : range * (1 - fraction)
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
        scrollView.reflectScrolledClipView(clip)
        return true
    }

    /// The content and attached toolbar that receive input in one window.
    private static func inputRoots(of window: NSWindow) -> [NSView] {
        [window.contentView].compactMap { $0 } + (window.toolbar?.items.compactMap(\.view) ?? [])
    }

    /// Finds the view and its owning window without sending an event outside the suite process.
    private static func keyboardTarget(_ object: NSObject, in windows: [NSWindow]) -> (view: NSView, window: NSWindow)? {
        for window in windows {
            let roots = inputRoots(of: window)
            if let view = roots.lazy.compactMap({ editable(object, in: $0) }).first {
                return (view, window)
            }
            let view = (object as? NSView) ?? SuiteDrawnState.control(holding: object, in: [window])
            if let view, roots.contains(where: { view.isDescendant(of: $0) }) {
                return (view, window)
            }
        }
        return nil
    }

    /// The roles whose value is text a person types.
    static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox"]

    /// The view below `view` that edits `object`: the object itself when it is a text view, or the control whose
    /// cell it is.
    static func editable(_ object: NSObject, in view: NSView) -> NSView? {
        if view === object, view is NSText { return view }
        if let control = view as? NSControl, control.cell === object { return control }
        for sub in view.subviews {
            if let found = editable(object, in: sub) { return found }
        }
        return nil
    }

    /// Answers `what: ok` when `element` performs `action`, and performs it after answering.
    static func later(_ what: String, _ element: AccessibilityElement, _ action: String) -> Outcome {
        let standard = AccessibilityElement.performers.contains { $0.name == action }
        guard element.actions.contains(action) || (standard && element.object.responds(to: NSSelectorFromString(AccessibilityElement.performers.first { $0.name == action }?.selector ?? ""))) else {
            return Outcome(answer: unsupported(what), then: nil)
        }
        return Outcome(answer: .done("\(what): ok\n")) { _ = element.perform(action) }
    }

    /// `press-pick`: arms `MenuBuiltAtPress` for `item` and presses the element `query` matches after the answer.
    static func pressPick(query: String, item: String, application: NSApplication) -> Outcome {
        // The one command that needs AppKit's pop-up calls replaced, and the only place they are (MenuPopUpIsland).
        MenuBuiltAtPress.prepare()
        guard let node = find(Query(query), in: application) else {
            return Outcome(answer: noMatch(query, application), then: nil)
        }
        let element = node.element
        if let refusal = pressRefusal(of: element, query: query) {
            return Outcome(answer: refusal, then: nil)
        }
        let titles = item.split(separator: "/").map(String.init)
        guard !titles.isEmpty else { return usage("press-pick") }
        let pressing = later("press-pick", element, "AXPress")
        guard let press = pressing.then else {
            return pressing
        }
        // Armed before the answer, so a `pressed-menu` that follows never reads the outcome of an earlier press.
        MenuBuiltAtPress.arm(titles: titles, control: name(of: element))
        return Outcome(answer: pressing.answer, then: press)
    }

    /// `pressed-menu`: what the last `press-pick` led to.
    static func pressedMenu() -> Answer {
        switch MenuBuiltAtPress.last {
        case nil:
            return .failed(4, "no press-pick was asked for")
        case .waiting(let control)?:
            return .failed(3, "pressing \(control) has built no menu yet")
        case .picked(let control, let item, let items, let checked)?:
            return .done(json(["control": control, "item": item, "items": items, "checked": checked]) + "\n")
        case .refused(let control, let reason)?:
            return .failed(4, "the menu pressing \(control) built: \(reason)")
        case .noMenu(let control)?:
            return .failed(4, "pressing \(control) built no menu within \(MenuBuiltAtPress.window.components.seconds) s")
        case .escaped(let control, let menu)?:
            return .failed(4, "pressing \(control) opened the menu “\(menu)” through a call the catch does not replace: it began tracking")
        }
    }

    /// `popup-items` and `popup-pick` on the menu the element `query` matches carries.
    static func popup(_ command: String, query: String, arguments: [String], application: NSApplication) -> Outcome {
        guard let node = find(Query(query), in: application) else {
            return Outcome(answer: noMatch(query, application), then: nil)
        }
        let element = node.element
        let picking = command == "popup-pick"
        guard !picking || !arguments.isEmpty else { return usage(command) }
        guard let menu = MenuCapture.menu(of: element, in: application.windows) else {
            return Outcome(
                answer: .failed(
                    3,
                    "\(name(of: element)) carries no menu AppKit would show (a menu its action builds and pops up exists only while it tracks, which a test copy that is not frontmost cannot leave)"
                ), then: nil)
        }
        MenuCapture.validate(menu)
        guard picking else {
            return Outcome(answer: .done(items(of: menu, prefix: "").joined()), then: nil)
        }
        var current = menu
        let titles = arguments[0].split(separator: "/").map(String.init)
        for (index, title) in titles.enumerated() {
            guard let item = current.items.first(where: { $0.title == title && !$0.isHidden }) else {
                return Outcome(answer: .failed(3, "no menu item \(title); found \(current.items.filter { !$0.isSeparatorItem }.map(\.title))"), then: nil)
            }
            guard item.isEnabled else {
                return Outcome(answer: .failed(4, "the menu item \(title) is disabled"), then: nil)
            }
            if index == titles.count - 1 {
                let owner = current
                let position = owner.index(of: item)
                return Outcome(answer: .done("popup-pick: ok\n")) { owner.performActionForItem(at: position) }
            }
            guard let sub = item.submenu else {
                return Outcome(answer: .failed(3, "the menu item \(title) has no submenu"), then: nil)
            }
            MenuCapture.validate(sub)
            current = sub
        }
        return usage(command)
    }

    /// One JSON line per item of `menu` and of its submenus, each path its titles joined by `/` after `prefix`.
    static func items(of menu: NSMenu, prefix: String) -> [String] {
        menu.items.flatMap { item -> [String] in
            let path = prefix + item.title
            var line: [String: Any] = ["path": path, "title": item.title, "enabled": item.isEnabled, "separator": item.isSeparatorItem]
            line["state"] = item.state == .on ? "on" : item.state == .mixed ? "mixed" : "off"
            line["submenu"] = item.submenu != nil
            line["hidden"] = item.isHidden
            line["alternate"] = item.isAlternate
            var lines = [json(line) + "\n"]
            if let sub = item.submenu {
                MenuCapture.validate(sub)
                lines += items(of: sub, prefix: path + "/")
            }
            return lines
        }
    }

    /// A short name of `element` for a message.
    static func name(of element: AccessibilityElement) -> String {
        let words = [element.label, element.title, element.identifier].first { !$0.isEmpty } ?? ""
        return words.isEmpty ? element.role : "\(element.role) \u{201c}\(words)\u{201d}"
    }

    /// `menu`: presses the menu bar item at `path`, its titles joined by `/`.
    static func menu(_ path: String, application: NSApplication) -> Outcome {
        guard let bar = AccessibilityElement(application)?.attribute("AXMenuBar").flatMap({ AccessibilityElement($0) }) else {
            return Outcome(answer: .failed(3, "no menu bar"), then: nil)
        }
        var current = bar
        let titles = path.split(separator: "/").map(String.init)
        guard titles.first != "Apple" else {
            return Outcome(answer: .failed(3, "the Apple menu is never pressed: it lists the person's recent items"), then: nil)
        }
        for title in titles {
            var level = current.children
            if level.count == 1, level[0].role == "AXMenu" {
                level = level[0].children
            }
            guard let next = level.first(where: { $0.title == title }) else {
                return Outcome(answer: .failed(3, "no menu item \(title); found \(level.map(\.title))"), then: nil)
            }
            current = next
        }
        return later("menu", current, "AXPress")
    }

    // MARK: In-window row input

    /// Delivers or inspects a swipe in the suite copy's own background window.
    static func rowInput(_ args: [String], application: NSApplication) -> Outcome {
        guard let query = args.first, let operation = args.dropFirst().first else { return usage("row-input") }
        guard let node = find(Query(query), in: application) else {
            return Outcome(answer: noMatch(query, application), then: nil)
        }
        guard let bounds = node.element.frame, !bounds.isEmpty else {
            return Outcome(answer: .failed(3, "the selected row has no frame"), then: nil)
        }
        let centre = NSPoint(x: bounds.midX, y: bounds.midY)
        guard let window = windowList(of: application).first(where: { $0.isVisible && $0.frame.contains(centre) }) else {
            return Outcome(answer: .failed(2, "no background window contains the row"), then: nil)
        }
        let point = window.convertPoint(fromScreen: centre)
        guard let (view, row) = swipeRowView(at: point, in: window) else {
            return Outcome(answer: .failed(3, "the row does not take swipe input"), then: nil)
        }
        switch operation {
        case "swipe":
            guard let distance = args.dropFirst(2).first.flatMap(Int32.init), distance != 0,
                  swipeRow(at: point, in: window, distance: distance) else { return usage("row-input") }
        case "inspect":
            break
        case "cursor":
            guard let cursor = rowCursor(at: point, on: view, in: window) else {
                return Outcome(answer: .failed(3, "no cursor update handler at the row"), then: nil)
            }
            return Outcome(answer: .done(json(["cursor": cursor]) + "\n"), then: nil)
        case "click":
            guard let title = args.dropFirst(2).first, let button = row.suiteSwipeButtons.first(where: { $0.title == title }) else {
                return Outcome(answer: .failed(3, "the exposed row has no matching button"), then: nil)
            }
            let buttonPoint = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
            guard window.contentView?.hitTest(buttonPoint) === button, button.isEnabled else {
                return Outcome(answer: .failed(4, "the button cannot receive the click"), then: nil)
            }
            return Outcome(answer: .done(json(swipeRowLook(view, row, in: window)) + "\n"), then: {
                _ = clickRowButton(at: buttonPoint, in: window)
            })
        default:
            return usage("row-input")
        }
        return Outcome(answer: .done(json(swipeRowLook(view, row, in: window)) + "\n"), then: nil)
    }

    // MARK: First clicks

    /// The `first-click` command: what a click at a point of the element `query` matches meets in its window.
    static func firstClick(query: String, arguments: [String], application: NSApplication) -> Answer {
        var arguments = arguments
        let deliver = arguments.last == "press-release"
        let tracking = arguments.last == "tracking-move"
        let clickButton = arguments.last == "tracking-click"
        if deliver || tracking || clickButton { arguments.removeLast() }
        guard let node = find(Query(query), in: application) else {
            return noMatch(query, application)
        }
        guard let frame = node.element.frame, !frame.isEmpty else {
            return .failed(3, "the element \(query) matches has no frame")
        }
        var offset = NSPoint(x: frame.width / 2, y: frame.height / 2)
        if let given = arguments.first {
            let numbers = arguments.count == 1 ? given.split(separator: ",").compactMap { Double($0) } : []
            guard numbers.count == 2 else {
                return .failed(64, "usage: axdrive first-click <pid> <query> [x,y]")
            }
            offset = NSPoint(x: numbers[0], y: numbers[1])
        }
        // Accessibility frames are in screen coordinates from the bottom left; the offset is from the element's top left.
        let point = NSPoint(x: frame.minX + offset.x, y: frame.maxY - offset.y)
        guard let window = windowList(of: application).first(where: { $0.isVisible && $0.frame.contains(point) }) else {
            return .failed(2, "no window of the app holds the point \(Int(point.x)),\(Int(point.y))")
        }
        let location = window.convertPoint(fromScreen: point)
        if clickButton {
            return clickRowButton(at: location, in: window) ? .done("clicked\n") : .failed(4, "no enabled button at the release point")
        }
        if tracking {
            guard let content = window.contentView, let hit = content.hitTest(location),
                  let event = NSEvent.mouseEvent(with: .mouseMoved, location: location, modifierFlags: [], timestamp: 0,
                      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)
            else { return .failed(3, "no tracking target at that point") }
            SuiteTrackingLocation.window = window
            SuiteTrackingLocation.point = location
            let path = viewPath(from: content, to: hit)
            for view in path {
                if view.trackingAreas.isEmpty { view.updateTrackingAreas() }
                if view.trackingAreas.contains(where: { $0.options.contains(.mouseMoved) }) { view.mouseMoved(with: event) }
            }
            content.layoutSubtreeIfNeeded()
            let toolbars = SuiteDrawnState.descendants(of: content, depth: defaultDepth, limit: .max).filter {
                !$0.isHiddenOrHasHiddenAncestor && $0.accessibilityRole() == .toolbar
            }
            let buttons: [[String: Any]] = toolbars.flatMap { bar in
                SuiteDrawnState.descendants(of: bar, depth: defaultDepth, limit: .max).compactMap { view -> [String: Any]? in
                    guard let button = view as? NSButton, !view.bounds.isEmpty, !view.isHiddenOrHasHiddenAncestor else { return nil }
                    let r = window.convertToScreen(button.convert(button.bounds, to: nil))
                    return ["label": button.accessibilityLabel() ?? button.toolTip ?? "",
                            "frame": [r.minX - frame.minX, frame.maxY - r.maxY, r.width, r.height]]
                }
            }
            return .done(json(["hit": String(describing: type(of: hit)), "path": path.map { String(describing: type(of: $0)) },
                               "scale": window.backingScaleFactor, "buttons": buttons]) + "\n")
        }
        if deliver {
            guard let hit = window.contentView?.hitTest(location), hit is any SuiteNontrackingPress,
                  let down = NSEvent.mouseEvent(with: .leftMouseDown, location: location, modifierFlags: [], timestamp: 0,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1),
                  let up = NSEvent.mouseEvent(with: .leftMouseUp, location: location, modifierFlags: [], timestamp: 0.1,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0)
            else { return .failed(3, "the hit does not handle a local press and release") }
            hit.mouseDown(with: down)
            hit.mouseUp(with: up)
        }
        let lines = firstClick(at: location, in: window, appActive: application.isActive)
        return .done(lines.map { json($0) + "\n" }.joined())
    }

    /// The `pointer` command: the stand-in pointer (`SuitePointer`) moves to a point of the element `query` matches (its
    /// middle, or x,y from its top left), or with `off` as the query leaves the window.
    static func hover(query: String, arguments: [String], application: NSApplication) -> Answer {
        if query == "off" {
            return .done(json(SuitePointer.leave()) + "\n")
        }
        guard let node = find(Query(query), in: application) else {
            return noMatch(query, application)
        }
        guard let frame = node.element.frame, !frame.isEmpty else {
            return .failed(3, "the element \(query) matches has no frame")
        }
        var offset = NSPoint(x: frame.width / 2, y: frame.height / 2)
        if let given = arguments.first {
            let numbers = given.split(separator: ",").compactMap { Double($0) }
            guard arguments.count == 1, numbers.count == 2 else {
                return .failed(64, "usage: axdrive pointer <pid> <query|off> [x,y]")
            }
            offset = NSPoint(x: numbers[0], y: numbers[1])
        }
        // Accessibility frames are in screen coordinates from the bottom left; the offset is from the element's top left.
        let point = NSPoint(x: frame.minX + offset.x, y: frame.maxY - offset.y)
        // A child window, such as a hover card, sits above its parent and is no ordered window.
        let windows = windowList(of: application).flatMap { ($0.childWindows ?? []).reversed() + [$0] }
        guard let window = windows.first(where: { $0.isVisible && !$0.ignoresMouseEvents && $0.frame.contains(point) }) else {
            return .failed(2, "no window of the app holds the point \(Int(point.x)),\(Int(point.y))")
        }
        return .done(json(SuitePointer.hover(at: window.convertPoint(fromScreen: point), in: window)) + "\n")
    }

    /// The `drop` command: the files after the point, each an absolute path of a regular file, dropped at the point of the
    /// element `query` matches (its middle, or x,y from its top left) in the frontmost visible window that holds it.
    static func drop(query: String, arguments: [String], application: NSApplication) -> Answer {
        guard arguments.count >= 2 else {
            return .failed(64, "usage: axdrive drop <pid> <query> <x,y|middle> <file>...")
        }
        let files = arguments.dropFirst().map { URL(filePath: $0, directoryHint: .notDirectory) }
        for (path, file) in zip(arguments.dropFirst(), files) {
            let values = try? file.resourceValues(forKeys: [.isRegularFileKey])
            guard path.hasPrefix("/"), values?.isRegularFile == true else {
                return .failed(64, "drop: \(path) is not an absolute path of a regular file")
            }
        }
        guard let node = find(Query(query), in: application) else {
            return noMatch(query, application)
        }
        guard let frame = node.element.frame, !frame.isEmpty else {
            return .failed(3, "the element \(query) matches has no frame")
        }
        var offset = NSPoint(x: frame.width / 2, y: frame.height / 2)
        if arguments[0] != "middle" {
            let numbers = arguments[0].split(separator: ",").compactMap { Double($0) }
            guard numbers.count == 2 else {
                return .failed(64, "usage: axdrive drop <pid> <query> <x,y|middle> <file>...")
            }
            offset = NSPoint(x: numbers[0], y: numbers[1])
        }
        // Accessibility frames are in screen coordinates from the bottom left; the offset is from the element's top left.
        let point = NSPoint(x: frame.minX + offset.x, y: frame.maxY - offset.y)
        guard let window = windowList(of: application).first(where: { $0.isVisible && $0.frame.contains(point) }) else {
            return .failed(2, "no window of the app holds the point \(Int(point.x)),\(Int(point.y))")
        }
        dropSequence += 1
        let line = SuiteDrop.drop(files: files, at: window.convertPoint(fromScreen: point), in: window, sequence: dropSequence)
        return .done(json(line) + "\n")
    }

    /// The number of the last drop step, so each drop reads as a new drag.
    static var dropSequence = 0

    /// What a left click at `point` (window coordinates) in `window` meets, as AppKit decides it for a mouse-down in a
    /// window that is not key: the window's own hit test (from the view that holds the content view, as `sendEvent:`
    /// tests) finds a view, and only if that view takes the first click (`acceptsFirstMouse(for:)`) does it get the
    /// mouse-down; otherwise the click only brings the window forward. The hit test starts at the content view, so a
    /// point on the title bar meets nothing. The first line lists the hit and its hover owners at the point; the others
    /// are the view and its superviews up to the first table row or control, or up to the content view.
    package static func firstClick(at point: NSPoint, in window: NSWindow, appActive: Bool) -> [[String: Any]] {
        guard let content = window.contentView else {
            return [["window": window.windowNumber, "hit": NSNull()]]
        }
        let event = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        // `hitTest(_:)` takes a point in the view's superview's coordinates. The content view's own coordinates (flipped
        // or not) are its subviews' superview coordinates, so each subview, front to back, is asked with the point in
        // them; the content view itself takes a point inside it that none of them does.
        let local = content.convert(point, from: nil)
        let toolbarHit = window.toolbar?.items.lazy.compactMap { item -> NSView? in
            guard let root = item.view, !root.isHiddenOrHasHiddenAncestor else { return nil }
            let inside = root.convert(point, from: nil)
            guard root.bounds.contains(inside) else { return nil }
            return root.subviews.reversed().lazy.compactMap { $0.hitTest(inside) }.first ?? root
        }.first
        let hit = toolbarHit ?? content.subviews.reversed().lazy.compactMap { $0.hitTest(local) }.first
            ?? (content.bounds.contains(local) ? content : nil)
        let path = hit.map { viewPath(from: content, to: $0) } ?? []
        var chain: [[String: Any]] = []
        for view in path.reversed() {
            let box = view.convert(view.bounds, to: nil)
            chain.append(["class": String(describing: type(of: view)), "acceptsFirstMouse": view.acceptsFirstMouse(for: event),
                          "frame": [box.minX, box.minY, box.width, box.height]])
            if view is NSTableRowView || view is NSControl {
                break
            }
        }
        let takes = hit?.acceptsFirstMouse(for: event) ?? false
        let summary: [String: Any] = [
            "window": window.windowNumber, "key": window.isKeyWindow, "active": appActive, "point": [point.x, point.y],
            "hit": hit.map { String(describing: type(of: $0)) } ?? NSNull(), "takesFirstClick": takes,
            "movesWindow": window.isMovable && hit?.mouseDownCanMoveWindow == true,
            "hitView": hit.map { String(describing: ObjectIdentifier($0)) } ?? NSNull(),
            "hoverOwners": hit.map { hoverOwners(at: point, for: $0, among: path.dropLast().last?.subviews ?? [$0]) } ?? [],
            "delivered": window.isKeyWindow || takes,
        ]
        return [summary] + chain
    }

    /// Finds the hit view's hover owners whose own area or an adjacent extension covers the window point. `siblings` are
    /// the subviews of the hit view's parent on the hit path, read from that path rather than from `superview`.
    private static func hoverOwners(at point: NSPoint, for hit: NSView, among siblings: [NSView]) -> [String] {
        let events: NSTrackingArea.Options = [.mouseEnteredAndExited, .mouseMoved]
        let installed = Set(hit.trackingAreas.compactMap { area in
            area.options.contains(events) ? area.owner.map { ObjectIdentifier($0 as AnyObject) } : nil
        })
        guard !installed.isEmpty else { return [] }
        let owners = siblings.flatMap { view in
            let local = view.convert(point, from: nil)
            return view.trackingAreas.compactMap { area -> ObjectIdentifier? in
                let tracked = area.options.contains(.inVisibleRect) ? view.visibleRect : area.rect
                guard !view.isHidden, area.options.contains(events), tracked.contains(local) else { return nil }
                return area.owner.map { ObjectIdentifier($0 as AnyObject) }
            }
        }
        return installed.intersection(owners).map { String(describing: $0) }.sorted()
    }

    /// Finds a descendant's path from the window's content down through retained subviews.
    static func viewPath(from root: NSView, to hit: NSView) -> [NSView] {
        var path: [NSView] = []
        var current: NSView? = root
        while let view = current {
            path.append(view)
            current = view === hit ? nil : view.subviews.first { $0 === hit || hit.isDescendant(of: $0) }
        }
        return path
    }

    // MARK: Windows

    /// The application's windows, front to back.
    static func windowList(of application: NSApplication) -> [NSWindow] {
        application.orderedWindows
    }

    /// The `windows` command: the application's visible windows in the outside backend's JSON.
    static func windows(of application: NSApplication, pid: pid_t) -> Answer {
        let name = ProcessInfo.processInfo.processName
        let visible = windowList(of: application).filter(\.isVisible)
        let titles = windows(of: application).map(\.title)
        let screenHeight = NSScreen.screens.first?.frame.height ?? 0
        let lines = visible.map { window in
            let frame = window.frame
            return json([
                "pid": Int(pid), "owner": name, "layer": window.level.rawValue, "x": frame.minX, "y": screenHeight - frame.maxY, "width": frame.width,
                "height": frame.height, "titles": titles,
            ]) + "\n"
        }
        return .done(lines.joined())
    }

    // MARK: Output

    /// The answer of a command whose element refused it, as the outside backend reports `kAXErrorActionUnsupported`.
    static func unsupported(_ what: String) -> Answer {
        .failed(4, "\(what) failed: AXError -25206")
    }

    /// The usage answer of `command`.
    static func usage(_ command: String) -> Outcome {
        Outcome(answer: .failed(64, "usage: axdrive \(command) <pid> <query> ..."), then: nil)
    }

    /// `value` as one line of JSON with sorted keys.
    package static func json(_ value: Any) -> String {
        let writable = jsonWritable(value)
        guard JSONSerialization.isValidJSONObject(writable), let data = try? JSONSerialization.data(withJSONObject: writable, options: [.sortedKeys])
        else {
            return "{}"
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// `value` with what JSON cannot hold made writable: a number that is not finite becomes null, and a value
    /// `JSONSerialization` does not take becomes its description. `JSONSerialization` raises an Objective-C exception
    /// for either, which no `try` catches, and the copy died reading a confirmation whose element reported a NaN (row K19,
    /// 2026-11-23).
    package static func jsonWritable(_ value: Any) -> Any {
        switch value {
        case let object as [String: Any]: return object.mapValues(jsonWritable)
        case let array as [Any]: return array.map(jsonWritable)
        case is String, is Bool, is Int, is NSNull: return value
        case let number as Double: return number.isFinite ? number : NSNull()
        case let number as NSNumber: return number.doubleValue.isFinite ? number : NSNull()
        default: return String(describing: value)
        }
    }
}

/// The quit Apple event a test copy sends its own process (`quit-event`): the event an outside quit addressed to the
/// app sends ('aevt'/'quit', with loginwindow's `kAEReallyLogOut` reason at a log out), so the app's own handling of it
/// is what a row sees, without an outside process sending one: macOS asks the person at the Mac for Automation consent
/// before another process's quit event reaches an app (`AEDeterminePermissionToAutomateTarget` answers -1744 for the
/// runner's driver), and `NSRunningApplication.terminate()` sends the same event from the caller without the flag that
/// forbids that question. An event to the sender's own process needs no consent, and `options` forbids the question
/// all the same, so a send that would need one fails instead of asking.
@MainActor
package struct SuiteQuitEvent {
    /// Why the app is asked to quit.
    package enum Reason: String, Sendable {
        /// A plain quit, as a script or the Dock sends it.
        case quit
        /// A log out, restart or shut down, as loginwindow sends it.
        case logout

        /// The reason the command's arguments after the pid name: none, or `logout`; nil for anything else.
        init?(_ arguments: [String]) {
            switch arguments {
            case []: self = .quit
            case ["logout"]: self = .logout
            default: return nil
            }
        }
    }

    /// `kAEDoNotPromptForUserConsent`: a send that would need consent fails with `errAEEventWouldRequireUserConsent`
    /// instead of asking.
    static let doNotPromptForUserConsent = NSAppleEventDescriptor.SendOptions(rawValue: 0x0002_0000)
    /// How the event is sent: no reply awaited, never a question.
    package static let options: NSAppleEventDescriptor.SendOptions = [.noReply, doNotPromptForUserConsent]

    /// The process the event goes to: the copy's own.
    package let pid: pid_t
    /// Why.
    package let reason: Reason

    package init(pid: pid_t, reason: Reason) {
        self.pid = pid
        self.reason = reason
    }

    /// The event: 'aevt'/'quit' to `pid`, with the log-out reason for `logout`.
    package var event: NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEQuitApplication), targetDescriptor: NSAppleEventDescriptor(processIdentifier: pid),
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        if reason == .logout {
            event.setAttribute(NSAppleEventDescriptor(typeCode: OSType(kAEReallyLogOut)), forKeyword: AEKeyword(kAEQuitReason))
        }
        return event
    }

    /// Sends the event; a failure is logged, and the row waiting for the app to end reports it.
    package func send() {
        do {
            _ = try event.sendEvent(options: Self.options, timeout: 5)
        } catch {
            Log.platform.error("the suite's quit event was not sent: \(cases: error)")
        }
    }
}

/// Window-local pointer coordinates supplied by a suite tracking event. No process-wide pointer event is posted.
@MainActor
package enum SuiteTrackingLocation {
    fileprivate static weak var window: NSWindow?
    fileprivate static var point = CGPoint.zero

    package static func point(in target: NSWindow) -> CGPoint? {
        target === window ? point : nil
    }
}
