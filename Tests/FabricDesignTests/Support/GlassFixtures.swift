import AppKit
import FabricTestHarness
import Foundation

/// The AppKit pieces the glass audits' planted-mistake tests build their windows from (DESIGN.md 5.1 "Proven"): views
/// naming a design region, glass capsules with or without a control inside, and glass bezels, each made the way
/// Fabric's components make them (2.9.10).
@MainActor
enum GlassFixtures {
    /// A plain view naming `region` through its identifier.
    static func region(_ region: DesignRegion, frame: NSRect) -> NSView {
        let view = NSView(frame: frame)
        view.identifier = NSUserInterfaceItemIdentifier(region.identifier)
        return view
    }

    /// A glass capsule whose content view holds a borderless button when `control` is true, nothing otherwise.
    static func capsule(frame: NSRect, control: Bool) -> NSGlassEffectView {
        let glass = NSGlassEffectView(frame: frame)
        glass.cornerRadius = frame.height / 2
        let content = NSView(frame: NSRect(origin: .zero, size: frame.size))
        if control {
            let button = NSButton(title: "", image: NSImage(systemSymbolName: "bell", accessibilityDescription: "Notifications") ?? NSImage(), target: nil, action: nil)
            button.isBordered = false
            button.frame = NSRect(x: 4, y: 4, width: max(4, frame.height - 8), height: max(4, frame.height - 8))
            content.addSubview(button)
        }
        glass.contentView = content
        return glass
    }
}
