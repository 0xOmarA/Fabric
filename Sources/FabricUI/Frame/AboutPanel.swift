package import AppKit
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

    /// The panel's width in points.
    static let width: CGFloat = 284

    /// A window showing `lines` under `icon`, laid out as the standard About panel: titled and closable, the icon 64 pt
    /// over the name in bold, then the version and the copyright in small text, all centred. It is never released when
    /// it closes, so one window is kept and shown again.
    package static func window(_ lines: Lines, icon: NSImage) -> NSWindow {
        let image = NSImageView(image: icon)
        image.imageScaling = .scaleProportionallyUpOrDown
        image.setContentHuggingPriority(.required, for: .vertical)
        NSLayoutConstraint.activate([image.widthAnchor.constraint(equalToConstant: 64), image.heightAnchor.constraint(equalToConstant: 64)])
        let name = label(lines.name, font: .boldSystemFont(ofSize: NSFont.systemFontSize))
        let texts = [lines.version, lines.copyright].filter { !$0.isEmpty }.map { label($0, font: .systemFont(ofSize: NSFont.smallSystemFontSize)) }
        let stack = NSStackView(views: [image, name] + texts)
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 8
        stack.setCustomSpacing(12, after: image)
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 24, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: 200), styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.title = ""
        window.contentView = stack
        stack.widthAnchor.constraint(equalToConstant: width).isActive = true
        window.setContentSize(stack.fittingSize)
        return window
    }

    /// Centres `window` on the display `screen` asks for (`WindowScreenPlacement.placeCentred(_:)`), then makes it key
    /// and orders it front.
    package static func show(_ window: NSWindow, on screen: WindowScreenPlacement) {
        screen.placeCentred(window)
        window.makeKeyAndOrderFront(nil)
    }

    /// A centred, selectable label of `text` in `font`.
    private static func label(_ text: String, font: NSFont) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = font
        field.alignment = .center
        field.isSelectable = true
        field.preferredMaxLayoutWidth = width - 40
        return field
    }
}
