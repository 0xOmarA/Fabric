internal import AppKit
internal import FabricCore
internal import FabricMedia
internal import FabricPresentation
internal import FabricProtocol

/// An item of the Files tab that shows a thumbnail from the media repository: it subscribes when it is configured and
/// gives the subscription back when it is reused or leaves the screen, so a long tab never keeps downloads running
/// for items nobody sees (MEDIA-03). An encrypted room's thumbnails come through the repository's own decryption, the
/// path every thumbnail of the app takes.
class FilesThumbnailItem: NSCollectionViewItem {
    /// The entry shown.
    private(set) var entry: GalleryEntry?
    /// What opening the entry does.
    private var onOpen: () -> Void = {}
    /// The thumbnail's subscription task.
    private let tasks = ModelTasks()
    /// Whether a thumbnail subscription is running (tests).
    var subscribing: Bool {
        tasks.count > 0
    }

    /// Shows `entry`, asking `files` for its thumbnail at `pixels` (an original only up to `limit` bytes); `onOpen` runs
    /// when the person opens the item.
    func show(_ entry: GalleryEntry, pixels: Int, files: any MediaFiles, limit: Int64, onOpen: @escaping () -> Void) {
        loadViewIfNeeded()
        tasks.cancelAll()
        self.entry = entry
        self.onOpen = onOpen
        view.setAccessibilityLabel(entry.spokenDescription)
        guard let target = try? TargetPixels(pixels), case .request(let request) = GalleryMediaRequests.thumbnail(of: entry, pixels: target, automaticLimit: limit)
        else {
            return
        }
        tasks.spawn { [weak self] in
            let subscription = await files.subscribe(request, for: MediaConsumer())
            for await state in subscription.states {
                if case .ready(.still(let decoded)) = state {
                    self?.thumbnailArrived(decoded.image, for: entry.id)
                }
            }
            await files.release(subscription)
        }
    }

    /// Draws a decoded thumbnail unless the item has moved on to another entry.
    private func thumbnailArrived(_ image: CGImage, for id: EventId) {
        guard entry?.id == id else {
            return
        }
        draw(image)
    }

    /// Draws `image`; each kind of item places it its own way.
    func draw(_ image: CGImage) {}

    /// Gives the thumbnail subscription back.
    func stopThumbnail() {
        tasks.cancelAll()
    }

    /// Gives the thumbnail subscription back when the item is reused.
    override func prepareForReuse() {
        super.prepareForReuse()
        tasks.cancelAll()
        entry = nil
    }

    /// Opens the entry shown.
    func open() {
        guard entry != nil else {
            return
        }
        onOpen()
    }
}

/// A square tile of Photos & Videos: the thumbnail filling the square (radius 8, a 1 pt `hairline` edge), or the
/// kind's symbol while there is nothing small enough to fetch.
final class FilesTileItem: FilesThumbnailItem {
    /// The identifier the grid registers the class under.
    static let identifier = NSUserInterfaceItemIdentifier("FilesTileItem")
    /// The decode size: a 160 pt tile at 2x.
    static let thumbnailPixels = 320

    /// The square.
    private let square = NSView()
    /// The kind's symbol.
    private let symbol = NSImageView()

    /// Builds the square.
    override func loadView() {
        let root = FilesItemView()
        root.owner = self
        square.wantsLayer = true
        square.layer?.cornerRadius = 8
        square.layer?.masksToBounds = true
        square.layer?.borderWidth = 1
        square.layer?.contentsGravity = .resizeAspectFill
        symbol.imageScaling = .scaleProportionallyDown
        symbol.contentTintColor = FabricColor.color(.metaText)
        symbol.hideFromVoiceOver()
        square.addSubview(symbol)
        root.addSubview(square)
        view = root
        refreshColours()
    }

    /// Shows `entry`.
    func configure(_ entry: GalleryEntry, files: any MediaFiles, limit: Int64, onOpen: @escaping () -> Void) {
        loadViewIfNeeded()
        square.layer?.contents = nil
        symbol.isHidden = false
        symbol.image = FabricSymbol.image(SymbolUse(entry.kind == .video ? .filmFill : .photoFill, 24))
        show(entry, pixels: Self.thumbnailPixels, files: files, limit: limit, onOpen: onOpen)
    }

    /// Fills the square with the thumbnail.
    override func draw(_ image: CGImage) {
        square.layer?.contents = image
        symbol.isHidden = true
    }

    /// Places the square and the symbol.
    override func viewDidLayout() {
        super.viewDidLayout()
        square.frame = view.bounds
        symbol.frame = view.bounds.insetBy(dx: view.bounds.width / 3, dy: view.bounds.height / 3)
    }

    /// The square's fill and edge.
    func refreshColours() {
        square.layer?.backgroundColor = FabricColor.color(.tileFill).cgColor
        square.layer?.borderColor = FabricColor.color(.hairline).cgColor
    }
}

