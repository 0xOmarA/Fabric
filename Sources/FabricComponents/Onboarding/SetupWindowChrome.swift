package import AppKit

/// The native window around the sign-in page before an account is available (DESIGN 3.22.1).
@MainActor
package enum SetupWindowChrome {
    /// Creates the fixed-size setup window with native controls and an accessible title.
    package static func window(
        for page: NSView, title: String, size: CGSize,
        makeWindow: (NSRect, NSWindow.StyleMask) -> NSWindow = { rect, style in
            NSWindow(contentRect: rect, styleMask: style, backing: .buffered, defer: true)
        }
    ) -> NSWindow {
        let window = makeWindow(NSRect(origin: .zero, size: size), [.titled, .closable, .miniaturizable, .fullSizeContentView])
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.autorecalculatesKeyViewLoop = true
        window.standardWindowButton(.zoomButton)?.isEnabled = false
        window.contentView = page
        window.title = title
        return window
    }
}

/// The window layouts that display one complete setup page at a time.
@MainActor
package enum SetupPageHost {
    /// Builds the empty surface before the window lays out the form.
    package static func container() -> NSView {
        let host = NSView(frame: NSRect(origin: .zero, size: SetupPageMetrics.containerSize))
        host.wantsLayer = true
        host.layer?.masksToBounds = true
        return host
    }

    /// Fits the attached form to the container on every resize.
    package static func fill(_ form: NSView?, in container: NSView) {
        form?.frame = container.bounds
    }

    /// Makes a native page the controller's only view, optionally publishing its preferred window size.
    package static func install(_ page: NSView, in controller: NSViewController, size: CGSize? = nil) {
        controller.view = page
        if let size {
            controller.preferredContentSize = size
        }
    }

    /// Fits the Add Account form inside its parent with room to see the existing window behind it.
    package static func addAccountSize(in available: CGSize, width: CGFloat) -> CGSize {
        let height = max(0, available.height - SetupPageMetrics.columnMargin)
        return CGSize(width: min(available.width, width), height: min(SetupPageMetrics.containerSize.height, height))
    }

    /// Fits the sheet to its requested width and laid-out height, excluding the native frame.
    package static func sheetSize(
        for page: NSView, width: CGFloat, measuringAt height: CGFloat, neededHeight: () -> CGFloat
    ) -> CGSize {
        page.frame = NSRect(x: 0, y: 0, width: width, height: height)
        page.layoutSubtreeIfNeeded()
        return CGSize(width: width, height: neededHeight().rounded(.up))
    }
}
