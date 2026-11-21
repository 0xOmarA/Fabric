import AppKit
import Foundation
import Testing

/// Saves picture evidence when a gallery run supplies a destination.
@MainActor
enum FrameGalleryPicture {
    /// Writes the rendered PNG into the gallery run's own directory.
    static func write(_ bitmap: NSBitmapImageRep, named name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["FABRIC_FRAME_GALLERY_DIRECTORY"] else {
            return
        }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: directory.appendingPathComponent(name).appendingPathExtension("png"))
    }
}
