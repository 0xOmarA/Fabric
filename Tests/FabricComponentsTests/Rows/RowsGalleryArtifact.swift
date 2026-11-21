import AppKit
import FabricComponents
import Testing

/// Exports the same bitmaps that the Rows galleries assert when a review directory is supplied.
@MainActor
enum RowsGalleryArtifact {
    /// Writes a specimen and appearance without changing ordinary test runs.
    static func write(_ bitmap: NSBitmapImageRep, named specimen: String, appearance: ComponentGalleryAppearance) throws {
        guard let location = ProcessInfo.processInfo.environment["FABRIC_ROWS_GALLERY_DIR"] else { return }
        let directory = URL(filePath: location, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: directory.appending(path: "\(specimen)-\(appearance).png"), options: .atomic)
    }
}
