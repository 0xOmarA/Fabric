import AppKit
import FabricUI

/// The Share submenu of a test (DESIGN.md 3.26.3): a Share item whose submenu holds one stand-in service that does
/// nothing; it records every file a menu offered, which the test then asks for as a chosen service does (`load`) and ends
/// as the service's end does (`end`). Nothing opens, and no system sharing service is reached.
@MainActor
final class StandInSharing: FileSharing {
    /// The title of the Share item.
    static let title = "Share"
    /// The files offered, in order.
    private(set) var files: [SharedFile] = []

    /// A Share item over `file`, recorded.
    func shareMenuItem(for file: SharedFile) -> NSMenuItem {
        files.append(file)
        let item = NSMenuItem(title: Self.title, action: nil, keyEquivalent: "")
        let services = NSMenu(title: Self.title)
        services.addItem(NSMenuItem(title: "Stand-in Service", action: nil, keyEquivalent: ""))
        item.submenu = services
        return item
    }
}
