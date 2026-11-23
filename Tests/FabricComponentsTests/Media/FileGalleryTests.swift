import AppKit
import CoreImage
import FabricComponents
import Testing

/// Files cards preserve the reading measure and current position during input and resize.
@MainActor
@Suite(.serialized)
struct FileGalleryTests {
    /// A document's filename and metadata do not shrink when the current actions appear.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func documentMeasureSurvivesActionVisibility(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let dark = appearance == .dark || appearance == .increasedDark
        let bar = FilesActionBar(label: "File actions") { _ in .separatorColor }
        let commands = [("Save", "square.and.arrow.down"), ("Forward", "arrowshape.turn.up.right"),
                        ("Show in Conversation", "info.circle"), ("More", "ellipsis")]
        bar.showControls(commands.map { name, symbol in
            let button = ActionButtonView()
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: name)
            button.isBordered = false
            button.contentTintColor = .labelColor
            return button
        })
        let card = FileDocumentRow(nameFont: .boldSystemFont(ofSize: 14), metaFont: .systemFont(ofSize: 12),
                                   symbol: NSImage(systemSymbolName: "doc.fill", accessibilityDescription: nil),
                                   actions: bar, actionHeight: FilesActionBar.height, actionWidth: { bar.width },
                                   reservedActionWidth: FilesActionBar.width(for: 4)) { _ in
            DocumentCardColours(fill: dark ? .darkGray : .white, edge: .gray, focus: .blue,
                                selected: dark ? .black : .lightGray, hover: dark ? .black : .lightGray,
                                thumbnail: dark ? .black : .lightGray, name: dark ? .white : .black, metadata: dark ? .lightGray : .darkGray)
        }
        let eighth = "Paper archive notebook 08 with revised margins and heading sizes.txt"
        let ninth = "Paper archive notebook 09 with revised margins and heading sizes.txt"
        card.show(name: eighth, metadata: "Aster · Today")
        let size = CGSize(width: 320, height: 56)

        // Act
        let frames = try [false, true].map { shown in
            bar.isHidden = !shown
            card.showSelection(shown, focused: shown, hovered: shown)
            let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in card })
            try Self.write(bitmap, name: shown ? "document-actions" : "document-rest", appearance: appearance)
            return (name: card.nameLabel.frame, meta: card.lineLabel.frame, bar: bar.frame,
                    image: bitmap.representation(using: .png, properties: [:]))
        }
        card.show(name: ninth, metadata: "Aster · Today")
        let neighbor = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in card })
        try Self.write(neighbor, name: "document-neighbor", appearance: appearance)

        // Assert
        #expect(frames.first?.name == frames.last?.name)
        #expect(frames.first?.meta == frames.last?.meta)
        let shown = try #require(frames.last)
        #expect(shown.bar.width == 136 && shown.bar.height == 40)
        #expect(shown.bar.minX - shown.name.maxX == 8)
        #expect(shown.name.height == 36 && shown.meta.minY > shown.name.maxY && shown.meta.width > 0)
        #expect(card.nameLabel.maximumNumberOfLines == 2 && card.nameLabel.toolTip == ninth)
        #expect(shown.image != neighbor.representation(using: .png, properties: [:]))
    }

    /// The four visible inputs of the tile: missing photo, photo, playable video and unavailable video.
    enum Preview: CaseIterable, Sendable {
        /// A photo at its waiting or failed placeholder.
        case missingPhoto
        /// The thumbnail has arrived.
        case photo
        /// The file can open in the media viewer.
        case playableVideo
        /// The advertised video has no source the viewer can open.
        case unavailableVideo
    }

    /// The video affordance is shown only when the current item can be opened.
    @Test(arguments: Preview.allCases, ComponentGalleryAppearance.allCases)
    func previewShowsOnlyItsAuthorizedPlayMark(_ example: Preview, _ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let playSymbol = NSImage(systemSymbolName: "play.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: VideoPlayMarkView.glyphSize, weight: .semibold))
        let play = VideoPlayMarkView(frame: .zero, image: playSymbol) { _ in (NSColor(white: 0, alpha: 0.72), .white) }
        let bar = FilesActionBar(label: "File actions") { _ in .separatorColor }
        bar.isHidden = true
        let dark = appearance == .dark || appearance == .increasedDark
        let increased = appearance.increasedContrast
        let tile = FilePreviewTile(play: play, placePlay: play.placePlayCircle, actions: bar, actionHeight: FilesActionBar.height,
                                   actionWidth: { bar.width }) { _ in
            let background = NSColor(white: dark ? 0.2 : 0.93, alpha: 1)
            let mark = NSColor(white: dark ? (increased ? 0.77 : 0.67) : (increased ? 0.27 : 0.38), alpha: 1)
            return (background, mark, .separatorColor, mark, .controlAccentColor)
        }
        let size = CGSize(width: 120, height: 120)
        let frame = CGRect(origin: .zero, size: size)
        let white = CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: frame)
        let thumbnail = try #require(CIContext(options: [.useSoftwareRenderer: true]).createCGImage(white, from: frame))

        // Act
        let symbol = example == .unavailableVideo ? "film.fill" : "photo.fill"
        tile.showPlaceholder(NSImage(systemSymbolName: symbol, accessibilityDescription: nil), playable: example == .playableVideo)
        if example == .photo { tile.showThumbnail(thumbnail) }
        tile.showSelection(example == .photo, focused: example == .photo)
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in tile })
        try Self.write(bitmap, name: "file-preview-\(example)", appearance: appearance)

        // Assert
        #expect(play.frame == CGRect(x: 38, y: 38, width: 44, height: 44))
        #expect(play.isHidden == (example != .playableVideo))
        #expect(tile.edgeWidth == (example == .photo ? 1.5 : 1))
    }

    /// Writes the visual review image when the caller names a gallery directory.
    private static func write(_ bitmap: NSBitmapImageRep, name: String, appearance: ComponentGalleryAppearance) throws {
        guard let directory = ProcessInfo.processInfo.environment["FABRIC_CALLS_GALLERY"] else { return }
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        let file = "\(name)-\(appearance.appearance.rawValue).png"
        try png.write(to: URL(filePath: directory, directoryHint: .isDirectory).appending(path: file))
    }
}
