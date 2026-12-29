internal import AppKit
internal import FabricComponents
internal import FabricCore
internal import FabricMedia
internal import FabricPresentation
internal import FabricTextLayout

/// An item of the Files tab that shows a thumbnail from the media repository: it subscribes when it is configured and
/// gives the subscription back when it is reused or leaves the screen, so a long tab never keeps downloads running
/// for items nobody sees (MEDIA-03). An encrypted room's thumbnails come through the repository's own decryption, the
/// path every thumbnail of the app takes.
class FilesThumbnailItem: FileCardItem {
    private(set) var entry: MediaItem?
    /// A fetch for an original variant is still preparing that same file.
    private(set) var preparingOriginal = false
    /// Refreshes the controls for the current file when preparation changes.
    var originalChanged: () -> Void = {}
    /// AppKit also restores selection when reusing rows, without calling the
    /// collection view's selection delegate.
    var selectionChanged: () -> Void = {}
    /// What opening the entry does.
    private var onOpen: () -> Void = {}
    /// The thumbnail's subscription task.
    private let tasks = ModelTasks()
    /// Whether a thumbnail subscription is running (tests).
    var subscribing: Bool {
        tasks.count > 0
    }
    /// The hover bar, shown while the grid's hover is on this item.
    let bar = FilesItemBar()
    /// Whether the grid holds the keyboard focus, which draws the selected item's edge in `accent`.
    var focused = false {
        didSet {
            if focused != oldValue {
                drawLook()
            }
        }
    }
    /// Whether the item's bar shows: the grid's hover is on the item (its bar or itself), or the keyboard focus is.
    private(set) var hovered = false
    /// Whether the item draws its action bar; a tile does not, as Slack's draws nothing over the picture.
    var showsBar: Bool { true }
    /// The item's menu (⋯ on the bar, a secondary click), built when it opens so it offers what the item can do then.
    var makeMenu: () -> NSMenu? = { nil }
    /// The item's menu actions, which VoiceOver offers as the item's actions.
    var menuActions: () -> [FilesMenuAction] = { [] }
    /// Does one of the item's menu actions.
    var onMenuAction: (FilesMenuAction) -> Void = { _ in }
    /// The element that lists the item to an assistive client, the tab's "Files" group that the
    /// item's view names as its parent.
    weak var listingParent: NSView?

    /// The selection draws the selected look.
    override var isSelected: Bool {
        didSet {
            view.setAccessibilitySelected(isSelected)
            if oldValue != isSelected { selectionChanged() }
            drawLook()
        }
    }

    /// Shows the bar with `actions` and lights the hovered action when the grid's hover `target` is on this item;
    /// hides it otherwise. Nothing is laid out or drawn when the answer for this item did not change; returns whether
    /// the item's look changed (the bar shown or hidden).
    @discardableResult
    func showHover(_ target: FilesHoverTarget?, actions: [FilesItemAction]) -> Bool {
        let on = entry.map { target?.event == $0.id } ?? false
        if bar.actions != actions {
            bar.show(actions)
            view.needsLayout = true
        }
        if on {
            if case .action(_, let action)? = target {
                bar.light(action)
            } else {
                bar.light(nil)
            }
        }
        guard on != hovered else {
            return false
        }
        hovered = on
        bar.isHidden = !on || !showsBar
        if on {
            view.needsLayout = true
        } else {
            bar.light(nil)
        }
        drawLook()
        return true
    }

    /// The bar's action under `point` (window coordinates), while the bar shows.
    func barAction(at point: CGPoint) -> FilesItemAction? {
        guard hovered, !bar.isHidden else {
            return nil
        }
        return bar.action(at: bar.convert(point, from: nil))
    }

    /// Attaches the file's current opening, context menu and accessibility hooks.
    func bind(_ card: FileEntryCard) {
        showCard(card, open: { [weak self] in self?.open() }, menu: { [weak self] in self?.makeMenu() },
                 actions: { [weak self] in self?.customActions() }, parent: { [weak self] in self?.listingParent })
        bar.isHidden = true
    }

    /// Draws the hover and selected looks; each kind of item its own way.
    func drawLook() {}

