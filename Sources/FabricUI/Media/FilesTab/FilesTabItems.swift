internal import AppKit
internal import FabricComponents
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
    /// The item's menu (⋯ on the bar, a secondary click), built when it opens so it offers what the item can do then.
    var makeMenu: () -> NSMenu? = { nil }
    /// The item's menu actions, which VoiceOver offers as the item's actions.
    var menuActions: () -> [FilesMenuAction] = { [] }
    /// Does one of the item's menu actions.
    var onMenuAction: (FilesMenuAction) -> Void = { _ in }
    /// The element that lists the item to an assistive client, the tab's "Files" group (`FilesGridArea`), which the
    /// item's view names as its parent.
    weak var listingParent: NSView?

    /// The selection draws the selected look.
    override var isSelected: Bool {
        didSet {
            drawLook()
        }
    }

    /// Shows the bar with `actions` and lights the hovered action when the grid's hover `target` is on this item;
    /// hides it otherwise. Nothing is laid out or drawn when the answer for this item did not change; returns whether
    /// the item's look changed (the bar shown or hidden).
    @discardableResult
    func showHover(_ target: FilesHoverTarget?, actions: [FilesItemAction]) -> Bool {
        let on = entry.map { target?.event == $0.id } ?? false
        if on {
            bar.show(actions)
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
        bar.isHidden = !on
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

    /// Draws the hover and selected looks; each kind of item its own way.
    func drawLook() {}

    /// Shows `entry`, asking `files` for its thumbnail at `pixels` (an original only up to `limit` bytes); `onOpen` runs
    /// when the person opens the item.
    func show(_ entry: GalleryEntry, pixels: Int, files: any MediaFiles, limit: Int64, onOpen: @escaping () -> Void) {
        loadViewIfNeeded()
        tasks.cancelAll()
        self.entry = entry
        self.onOpen = onOpen
        drawsThumbnail = false
        drawnThumbnail = nil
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

    /// Gives the thumbnail subscription back when the item is reused, and drops a hover the item had.
    override func prepareForReuse() {
        super.prepareForReuse()
        tasks.cancelAll()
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

/// A square tile of Photos & Videos: the thumbnail filling the square (radius 8, a 1 pt `hairline` edge), or the
/// kind's symbol while there is nothing small enough to fetch. A playable video keeps its play mark over either state.
final class FilesTileItem: FilesThumbnailItem {
    /// The identifier the grid registers the class under.
    static let identifier = NSUserInterfaceItemIdentifier("FilesTileItem")
    /// The decode size: a 160 pt tile at 2x.
    static let thumbnailPixels = 320

    /// The square.
    private let square = NSView()
    /// The kind's symbol.
    private let symbol = NSImageView()
    /// The play mark over a video that the viewer can open.
    private let play = VideoPlayMark()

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
        play.isHidden = true
        square.addSubview(play)
        root.addSubview(square)
        bar.isHidden = true
        root.addSubview(bar)
        view = root
        refreshColours()
    }

    /// Shows `entry`.
    func configure(_ entry: GalleryEntry, files: any MediaFiles, limit: Int64, onOpen: @escaping () -> Void) {
        loadViewIfNeeded()
        square.layer?.contents = nil
        if entry.kind == .video, case .request = GalleryMediaRequests.original(of: entry) {
            play.isHidden = false
        } else {
            play.isHidden = true
        }
        symbol.isHidden = !play.isHidden
        symbol.image = FabricSymbol.image(SymbolUse(entry.kind == .video ? .filmFill : .photoFill, 24))
        show(entry, pixels: Self.thumbnailPixels, files: files, limit: limit, onOpen: onOpen)
    }

    /// Fills the square with the thumbnail.
    override func draw(_ image: CGImage) {
        square.layer?.contents = image
        symbol.isHidden = true
    }

    /// Places the square and its marks.
    override func viewDidLayout() {
        super.viewDidLayout()
        square.frame = view.bounds
        symbol.frame = view.bounds.insetBy(dx: view.bounds.width / 3, dy: view.bounds.height / 3)
        play.centre(in: square.bounds)
        bar.frame = CGRect(x: max(view.bounds.width - 8 - bar.width, 8), y: 8, width: bar.width, height: FilesItemBar.height)
    }

    /// The square's fill and edge.
    func refreshColours() {
        square.layer?.backgroundColor = FabricColor.color(.tileFill).cgColor
        drawLook()
    }

    /// The edge: 1 pt `hairline` at rest, 1.5 pt `accent` while selected with the grid focused (the chosen tile's edge
    /// of search's Files tab, 3.6.3), 1.5 pt `metaText` while selected without the focus.
    override func drawLook() {
        guard isViewLoaded else {
            return
        }
        square.layer?.borderWidth = isSelected ? 1.5 : 1
        square.layer?.borderColor = FabricColor.color(isSelected ? (focused ? .accent : .metaText) : .hairline).cgColor
    }

    /// The edge's colour now (tests read the drawn layer through it).
    var edgeColour: CGColor? {
        square.layer?.borderColor
    }

    /// The edge's width now.
    var edgeWidth: CGFloat {
        square.layer?.borderWidth ?? 0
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
        root.wantsLayer = true
        root.layer?.cornerRadius = 8
        stateLayer.cornerRadius = 8
        root.layer?.insertSublayer(stateLayer, at: 0)
        bar.isHidden = true
        root.addSubview(bar)
        view = root
    }

    /// The hover or selected fill, over the row's white card and under its content.
    private let stateLayer = CALayer()

    /// The row is a white card on the tab's field, as Slack's Files tab lays its documents (`channel-header/034`): a
    /// `resultCard` fill with a 1 pt `resultCardEdge`; over it `rowHover` while hovered, `selectedCardTint` while
    /// selected, the edge 1.5 pt `accent` while the grid holds the focus.
    override func drawLook() {
        guard isViewLoaded else {
            return
        }
        let fill: ColourRole? = isSelected ? .selectedCardTint : (hovered ? .rowHover : nil)
        view.layer?.backgroundColor = FabricColor.color(.resultCard).cgColor
        stateLayer.backgroundColor = fill.map { FabricColor.color($0).cgColor }
        let accentEdge = isSelected && focused
        view.layer?.borderWidth = accentEdge ? 1.5 : 1
        view.layer?.borderColor = FabricColor.color(accentEdge ? .accent : .resultCardEdge).cgColor
    }

    /// The row's hover or selected fill now, nil at rest (tests read the drawn layer through it).
    var fillColour: CGColor? {
        stateLayer.backgroundColor
    }

    /// Shows `entry`, shared on `day`.
    func configure(_ entry: GalleryEntry, day: String, files: any MediaFiles, limit: Int64, onOpen: @escaping () -> Void) {
        loadViewIfNeeded()
        let name = entry.shownName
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

    /// Places the fill, the thumbnail and the two lines.
    override func viewDidLayout() {
        super.viewDidLayout()
        stateLayer.frame = view.bounds
        let height = view.bounds.height
        thumbnail.frame = CGRect(x: 8, y: (height - 36) / 2, width: 36, height: 36)
        glyph.frame = CGRect(x: 9, y: 8, width: 18, height: 20)
        let x = thumbnail.frame.maxX + 12
        let barLeading = FileDocumentActionLayout.barLeading(rowWidth: view.bounds.width, textLeading: x, barWidth: bar.width)
        bar.frame = CGRect(x: barLeading, y: (height - FilesItemBar.height) / 2, width: bar.width, height: FilesItemBar.height)
        let reserved = FilesItemBar.width(for: FilesItemAction.allCases.count)
        let text = FileDocumentActionLayout.textFrames(in: view.bounds.size, leading: x, reservedBarWidth: reserved)
        nameLabel.frame = text.name
        lineLabel.frame = text.metadata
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

    /// The layers' colours follow the appearance: the look is drawn again in it.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        owner?.drawLook()
    }

    /// The item's menu actions (Save…, Copy Link, Forward…, Show in Conversation and the rest), for VoiceOver.
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        owner?.customActions()
    }

    /// The "Files" group that lists the item: AppKit would name the collection view, which lists no item to an assistive
    /// client, so VoiceOver's move up from a file went elsewhere (row K6).
    override func accessibilityParent() -> Any? {
        owner?.listingParent ?? super.accessibilityParent()
    }

    /// The item's menu, which a secondary click opens: built when asked, so it offers what the item can do now. Setting
    /// a menu is ignored; the item's own is always the one.
    override var menu: NSMenu? {
        get { owner?.makeMenu() }
        set {}
    }
}
