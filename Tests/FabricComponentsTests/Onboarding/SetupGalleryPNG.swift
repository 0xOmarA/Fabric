import AppKit
import Foundation
import Testing

/// Writes offscreen setup examples to the gallery job's output folder.
@MainActor
enum SetupGalleryPNG {
    /// Persists the bitmap when a gallery output folder is supplied.
    static func write(_ image: NSBitmapImageRep, name: String) throws {
        guard let directory = ProcessInfo.processInfo.environment["FABRIC_SIGN_IN_GALLERY"] else {
            return
        }
        let file = URL(fileURLWithPath: directory, isDirectory: true).appending(path: "\(name).png")
        let png = try #require(image.representation(using: .png, properties: [:]))
        try png.write(to: file, options: .atomic)
    }
}
