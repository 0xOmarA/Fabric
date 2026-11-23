// A window for the runner's check of `axdrive press` and `axdrive select` (test_driver_press.py): one disabled and one
// enabled button, and a table of two rows whose second row the table refuses to select. Each press of a button prints its
// title on standard output, and each selection change the rows then selected. The process never becomes the active application and its
// window is fully transparent, on the built-in display, so nothing on the screen changes and nothing takes the focus.
// It ends by itself after `seconds` (its first argument).
import AppKit

final class Target: NSObject {
    @objc func pressed(_ sender: NSButton) {
        print("pressed \(sender.title)")
        fflush(stdout)
    }
}

final class Rows: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let titles = ["Open row", "Refused row"]

    func numberOfRows(in tableView: NSTableView) -> Int {
        titles.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        NSTextField(labelWithString: titles[row])
    }

    func tableView(_ tableView: NSTableView, selectionIndexesForProposedSelection proposed: IndexSet) -> IndexSet {
        proposed.subtracting(IndexSet(integer: 1))
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard let table = notification.object as? NSTableView else { return }
        print("selected \(table.selectedRowIndexes.map { titles[$0] }.joined(separator: ","))")
        fflush(stdout)
    }
}

let seconds = Double(CommandLine.arguments.dropFirst().first ?? "") ?? 30
let application = NSApplication.shared
application.setActivationPolicy(.accessory)
let target = Target()
let screen = NSScreen.screens.first { $0.localizedName.localizedCaseInsensitiveContains("built") } ?? NSScreen.screens.first
let origin = screen.map { NSPoint(x: $0.frame.minX + 40, y: $0.frame.minY + 40) } ?? .zero
let window = NSWindow(contentRect: NSRect(origin: origin, size: NSSize(width: 240, height: 140)), styleMask: [.titled], backing: .buffered, defer: false)
window.title = "Press target"
window.alphaValue = 0
window.ignoresMouseEvents = true
let disabled = NSButton(title: "Disabled target", target: target, action: #selector(Target.pressed(_:)))
disabled.isEnabled = false
disabled.frame = NSRect(x: 10, y: 20, width: 100, height: 30)
let enabled = NSButton(title: "Enabled target", target: target, action: #selector(Target.pressed(_:)))
enabled.frame = NSRect(x: 120, y: 20, width: 110, height: 30)
window.contentView?.addSubview(disabled)
window.contentView?.addSubview(enabled)
let rows = Rows()
let table = NSTableView(frame: NSRect(x: 0, y: 0, width: 220, height: 50))
table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("title")))
table.headerView = nil
table.rowHeight = 22
table.dataSource = rows
table.delegate = rows
let scroll = NSScrollView(frame: NSRect(x: 10, y: 70, width: 220, height: 50))
scroll.documentView = table
window.contentView?.addSubview(scroll)
table.reloadData()
window.orderFrontRegardless()
print("ready \(ProcessInfo.processInfo.processIdentifier)")
fflush(stdout)
DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { exit(0) }
application.run()
