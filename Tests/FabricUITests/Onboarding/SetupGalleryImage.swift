import AppKit
import Foundation
import Testing

/// Persists selected offscreen component states when the review job requests pictures.
@MainActor
enum SetupGalleryImage {
    /// Writes this appearance without creating a window or moving focus.
    static func write(_ bitmap: NSBitmapImageRep, named name: String) throws {
        guard let directory = ProcessInfo.processInfo.environment["FABRIC_SIGN_IN_GALLERY"] else {
            return
        }
        let path = URL(fileURLWithPath: directory, isDirectory: true).appending(path: "\(name).png")
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: path, options: .atomic)
    }
}