    /// Shows `entry`, asking `files` for its thumbnail at `pixels` (an original only up to `limit` bytes); `onOpen` runs
    /// when the person opens the item.
    func show(_ entry: MediaItem, pixels: Int, files: any MediaFiles, limit: Int64, onOpen: @escaping () -> Void) {
        loadViewIfNeeded()
        tasks.cancelAll()
        preparingOriginal = false
        self.entry = entry
        self.onOpen = onOpen
        drawsThumbnail = false
        drawnThumbnail = nil
        view.setAccessibilityLabel(entry.spokenDescription)
        view.setAccessibilitySelected(isSelected)
        guard let target = try? TargetPixels(pixels), case .request(let request) = GalleryMediaRequests.thumbnail(of: entry, pixels: target, automaticLimit: limit)
        else {
            return
        }
        tasks.spawn { [weak self] in
            let subscription = await files.subscribe(request, for: MediaConsumer())
            for await state in subscription.states {
                if request.key.variant == .original {
                    self?.followOriginal(state, for: entry.id)
                }
                if case .ready(.still(let decoded)) = state {
                    self?.thumbnailArrived(decoded.image, for: entry.id)
                }
            }
            await files.release(subscription)
        }
    }

    /// Draws a decoded thumbnail unless the item has moved on to another entry.
    func thumbnailArrived(_ image: CGImage, for id: EventId) {
        guard entry?.id == id else {
            return
        }
        draw(image)
        drawnThumbnail = image
        drawsThumbnail = true
    }

    /// Whether the item draws a thumbnail it was given, not its kind's symbol or glyph (tests and renders).
    private(set) var drawsThumbnail = false
    /// The thumbnail the item draws, which the media viewer shows at once while the original loads (DESIGN.md C71).
    private(set) var drawnThumbnail: CGImage?

    /// Draws `image`; each kind of item places it its own way.
    func draw(_ image: CGImage) {}

    /// Gives the thumbnail subscription back.
    func stopThumbnail() {
        tasks.cancelAll()
    }

    /// Reads preparation only while the subscription still belongs to this item.
    private func followOriginal(_ state: MediaFetchState, for event: EventId) {
        guard entry?.id == event, !Task.isCancelled else { return }
        let pending = switch state {
        case .queued, .downloading, .verifying, .decoding: true
        case .idle, .ready, .failed: false
        }
        guard preparingOriginal != pending else { return }
        preparingOriginal = pending
        originalChanged()
    }

    /// Gives the thumbnail subscription back when the item is reused, and drops a hover the item had.
    override func prepareForReuse() {
        super.prepareForReuse()
        tasks.cancelAll()
        preparingOriginal = false
        originalChanged = {}
        selectionChanged = {}
        entry = nil
        hovered = false
        bar.isHidden = true
        bar.light(nil)
        drawLook()
    }

    /// Opens the entry shown.
    func open() {
        guard entry != nil else {
            return
        }
        onOpen()
    }

    /// The item's actions as VoiceOver offers them: the menu's items, each run after the assistive application's call
    /// has been answered, as a timeline row's actions are.
    func customActions() -> [NSAccessibilityCustomAction] {
        guard entry != nil else {
            return []
        }
        return menuActions().map { action in
            NSAccessibilityCustomAction(name: action.name) { [weak self] in
                TimelineMessageElement.afterAnswering { self?.onMenuAction(action) }
                return true
            }
        }
    }
}

/// Binds the grid's visual entry and thumbnail subscription to a reusable preview tile.
final class FilesTileItem: FilesThumbnailItem {
    /// The collection view's registered preview item.
    static let identifier = NSUserInterfaceItemIdentifier("FilesTileItem")
    /// A full tile at twice the logical width.
    static let thumbnailPixels = 416
    /// The rendered tile for the lifetime of this reusable item.
    private lazy var tile: FilePreviewTile = {
        /// The play affordance for a video with a readable source.
        let play = VideoPlayMark()
        /// The actions installed in this tile and measured as the host updates them.
        let actions = bar
        return FilePreviewTile(play: play, placePlay: play.centre, actions: actions, actionHeight: FilesItemBar.height,
                               actionWidth: { actions.width }) {
            /// The system appearance used to resolve the file card.
            let appearance = DesignAppearance($0)
            return (
                FabricColor.resolved(.tileFill, in: appearance).color, FabricColor.resolved(.metaText, in: appearance).color,
                FabricColor.resolved(.hairline, in: appearance).color, FabricColor.resolved(.metaText, in: appearance).color,
                FabricColor.resolved(.accent, in: appearance).color)
        }
    }()

    /// Installs the thumbnail, play mark and context actions together.
    override func loadView() {
        tile.filename.font = FabricFont.font(size: 13, weight: .bold, design: .standard)
        tile.filename.textColor = FabricColor.color(.nameText)
        tile.metadata.font = FabricFont.font(size: FileEntryMetrics.documentMeta, weight: .regular, design: .standard)
        bind(tile)
    }

    /// A tile keeps its actions on a secondary click and in the viewer, with nothing drawn over the picture.
    override var showsBar: Bool { false }

