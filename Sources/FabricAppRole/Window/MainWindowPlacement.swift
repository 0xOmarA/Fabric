internal import AppKit
internal import FabricPlatform
internal import FabricUI

/// Keeps the main window on the display where the person left it, including when that display's desktop origin changes.
enum MainWindowPlacement {
    /// Display-relative geometry supplements AppKit's native fallback for disconnected displays and older installs.
    private static let key = "FabricMainWindowDisplayPlacement"

    /// Saves a normal window's size and its distances from the usable top and leading edges of its screen.
    static func save(_ window: NSWindow) {
        guard !window.frameAutosaveName.isEmpty, !window.styleMask.contains(.fullScreen), !window.isMiniaturized,
              let screen = window.screen, let id = PlacementScreen.identifier(of: screen) else { return }
        window.saveFrame(usingName: window.frameAutosaveName)
        let frame = window.frame
        let area = screen.visibleFrame
        UserDefaults.standard.set(["display": id, "left": frame.minX - area.minX, "top": area.maxY - frame.maxY,
                                   "width": frame.width, "height": frame.height], forKey: key)
    }

    /// Restores the window with its toolbar in place, before fitting the split panes to its content area.
    static func restore(_ window: NSWindow) {
        let name = MainWindowController.frameAutosaveName
        let hasNativeFrame = window.setFrameUsingName(name)
        window.setFrameAutosaveName(name)
        let fallback = window.screen ?? NSScreen.main ?? NSScreen.screens.first
        guard let entry = UserDefaults.standard.dictionary(forKey: key),
              let display = entry["display"] as? String,
              let screen = NSScreen.screens.first(where: { PlacementScreen.identifier(of: $0) == display }) ?? fallback,
              let left = entry["left"] as? CGFloat, let top = entry["top"] as? CGFloat,
              let width = entry["width"] as? CGFloat, let height = entry["height"] as? CGFloat,
              [left, top, width, height].allSatisfy(\.isFinite), width > 0, height > 0 else {
            if hasNativeFrame, let area = fallback?.visibleFrame {
                window.setFrame(WindowScreenPlacement.pulledInside(window.frame, area), display: false)
            } else {
                window.center()
            }
            return
        }
        let area = screen.visibleFrame
        let proposed = CGRect(x: area.minX + left, y: area.maxY - top - height, width: width, height: height)
        window.setFrame(WindowScreenPlacement.pulledInside(proposed, area), display: false)
    }
}
