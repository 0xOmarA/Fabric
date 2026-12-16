import AppKit
import Testing

/// The review jobs select galleries independently. A few sheet tests also keep a local copy by default.
@MainActor
struct GalleryOutput {
    private static let environment = ProcessInfo.processInfo.environment

    static let activity = GalleryOutput(environment["FABRIC_ACTIVITY_GALLERY"])
    static let calls = GalleryOutput(environment["FABRIC_CALLS_GALLERY"])
    static let centeredText = GalleryOutput(environment["FABRIC_CENTERED_TEXT_DIR"])
    static let composer = GalleryOutput(environment["FABRIC_COMPONENT_GALLERY"])
    static let design = GalleryOutput(environment["FABRIC_DESIGN_RENDERS"])
    static let details = GalleryOutput(environment["DETAILS_GALLERY_PICTURES"])
    static let frames = GalleryOutput(environment["FABRIC_FRAME_GALLERY_DIRECTORY"])
    static let messages = GalleryOutput(environment["FABRIC_MESSAGE_GALLERY"])
    static let rows = GalleryOutput(environment["FABRIC_ROWS_GALLERY_DIR"])
    static let search = GalleryOutput(environment["FABRIC_SEARCH_PARTS_GALLERY"])
    static let settings = GalleryOutput(environment["FABRIC_COMPONENT_GALLERY_DIR"])
    static let signIn = GalleryOutput(environment["FABRIC_SIGN_IN_GALLERY"])
    static let sync = GalleryOutput(environment["FABRIC_SYNC_GALLERY"])

    static let devices = GalleryOutput(".build/device-gallery")
    static let identity = GalleryOutput(".build/settings-identity-gallery")
    static let localSheets = GalleryOutput(".build/settings-sheet-gallery")
    static let sheets = settings.directory == nil ? localSheets : settings
    static let spaces = GalleryOutput(".build/space-gallery")
    static let verification = GalleryOutput(".build/verification-gallery")

    private let directory: URL?

    private init(_ path: String?) {
        directory = path.flatMap { $0.isEmpty ? nil : URL(filePath: $0, directoryHint: .isDirectory) }
    }

    /// Render even in ordinary test runs so a view that cannot draw fails the test.
    func save(_ view: NSView, as name: String) throws {
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try save(bitmap, as: name)
    }

    func save(_ bitmap: NSBitmapImageRep, as name: String) throws {
        guard let directory else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: directory.appending(path: "\(name).png"), options: .atomic)
    }
}
