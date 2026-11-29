package import AppKit
internal import FabricComponents
internal import FabricStrings

/// Fabric › About Fabric: what AppKit's standard About panel shows (the app's icon, its name, its version with the
/// build, its copyright), in a window Fabric builds, and Acknowledgements…, which opens the notices of what Fabric ships
/// that others made (C-419). AppKit's own panel (`orderFrontStandardAboutPanel(_:)`) shows centred on the main display
/// before anything could place it; Fabric's is centred on the display the run asks for before it shows
/// (`WindowScreenPlacement.placeCentred(_:)`), as every window of the app is, and with no request it is centred where
/// AppKit centres a window; so is the acknowledgements window.
///
/// ```swift
/// let about = AboutPanel.window(AboutPanel.Lines(info: Bundle.main.infoDictionary ?? [:]), icon: NSApp.applicationIconImage) {
///     AboutPanel.show($0, on: .process)
/// }
/// AboutPanel.show(about, on: .process)
/// ```
@MainActor
package enum AboutPanel {
    /// The panel's texts.
    package struct Lines: Equatable {
        /// The app's name.
        package let name: String
        /// "Version 1.2 (34)".
        package let version: String
        /// The copyright line, empty when the bundle has none.
        package let copyright: String

        /// The texts of a bundle whose info dictionary is `info`.
        package init(info: [String: Any]) {
            name = info["CFBundleName"] as? String ?? "Fabric"
            version = L10n.aboutVersion(version: info["CFBundleShortVersionString"] as? String ?? "", build: info["CFBundleVersion"] as? String ?? "")
            copyright = info["NSHumanReadableCopyright"] as? String ?? ""
        }
    }

    /// Fits the shared bundle identity inside a native closable reference window, Acknowledgements… under its lines,
    /// whose window of notices `present` shows (`show(_:on:)` in the app).
    package static func window(_ lines: Lines, icon: NSImage, present: @escaping @MainActor (NSWindow) -> Void) -> NSWindow {
        let opener = AboutAcknowledgementsOpener(present: present)
        let link = ContentLinkButton(title: L10n.aboutAcknowledgements(), font: FabricFont.AboutWindow.detail)
        link.target = opener
        link.action = #selector(AboutAcknowledgementsOpener.open(_:))
        let identity = AboutIdentityView(
            icon: icon, name: lines.name, version: lines.version, copyright: lines.copyright,
            nameFont: FabricFont.AboutWindow.name, detailFont: FabricFont.AboutWindow.detail,
            nameInk: FabricColor.color(.bodyText), detailInk: FabricColor.color(.metaText), accessory: link)
        let window = ReferenceWindow.make(title: "", content: identity, size: identity.fittedSize, resizable: false)
        openers[ObjectIdentifier(window)] = opener
        return window
    }

    /// The opener of each About window's acknowledgements, kept while its window is (a link holds its target weakly).
    private static var openers: [ObjectIdentifier: AboutAcknowledgementsOpener] = [:]

    /// The acknowledgements window `about`'s link opened, if it did (tests read it back).
    package static func acknowledgements(of about: NSWindow) -> NSWindow? {
        openers[ObjectIdentifier(about)]?.window
    }

    /// Centres `window` on the display `screen` asks for (`WindowScreenPlacement.placeCentred(_:)`), then makes it key
    /// and orders it front.
    package static func show(_ window: NSWindow, on screen: WindowScreenPlacement) {
        screen.placeCentred(window)
        window.makeKeyAndOrderFront(nil)
    }
}

/// Opens the acknowledgements: a read-only, selectable text window titled Acknowledgements, made once and shown again
/// on later presses.
@MainActor
final class AboutAcknowledgementsOpener: NSObject {
    /// Shows the window.
    private let present: @MainActor (NSWindow) -> Void
    /// The window, once opened.
    private(set) var window: NSWindow?

    /// An opener whose window `present` shows.
    init(present: @escaping @MainActor (NSWindow) -> Void) {
        self.present = present
    }

    /// Acknowledgements… was pressed.
    @objc func open(_ sender: Any?) {
        let shown = window ?? Self.make()
        window = shown
        present(shown)
    }

    /// The window of the notices.
    private static func make() -> NSWindow {
        let title = L10n.aboutAcknowledgementsTitle()
        let size = ReferenceWindow.sourceSize
        let text = ReferenceTextView(text: AboutAcknowledgements.text, title: title, font: FabricFont.AboutWindow.detail, size: size)
        return ReferenceWindow.make(title: title, content: text, size: size)
    }
}
