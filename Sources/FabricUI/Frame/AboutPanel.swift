package import AppKit
internal import FabricComponents
internal import FabricStrings

/// Fabric's About dialog and the acknowledgements dialog it opens.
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

    /// Fits the shared bundle identity above the link whose notices `present` attaches.
    package static func window(
        _ lines: Lines, icon: NSImage, updates: (() -> Void)? = nil, present: @escaping @MainActor (SheetWindow) -> Void
    ) -> SheetWindow {
        let opener = AboutAcknowledgementsOpener(present: present, updates: updates)
        let link = ContentLinkButton(title: L10n.aboutAcknowledgements(), font: FabricFont.AboutWindow.detail)
        link.target = opener
        link.action = #selector(AboutAcknowledgementsOpener.open(_:))
        let actions: NSView
        if updates != nil {
            let updateLink = ContentLinkButton(title: L10n.aboutSoftwareUpdates(), font: FabricFont.AboutWindow.detail)
            updateLink.target = opener
            updateLink.action = #selector(AboutAcknowledgementsOpener.openUpdates(_:))
            let links = NSStackView(views: [link, updateLink])
            links.orientation = .vertical
            links.alignment = .centerX
            actions = links
        } else {
            actions = link
        }
        let identity = AboutIdentityView(
            icon: icon, name: lines.name, version: lines.version, copyright: lines.copyright,
            nameFont: FabricFont.AboutWindow.name, detailFont: FabricFont.AboutWindow.detail,
            nameInk: FabricColor.color(.bodyText), detailInk: FabricColor.color(.metaText), accessory: actions)
        let size = CGSize(width: identity.fittedSize.width + 64, height: identity.fittedSize.height + SettingsWindowMetrics.headerHeight)
        let window = ReferenceDialog.make(title: L10n.menuAbout(), content: identity, size: size)
        openers[ObjectIdentifier(window)] = opener
        return window
    }

    /// The opener of each About window's acknowledgements, kept while its window is (a link holds its target weakly).
    private static var openers: [ObjectIdentifier: AboutAcknowledgementsOpener] = [:]

    /// The acknowledgements window `about`'s link opened, if it did (tests read it back).
    package static func acknowledgements(of about: NSWindow) -> SheetWindow? {
        openers[ObjectIdentifier(about)]?.window
    }
}

/// Opens the acknowledgements: a read-only, selectable text window titled Acknowledgements, made once and shown again
/// on later presses.
@MainActor
final class AboutAcknowledgementsOpener: NSObject {
    /// Shows the window.
    private let present: @MainActor (SheetWindow) -> Void
    /// The window, once opened.
    private(set) var window: SheetWindow?

    /// An opener whose window `present` shows.
    private let updates: (() -> Void)?

    init(present: @escaping @MainActor (SheetWindow) -> Void, updates: (() -> Void)?) {
        self.present = present
        self.updates = updates
    }

    @objc func openUpdates(_ sender: Any?) { updates?() }

    /// Acknowledgements… was pressed.
    @objc func open(_ sender: Any?) {
        let shown = window ?? Self.make()
        window = shown
        present(shown)
    }

    /// The window of the notices.
    private static func make() -> SheetWindow {
        let title = L10n.aboutAcknowledgementsTitle()
        let size = ReferenceWindow.sourceSize
        let inset = NSSize(width: SettingsWindowMetrics.leadingInset, height: SettingsWindowMetrics.top)
        let text = ReferenceTextView(text: AboutAcknowledgements.text, title: title, font: FabricFont.AboutWindow.detail, size: size, inset: inset)
        return ReferenceDialog.make(title: title, content: text, size: size)
    }
}
