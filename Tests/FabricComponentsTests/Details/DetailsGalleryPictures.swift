import AppKit
import FabricComponents
import Foundation
import Testing

/// Writes the Details gallery's offscreen pictures when a local review requests them.
@MainActor
enum DetailsGalleryPictures {
    /// Uses a fixed light or dark role when the test creates its views outside the drawing appearance.
    static func palette(_ appearance: ComponentGalleryAppearance) -> (card: NSColor, ink: NSColor, rule: NSColor) {
        switch appearance {
        case .light, .increasedLight:
            return (.white, .black, NSColor(white: 0.80, alpha: 1))
        case .dark, .increasedDark:
            return (NSColor(white: 0.12, alpha: 1), .white, NSColor(white: 0.31, alpha: 1))
        }
    }

    /// Gives transparent header and notice samples the card they use in the app.
    static func card(_ child: NSView, size: CGSize, appearance: ComponentGalleryAppearance) -> NSView {
        let bounds = CGRect(origin: .zero, size: size)
        let backing = NSView(frame: bounds)
        backing.wantsLayer = true
        backing.layer?.backgroundColor = palette(appearance).card.cgColor
        child.frame = bounds
        backing.addSubview(child)
        return backing
    }

    /// A native unbordered link or symbol users can read in an offscreen gallery.
    static func button(_ text: String, ink: NSColor) -> NSButton {
        let button = NSButton(title: text, target: nil, action: nil)
        button.isBordered = false
        button.attributedTitle = NSAttributedString(string: text, attributes: [.foregroundColor: ink, .font: NSFont.systemFont(ofSize: 13)])
        return button
    }

    /// Saves the state and its native appearance under a unique name for visual review.
    static func write(_ bitmap: NSBitmapImageRep, named state: String, appearance: ComponentGalleryAppearance) throws {
        guard let output = ProcessInfo.processInfo.environment["DETAILS_GALLERY_PICTURES"], !output.isEmpty else { return }
        let folder = URL(filePath: output, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "\(state)-\(appearance).png", directoryHint: .notDirectory)
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: file, options: .atomic)
    }
}
