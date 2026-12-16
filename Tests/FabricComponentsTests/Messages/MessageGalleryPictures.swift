import AppKit

/// Backgrounds for the transcript gallery.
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
}
