package import AppKit
internal import FabricComponents
internal import SwiftUI

/// A centered utility dialog with the same title and close control as Preferences.
package enum ReferenceDialog {
    /// Wraps reference content in a sheet that stays with the invoking window.
    package static func make(title: String, body: NSViewController, size: CGSize) -> SheetWindow {
        let window = SheetWindow(contentRect: CGRect(origin: .zero, size: size),
                                 styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: true)
        window.centeredSize = size
        window.title = title
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isReleasedWhenClosed = false
        SettingsWindowLayout.hideWindowButtons(of: window)
        let container = NSViewController()
        let root = WindowFieldSurface.windowRoot(frame: CGRect(origin: .zero, size: size)) { appearance in
            FabricColor.resolved(.cardBackground, in: DesignAppearance(appearance)).color
        }
        let header = NSHostingView(rootView: SettingsModalHeader(title: title, close: { [weak window] in window?.performClose(nil) }))
        header.sizingOptions = []
        container.view = root
        container.addChild(body)
        SettingsWindowLayout.installTitle(header, above: body.view, in: root)
        window.contentViewController = container
        return window
    }

    /// Wraps native view content in the same dialog.
    package static func make(title: String, content: NSView, size: CGSize) -> SheetWindow {
        let body = NSViewController()
        body.view = content
        return make(title: title, body: body, size: size)
    }
}