/// A 56 pt row of Documents: a 36 pt thumbnail (radius 6), 12 pt, the name in 14 pt Semibold on one line truncated
/// in the middle with the full name as its tooltip, and "Ava Chen · Oct 12" in 12 pt `metaText`.
///
/// The thumbnail is the message's own thumbnail when it carries one, decrypted through the repository as every
/// thumbnail is, and otherwise the document glyph on a `tileFill` tile, as search's document rows draw it: a file is
/// never downloaded to draw its row.
final class FilesDocumentItem: FilesThumbnailItem {
    /// The identifier the grid registers the class under.
    static let identifier = NSUserInterfaceItemIdentifier("FilesDocumentItem")
    /// The decode size: a 36 pt thumbnail at 2x.
    static let thumbnailPixels = 72

    /// The thumbnail.
    private let thumbnail = NSView()
    /// The document glyph shown until (and unless) the message's own thumbnail arrives.
    private let glyph = NSImageView()
    /// The name.
    let nameLabel = NSTextField(labelWithString: "")
    /// The second line.
    let lineLabel = NSTextField(labelWithString: "")

    /// Builds the row.
    override func loadView() {
        let root = FilesItemView()
        root.owner = self
        thumbnail.wantsLayer = true
        thumbnail.layer?.cornerRadius = 6
        thumbnail.layer?.masksToBounds = true
        thumbnail.layer?.contentsGravity = .resizeAspectFill
        thumbnail.layer?.backgroundColor = FabricColor.color(.tileFill).cgColor
        glyph.image = FabricSymbol.image(SymbolUse(.docFill, 16))
        glyph.contentTintColor = FabricColor.color(.metaText)
        glyph.hideFromVoiceOver()
        thumbnail.addSubview(glyph)
        nameLabel.font = FabricFont.font(size: 14, weight: .semibold, design: .standard)
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.maximumNumberOfLines = 1
        nameLabel.textColor = FabricColor.color(.nameText)
        lineLabel.font = FabricFont.font(size: 12, weight: .regular, design: .standard)
        lineLabel.textColor = FabricColor.color(.metaText)
        lineLabel.lineBreakMode = .byTruncatingTail
        for label in [nameLabel, lineLabel] {
            label.hideFromVoiceOver()
        }
        for subview in [thumbnail, nameLabel, lineLabel] {
            root.addSubview(subview)
        }
        view = root
    }

    /// Shows `entry`, shared on `day`.
    func configure(_ entry: GalleryEntry, day: String, files: any MediaFiles, limit: Int64, onOpen: @escaping () -> Void) {
        loadViewIfNeeded()
        let name = entry.name.revealForDisplay()
        nameLabel.stringValue = name
        nameLabel.toolTip = name
        let sender: String =
            switch entry.sender {
            case .named(let named): named.revealForDisplay()
            case .userId(let user): user.rawValue
            }
        lineLabel.stringValue = MediaStrings.documentLine(sender: sender, day: day)
        thumbnail.layer?.contents = nil
        glyph.isHidden = false
        show(entry, pixels: Self.thumbnailPixels, files: files, limit: limit, onOpen: onOpen)
    }

    /// Shows the message's own thumbnail.
    override func draw(_ image: CGImage) {
        thumbnail.layer?.contents = image
        glyph.isHidden = true
    }

    /// Places the thumbnail and the two lines.
    override func viewDidLayout() {
        super.viewDidLayout()
        let height = view.bounds.height
        thumbnail.frame = CGRect(x: 0, y: (height - 36) / 2, width: 36, height: 36)
        glyph.frame = CGRect(x: 9, y: 8, width: 18, height: 20)
        let x = thumbnail.frame.maxX + 12
        let width = max(view.bounds.width - x, 0)
        nameLabel.frame = CGRect(x: x, y: height / 2 - 19, width: width, height: 18)
        lineLabel.frame = CGRect(x: x, y: height / 2 + 1, width: width, height: 16)
    }
}

/// An item's root view: top-left coordinates, opens the entry on a double click and as the accessibility press, and
/// reads as one button.
private final class FilesItemView: NSView {
    /// The item this view belongs to.
    weak var owner: FilesThumbnailItem?

    /// Installs the double click and the accessibility behaviour.
    override init(frame: NSRect) {
        super.init(frame: frame)
        let click = NSClickGestureRecognizer(target: self, action: #selector(doubleClicked))
        click.numberOfClicksRequired = 2
        addGestureRecognizer(click)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override var isFlipped: Bool {
        true
    }

    /// Opens the entry.
    @objc private func doubleClicked() {
        owner?.open()
    }

    /// The accessibility press opens the entry.
    override func accessibilityPerformPress() -> Bool {
        owner?.open()
        return true
    }
}
