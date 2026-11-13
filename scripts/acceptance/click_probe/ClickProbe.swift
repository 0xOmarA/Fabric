// A throwaway app for proving the driver's real clicks (scripts/acceptance/click_probe.py): an app off the Dock
// (LSUIElement) with stock AppKit controls, launched as the runner launches a test copy (LaunchServices, never
// activated). It logs to the file in CLICK_PROBE_LOG what reaches it: the button's action, the table's selection,
// the table's menu opening (and for which row), the text view's selection, and whether it ever became the active
// application. It closes every menu it opens itself and quits when the file "<log>.quit" appears. It never calls
// anything that activates it.
import AppKit

let logPath = ProcessInfo.processInfo.environment["CLICK_PROBE_LOG"] ?? "/dev/null"

func log(_ line: String) {
    let text = "\(line) active=\(NSApp.isActive)\n"
    if let handle = FileHandle(forWritingAtPath: logPath) {
        handle.seekToEndOfFile()
        handle.write(Data(text.utf8))
        handle.closeFile()
    } else {
        FileManager.default.createFile(atPath: logPath, contents: Data(text.utf8))
    }
}

/// A view that takes the first click of an inactive window and logs its mouse-down, as the app's own click targets over
/// a message's picture and name do (`acceptsFirstMouse` true, inside a table row).
final class FirstClickView: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        log("first-click view mouse down")
    }

    override func isAccessibilityElement() -> Bool {
        true
    }

    override func accessibilityRole() -> NSAccessibility.Role? {
        .group
    }

    override func accessibilityLabel() -> String? {
        "First Click Target"
    }
}

/// A table that lets a first-click view in a row take the click, as the app's timeline table does.
final class ProbeTable: NSTableView {
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
        responder is FirstClickView || super.validateProposedFirstResponder(responder, for: event)
    }
}

final class Probe: NSObject, NSApplicationDelegate, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate, NSTextViewDelegate {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
    let table = ProbeTable()
    let text = NSTextView(frame: NSRect(x: 20, y: 20, width: 320, height: 40))
    let rows = ["Row One", "Row Two", "Row Three", "Row Four"]

    func applicationDidFinishLaunching(_ notification: Notification) {
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            log("became active")
        }
        // Every mouse event the application receives, before any view: whether a posted event arrives at all.
        NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .leftMouseDragged]) { event in
            log("event \(event.type.rawValue) window \(event.windowNumber) at \(Int(event.locationInWindow.x)),\(Int(event.locationInWindow.y))")
            return event
        }
        window.title = "Click Probe"
        let content = NSView(frame: window.contentRect(forFrameRect: window.frame))
        let button = NSButton(title: "Probe Button", target: self, action: #selector(pressed))
        button.frame = NSRect(x: 20, y: 250, width: 160, height: 30)
        content.addSubview(button)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        column.width = 300
        table.addTableColumn(column)
        table.headerView = nil
        table.dataSource = self
        table.delegate = self
        let menu = NSMenu(title: "Row Menu")
        menu.addItem(withTitle: "Row Item", action: nil, keyEquivalent: "")
        menu.delegate = self
        table.menu = menu
        let scroll = NSScrollView(frame: NSRect(x: 20, y: 80, width: 320, height: 150))
        scroll.documentView = table
        content.addSubview(scroll)
        text.string = "Drag across these words to select them"
        text.delegate = self
        text.isEditable = false
        text.isSelectable = true
        content.addSubview(text)
        window.contentView = content
        // On the built-in display, in front of nothing of the person's: ordered front without activating.
        let screen = NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { CGDisplayIsBuiltin($0.uint32Value) != 0 } ?? false } ?? NSScreen.main
        if let area = screen?.visibleFrame {
            window.setFrameOrigin(NSPoint(x: area.minX + 40, y: area.maxY - window.frame.height - 40))
        }
        window.orderFrontRegardless()
        log("ready")
        Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { _ in
            if FileManager.default.fileExists(atPath: logPath + ".quit") {
                log("quitting")
                NSApp.terminate(nil)
            }
        }
    }

    @objc func pressed() {
        log("button fired")
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if row == 3 {
            let cell = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 17))
            let target = FirstClickView(frame: NSRect(x: 0, y: 0, width: 120, height: 17))
            cell.addSubview(target)
            return cell
        }
        let field = NSTextField(labelWithString: rows[row])
        field.identifier = NSUserInterfaceItemIdentifier(rows[row])
        return field
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        log("selected row \(table.selectedRow)")
    }

    func menuWillOpen(_ menu: NSMenu) {
        log("menu opened for row \(table.clickedRow)")
        let close = Timer(timeInterval: Double(ProcessInfo.processInfo.environment["CLICK_PROBE_MENU_SECONDS"] ?? "") ?? 0.3, repeats: false) { _ in menu.cancelTracking() }
        RunLoop.main.add(close, forMode: .common)
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        if text.selectedRange().length > 0 {
            log("text selected \(text.selectedRange().length) characters")
        }
    }
}

let application = NSApplication.shared
application.setActivationPolicy(.accessory)
let probe = Probe()
application.delegate = probe
application.run()
