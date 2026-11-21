package import AppKit
package import SwiftUI

/// An AppKit host that publishes the current fitting size of a SwiftUI sheet.
package class FormSheetHostingController<Content: View>: NSHostingController<Content>, SwiftUISheetSizing {
    /// Whether the host draws its sheet surface up through the hidden title bar.
    private let drawsTitleBar: Bool

    /// Hosts content titled `title`, with a custom title bar for report and conversation activity.
    init(rootView: Content, title: String, drawsTitleBar: Bool = false) {
        self.drawsTitleBar = drawsTitleBar
        super.init(rootView: rootView)
        self.title = title
        sizingOptions.insert(.preferredContentSize)
        if drawsTitleBar {
            safeAreaRegions = []
        }
    }

    /// Hosts are created with their SwiftUI content.
    @available(*, unavailable)
    @MainActor package dynamic required init?(coder: NSCoder) { nil }

    /// The unconstrained size the SwiftUI shell asks for when attached to an AppKit window.
    var sheetFittingSize: NSSize { sizeThatFits(in: .zero) }

    /// Keeps the AppKit window's title and its accessibility name in step with the form.
    func nameSheet(_ name: String) {
        title = name
        if isViewLoaded, let window = view.window ?? FormKit.window(of: view) {
            window.title = name
            SheetWindow.name(window, name)
        }
    }

    /// Matches a custom window's title bar to the sheet surface before it appears.
    package override func viewWillAppear() {
        super.viewWillAppear()
        if drawsTitleBar, let window = FormKit.window(of: view) {
            window.title = title ?? ""
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.backgroundColor = FabricColor.color(.cardBackground)
        }
    }
}

/// Gives an AppKit window the natural size of a SwiftUI sheet before the first presented layout.
@MainActor
protocol SwiftUISheetSizing: AnyObject {
    /// The current width and ideal body height.
    var sheetFittingSize: NSSize { get }
}
