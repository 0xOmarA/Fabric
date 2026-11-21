import AppKit
import FabricComponents
import Foundation
import Testing

/// Writes the Details gallery's offscreen pictures when a local review requests them.
@MainActor
enum DetailsGalleryPictures {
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
