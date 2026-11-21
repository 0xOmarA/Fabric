package import AppKit
package import SwiftUI

/// An AppKit host that publishes the current fitting size of a SwiftUI sheet.
package class FormSheetHostingController<Content: View>: NSHostingController<Content>, SwiftUISheetSizing {
    /// Whether the host draws its sheet surface up through the hidden title bar.
    private let drawsTitleBar: Bool
    /// An observed title for a sheet that learns its subject while it is open.
    private let observedTitle: (() -> String)?
    /// Applies the current title during the next AppKit layout pass.
    private var titleFollower: FormFollower?

    /// Hosts content with an initial title and an optional title that follows its form model.
    init(rootView: Content, title: String, drawsTitleBar: Bool = false, observedTitle: (() -> String)? = nil) {
        self.drawsTitleBar = drawsTitleBar
        self.observedTitle = observedTitle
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

    /// Observes the same name the SwiftUI shell displays.
    package override func viewDidLoad() {
        super.viewDidLoad()
        guard let observedTitle else { return }
        titleFollower = FormFollower(host: view) { [weak self] in
            self?.nameSheet(observedTitle())
        }
        titleFollower?.update()
    }

    /// Updates the native title after the form's observed name changes.
    package override func updateViewConstraints() {
        titleFollower?.update()
        super.updateViewConstraints()
    }

    /// Uses the same name for the controller and its current window.
    private func nameSheet(_ name: String) {
        if title != name { title = name }
        if let window = FormKit.window(of: view), window.title != name {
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