    /// Requests the live thumbnail and supplies the playable-video capability.
    func configure(_ entry: MediaItem, detail: String, files: any MediaFiles, limit: Int64, onOpen: @escaping () -> Void) {
        loadViewIfNeeded()
        let playable: Bool
        if entry.kind == .video, case .request = GalleryMediaRequests.original(of: entry) {
            playable = true
        } else {
            playable = false
        }
        tile.showPlaceholder(FabricSymbol.image(SymbolUse(entry.kind == .video ? .filmFill : .photoFill, FileEntryMetrics.visualGlyph)),
                             playable: playable, name: entry.shownName, detail: detail)
        show(entry, pixels: Self.thumbnailPixels, files: files, limit: limit, onOpen: onOpen)
    }

    /// Updates the tile in place when the repository supplies a thumbnail.
    override func draw(_ image: CGImage) { tile.showThumbnail(image) }

    /// Updates the shared selection and keyboard outline.
    override func drawLook() {
        guard isViewLoaded else { return }
        tile.showSelection(isSelected, focused: focused, hovered: hovered)
    }

    /// The measured selection edge for this item.
    var edgeColour: CGColor? { tile.edgeColour }

    /// The edge's width in the current state.
    var edgeWidth: CGFloat { tile.edgeWidth }
}

/// Binds a document entry and its sender/date line to the shared card.
final class FilesDocumentItem: FilesThumbnailItem {
    /// The collection view's registered document item.
    static let identifier = NSUserInterfaceItemIdentifier("FilesDocumentItem")
    /// A 36 pt preview decoded at the standard backing scale.
    static let thumbnailPixels = 72
    /// The measured document layout and interaction states.
    private lazy var row: FileDocumentRow = {
        /// The actions installed in this row and measured as the host updates them.
        let actions = bar
        return FileDocumentRow(
            nameFont: FabricFont.font(size: FileEntryMetrics.documentName, weight: .semibold, design: .standard),
            metaFont: FabricFont.font(size: FileEntryMetrics.documentMeta, weight: .regular, design: .standard),
            symbol: FabricSymbol.image(SymbolUse(.docFill, FileEntryMetrics.fileGlyph)), actions: actions, actionHeight: FilesItemBar.height,
            actionWidth: { actions.width }, reservedActionWidth: FilesActionBar.width(for: FilesItemAction.allCases.count)) {
                /// The system appearance used to resolve the file card.
                let appearance = DesignAppearance($0)
                return DocumentCardColours(
                    fill: FabricColor.resolved(.resultCard, in: appearance).color, edge: FabricColor.resolved(.resultCardEdge, in: appearance).color,
                    focus: FabricColor.resolved(.accent, in: appearance).color, selected: FabricColor.resolved(.selectedCardTint, in: appearance).color,
                    hover: FabricColor.resolved(.rowHover, in: appearance).color, thumbnail: FabricColor.resolved(.tileFill, in: appearance).color,
                    name: FabricColor.resolved(.nameText, in: appearance).color, metadata: FabricColor.resolved(.metaText, in: appearance).color,
                    pdfTile: FabricColor.resolved(.fileTilePDF, in: appearance).color, pdfMark: FabricColor.resolved(.onPrimary, in: appearance).color)
            }
    }()

    /// Keeps the visible filename available to the accessibility and card geometry checks.
    var nameLabel: NSTextField { row.nameLabel }

    /// The sender and date as the card draws them.
    var lineLabel: NSTextField { row.lineLabel }

    /// Installs the document's full card.
    override func loadView() { bind(row) }

    /// The overlay's current selection or hover fill.
    var fillColour: CGColor? { row.fillColour }

    /// Updates interaction with the same semantics as the collection.
    override func drawLook() {
        guard isViewLoaded else { return }
        row.showSelection(isSelected, focused: focused, hovered: hovered)
    }

    /// Supplies the document's display name and sender while obtaining its thumbnail.
    func configure(_ entry: MediaItem, detail: String, files: any MediaFiles, limit: Int64, onOpen: @escaping () -> Void) {
        loadViewIfNeeded()
        let audio = entry.kind == .audio
        let fill = TimelineRowLines.fileTile(named: entry.shownName, audio: audio)
        let icon = audio ? FabricSymbol.image(SymbolUse(.playFill, FileEntryMetrics.fileGlyph)) : nil
        row.show(name: entry.shownName, metadata: detail,
                 pdf: fill == .fileTilePDF, fill: FabricColor.color(fill), icon: icon)
        show(entry, pixels: Self.thumbnailPixels, files: files, limit: limit, onOpen: onOpen)
    }

    /// The real thumbnail replaces the shared fallback glyph.
    override func draw(_ image: CGImage) { row.showThumbnail(image) }
}
