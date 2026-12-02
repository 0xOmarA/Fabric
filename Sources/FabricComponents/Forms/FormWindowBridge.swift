package import AppKit
package import SwiftUI

/// Resolves the native window that owns an AppKit view.
@MainActor
package enum AppKitFormWindow {
    /// The window showing this view, including a view used as a SwiftUI window anchor.
    package static func containing(_ view: NSView) -> NSWindow? {
        NSApp?.windows.lazy.compactMap { containing(view, in: $0) }.first
    }

    /// AppKit can omit an attached sheet from the application's window list.
    private static func containing(_ view: NSView, in window: NSWindow) -> NSWindow? {
        if let content = window.contentView, view.isDescendant(of: content) { return window }
        return window.sheets.lazy.compactMap { containing(view, in: $0) }.first
    }
}

/// The window a SwiftUI view is in, for the AppKit work it hands on that belongs to that window: an open or save panel
/// runs as a sheet on it (`FilePanels`), so it shows where the window is. SwiftUI gives a button's action no window, so
/// a plain view of its own, put behind the SwiftUI view (`HostWindowReader`), notes itself here, and the window is read
/// from it when it is asked for.
///
/// ```swift
/// @State private var host = HostWindow()
/// Button("Choose File…") { chooser.chooseImportSource(on: host.window) { file = $0 } }
///     .background(HostWindowReader(host: host))
/// ```
package final class HostWindow {
    /// The reader's view, while SwiftUI keeps it.
    fileprivate weak var view: NSView?

    /// Nothing read yet.
    package init() {}

    /// The current window, found through ownership while the view belongs to it.
    package var window: NSWindow? {
        view.flatMap(AppKitFormWindow.containing)
    }
}

/// An empty view behind a SwiftUI view that notes itself in `host`, so `host` reads the window the view is in.
package struct HostWindowReader: NSViewRepresentable {
    /// Where the view notes itself.
    let host: HostWindow

    /// A reader for `host`.
    package init(host: HostWindow) {
        self.host = host
    }

    /// The empty view, noted in `host`.
    package func makeNSView(context: Context) -> NSView {
        let view = NSView()
        host.view = view
        return view
    }

    /// Notes the view again, should SwiftUI hand the reader another host.
    package func updateNSView(_ nsView: NSView, context: Context) {
        host.view = nsView
    }
}

/// Lets a SwiftUI form give its native window to platform controls.
extension View {
    /// Reads the containing native window without giving the SwiftUI form another visible child.
    package func readFormWindow(_ host: HostWindow) -> some View {
        background(HostWindowReader(host: host))
    }
}
