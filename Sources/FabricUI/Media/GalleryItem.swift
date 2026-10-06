package import AppKit
internal import FabricCore
internal import FabricMedia
internal import FabricPresentation

/// One cell of the gallery: the thumbnail or the kind's symbol, the file name, and a spoken description.
///
/// A cell asks the media repository for its thumbnail when it is configured and gives the subscription back when
/// it is reused or leaves the screen, so scrolling through a long gallery never keeps downloads running for rows
/// nobody sees (MEDIA-03). The cell is one accessibility element whose label reads the kind, the name, the sender
/// and the time, and whose press action opens the file.
final class GalleryItem: NSCollectionViewItem {
    /// The identifier the collection view registers the cell class under.
    static let identifier = NSUserInterfaceItemIdentifier("GalleryItem")

    /// The picture.
    private let picture = NSImageView()
    /// The name under the picture.
    private let nameLabel = NSTextField(labelWithString: "")
    /// The entry shown.
    private(set) var entry: GalleryEntry?
    /// What opening the entry does.
    private var onOpen: (GalleryEntry) -> Void = { _ in }
    /// The thumbnail's subscription task.
    private let tasks = ModelTasks()

    /// Builds the cell's views.
    override func loadView() {
        let root = GalleryItemView()
        root.owner = self
        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.translatesAutoresizingMaskIntoConstraints = false
        picture.setAccessibilityElement(false)
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.alignment = .center
        nameLabel.font = .systemFont(ofSize: 11)
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.setAccessibilityElement(false)
        root.addSubview(picture)
        root.addSubview(nameLabel)
        NSLayoutConstraint.activate([
            picture.topAnchor.constraint(equalTo: root.topAnchor, constant: 6),
            picture.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 6),
            picture.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -6),
            picture.heightAnchor.constraint(equalToConstant: 100),
            nameLabel.topAnchor.constraint(equalTo: picture.bottomAnchor, constant: 4),
            nameLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 6),
            nameLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -6),
        ])
        view = root
    }

    /// Shows `entry`; `files` provides the thumbnail and `onOpen` runs when the user opens the cell.
    func configure(_ entry: GalleryEntry, files: any MediaFiles, onOpen: @escaping (GalleryEntry) -> Void) {
        loadViewIfNeeded()
        self.entry = entry
        self.onOpen = onOpen
        let name = entry.name.revealForDisplay()
        nameLabel.stringValue = name
        picture.image = Self.symbol(of: entry.kind)
        view.setAccessibilityLabel(Self.description(of: entry))
        guard let pixels = try? TargetPixels(Self.thumbnailSide),
            case .request(let request) = GalleryMediaRequests.thumbnail(of: entry, pixels: pixels)
        else {
            return
        }
        tasks.spawn { [weak self] in
            let subscription = await files.subscribe(request, for: MediaConsumer())
            for await state in subscription.states {
                if case .ready(.still(let decoded)) = state {
                    self?.show(decoded.image, for: entry.id)
                }
            }
            await files.release(subscription)
        }
    }

    /// Gives the thumbnail subscription back when the cell is reused.
    override func prepareForReuse() {
        super.prepareForReuse()
        tasks.cancelAll()
        entry = nil
    }

    /// Opens the entry shown.
    func open() {
        guard let entry else {
            return
        }
        onOpen(entry)
    }

    /// Draws a decoded thumbnail unless the cell has moved on to another entry.
    private func show(_ image: CGImage, for id: EventId) {
        guard entry?.id == id else {
            return
        }
        picture.image = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }

    /// The decode size of a thumbnail in pixels: the cell's 100-point picture at 2x.
    private static let thumbnailSide = 200

    /// The symbol that stands for a kind.
    private static func symbol(of kind: MediaKind) -> NSImage? {
        let name: String =
            switch kind {
            case .image, .sticker: "photo"
            case .video: "film"
            case .audio: "waveform"
            case .file: "doc"
            }
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)
    }

    /// What a screen reader says for an entry: the kind, the name, the sender and the time.
    static func description(of entry: GalleryEntry) -> String {
        let kind: String =
            switch entry.kind {
            case .image, .sticker: MediaStrings.kindImage
            case .video: MediaStrings.kindVideo
            case .audio: MediaStrings.kindAudio
            case .file: MediaStrings.kindFile
            }
        let sender: String =
            switch entry.sender {
            case .named(let name): name.revealForDisplay()
            case .userId(let user): user.rawValue
            }
        return [kind, entry.name.revealForDisplay(), sender, entry.time].joined(separator: ", ")
    }
}

/// The cell's root view: opens the entry on a double click and as the accessibility press action.
private final class GalleryItemView: NSView {
    /// The cell this view belongs to.
    weak var owner: GalleryItem?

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
