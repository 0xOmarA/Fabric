import AppKit
import Foundation
import Testing

/// Writes the gallery's offscreen figures when the converter supplies an output folder.
@MainActor
enum MessageGalleryPictures {
    /// An opaque transcript surface or a sample of its quieter glass backdrop.
    static func panel(_ frame: CGRect, fill: NSColor = .windowBackgroundColor, radius: CGFloat = 0, edge: Bool = false) -> NSBox {
        let box = NSBox(frame: frame)
        box.boxType = .custom
        box.fillColor = fill
        box.cornerRadius = radius
        box.borderWidth = edge ? 1 : 0
        box.borderColor = .separatorColor
        return box
    }

    /// Saves one named state in the converter's gallery folder.
    static func save(_ image: NSBitmapImageRep, as name: String) throws {
        guard let directory = ProcessInfo.processInfo.environment["FABRIC_MESSAGE_GALLERY"] else { return }
        let path = URL(fileURLWithPath: directory, isDirectory: true).appendingPathComponent(name + ".png")
        let png = try #require(image.representation(using: .png, properties: [:]))
        try png.write(to: path)
    }
}
