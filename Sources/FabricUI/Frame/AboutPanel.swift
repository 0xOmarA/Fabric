package import AppKit
internal import FabricComponents
internal import FabricStrings

/// Fabric › About Fabric: what AppKit's standard About panel shows (the app's icon, its name, its version with the
/// build, its copyright), in a window Fabric builds. AppKit's own panel (`orderFrontStandardAboutPanel(_:)`) shows
/// centred on the main display before anything could place it; Fabric's is centred on the display the run asks for
/// before it shows (`WindowScreenPlacement.placeCentred(_:)`), as every window of the app is, and with no request it is
/// centred where AppKit centres a window.
///
/// ```swift
/// let about = AboutPanel.window(AboutPanel.Lines(info: Bundle.main.infoDictionary ?? [:]), icon: NSApp.applicationIconImage)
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

    /// Fits the shared bundle identity inside a native closable reference window.
    package static func window(_ lines: Lines, icon: NSImage) -> NSWindow {
        let identity = AboutIdentityView(
            icon: icon, name: lines.name, version: lines.version, copyright: lines.copyright,
            nameFont: FabricFont.AboutWindow.name, detailFont: FabricFont.AboutWindow.detail,
            nameInk: FabricColor.color(.bodyText), detailInk: FabricColor.color(.metaText))
        return ReferenceWindow.make(title: "", content: identity, size: identity.fittedSize, resizable: false)
    }

    /// Centres `window` on the display `screen` asks for (`WindowScreenPlacement.placeCentred(_:)`), then makes it key
    /// and orders it front.
    package static func show(_ window: NSWindow, on screen: WindowScreenPlacement) {
        screen.placeCentred(window)
        window.makeKeyAndOrderFront(nil)
    }
}
