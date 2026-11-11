package import AppKit
package import SwiftUI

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

    /// The window the reader's view is in, nil while it is in none (found among the app's windows, `FormKit.window(of:)`:
    /// a view's own `window` is an unowned reference).
    package var window: NSWindow? {
        view.flatMap(FormKit.window(of:))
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
