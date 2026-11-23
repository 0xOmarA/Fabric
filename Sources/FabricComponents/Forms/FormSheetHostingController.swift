public import AppKit
public import SwiftUI

/// An AppKit host that publishes the current fitting size of a SwiftUI sheet.
open class FormSheetHostingController<Content: View>: NSHostingController<Content> {
    /// The sheet's surface color if the form extends through the title bar.
    private let titleBarFill: (() -> NSColor)?

    /// Hosts the fitted sheet with an optional body-coloured title bar.
    package init(rootView: Content, title: String, titleBarFill: (() -> NSColor)? = nil) {
        self.titleBarFill = titleBarFill
        super.init(rootView: rootView)
        self.title = title
        sizingOptions.insert(.preferredContentSize)
        if titleBarFill != nil {
            safeAreaRegions = []
        }
    }

    /// Hosts are created with their SwiftUI content.
    @available(*, unavailable)
    @MainActor public dynamic required init?(coder: NSCoder) { nil }

    /// The unconstrained size the SwiftUI shell asks for when attached to an AppKit window.
    package var sheetFittingSize: NSSize { sizeThatFits(in: .zero) }

    /// Keeps the AppKit window's title and its accessibility name in step with the form.
    package func nameSheet(_ name: String) {
        title = name
        if isViewLoaded, let window = AppKitFormWindow.containing(view) {
            window.title = name
            SheetNameView.name(window, name)
        }
    }

    /// Matches a custom window's title bar to the sheet surface before it appears.
    public override func viewWillAppear() {
        super.viewWillAppear()
        if let titleBarFill, let window = AppKitFormWindow.containing(view) {
            window.title = title ?? ""
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.backgroundColor = titleBarFill()
        }
    }
}

/// Gives an AppKit window the natural size of a SwiftUI sheet before the first presented layout.
@MainActor
package protocol SwiftUISheetSizing: AnyObject {
    /// The current width and ideal body height.
    var sheetFittingSize: NSSize { get }
}

/// Exposes the preferred sheet size to the native presentation window.
extension FormSheetHostingController: SwiftUISheetSizing {}
