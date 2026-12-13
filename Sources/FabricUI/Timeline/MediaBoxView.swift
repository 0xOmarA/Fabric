package import AppKit
package import FabricComponents
package import FabricMedia
internal import FabricCore
internal import FabricPresentation
internal import FabricProtocol
internal import FabricStrings

/// The box a media row reserves and what it shows in it (ES 1.5.5, 1.8.5; DESIGN C42; owner's report of 2026-11-16).
///
/// The box comes from the event's declared size alone, so the row has its final height before any byte arrives, and
/// nothing it shows changes that height. It is never empty to the eye:
/// - the picture, already decoded at display size by the media repository (no main-thread decode), drawn at its own
///   size at the box's leading top and never stretched: a picture smaller than the box's 48 pt floor keeps its size, and
///   the box keeps the row's height; an animated one plays its frames there as `AnimationPolicy` allows, and shows its
///   first frame with the play circle when the person's settings keep it still (`TileAnimationPlayer`);
/// - while the picture is on its way, the blurred preview the message carries, else the tile: `tileFill` with a
///   `hairline` edge, a photo glyph and the file's name in `metaText`;
/// - a picture larger than the automatic download limit whose message has no thumbnail: the tile with its size and Load;
/// - a picture that could not be had: the tile with why, in plain words, and Try Again where trying again can help.
/// A tile too small for words keeps the glyph and the button alone; the row's VoiceOver label says the rest.
package final class MediaBoxView: NSView {
    /// The reserved box.
    private var box: DisplayBox?
    /// What a click on the box does (Quick Look, C42 and 3.26.1); nil where the message has no Open, which leaves the
    /// click to the row.
    package var onOpen: (() -> Void)?
    /// The hand where a click opens the box, and the click on release.
    package let click = RowClickTarget()
    /// Shared preparation of the viewer backdrop while the first image click is held.
    private static var viewerPreparation: ModelTasks?
    /// What the tile shows.
    package private(set) var shown = MediaTileShown.placeholder
    /// The picture, at its own size at the box's leading top, with the radius and edge the box has otherwise.
    private let picture = CALayer()
    /// What the picture layer draws.
    private var drawn: CGImage? {
        didSet {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            picture.contents = drawn
            CATransaction.commit()
        }
    }
    /// The glyph over the tile.
    private let glyph = MessageMediaTile.glyph()
    /// The file's name, or why there is no picture.
    private let title = MessageMediaTile.label(font: FabricFont.font(.fileName))
    /// The size of a picture waiting for Load.
    private let detail = MessageMediaTile.label(font: FabricFont.font(.fileName))
    /// Video's play affordance. The tile's existing click target opens the viewer.
    private let play = VideoPlayMark()
    /// The duration badge over a video tile.
    private let duration = MessageMediaTile.badge(font: FabricFont.font(.listCountTile), ink: FabricColor.color(.viewerText))
    /// The video's file size, shown while the tile has no picture of the video.
    private let videoSize = MessageMediaTile.badge(font: FabricFont.font(.listCountTile), ink: FabricColor.color(.viewerText))
    /// Load or Try Again; it fetches, so it refuses the click that only brings Fabric forward.
    package let action = MediaTileButton()
    /// What a press of `action` does.
    package var onAction: () -> Void = {}
    /// The play circle over an animated picture kept still by the person's settings: one press toggles playback (C42).
    package let playButton = PicturePlayButton()
    /// What animated pictures play by: the window's clocks, settings and focus.
    package var tileAnimations: TileAnimationContext? {
        didSet {
            if tileAnimations !== oldValue {
                restartPlaying()
            }
        }
    }
    /// The player of the animated picture shown; nil for anything else.
    package private(set) var player: TileAnimationPlayer?
    /// The observation of the enclosing clip view's scrolling, which shows and hides the cell.
    private var scrolling: NotificationObservation?

    /// An empty box.
    package override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        MessageMediaTile.install(on: layer, picture: picture)
        setAccessibilityElement(false)
        for label in [title, detail] {
            label.hideFromVoiceOver()
            addSubview(label)
        }
        addSubview(glyph)
        action.bezelStyle = .push
        action.controlSize = .small
        action.target = self
        action.action = #selector(pressed(_:))
        addSubview(action)
        playButton.target = self
        playButton.action = #selector(playPressed(_:))
        playButton.isHidden = true
        addSubview(playButton)
        play.isHidden = true
        addSubview(play)
        for badge in [duration, videoSize] {
            badge.hideFromVoiceOver()
            addSubview(badge)
        }
        show(box: nil, shown: .placeholder, name: "")
        click.acts = { [weak self] in self?.onOpen != nil && self?.box != nil }
        click.attach(to: self)
    }

    /// Tracks the pointer for its shape.
    package override func updateTrackingAreas() {
        super.updateTrackingAreas()
        click.install(on: self)
    }

    /// Video badges pass the press to the existing tile click target.
    package override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if hit === duration || hit === videoSize {
            return self
        }
        return hit
    }

    /// Raising the window can open a visible image, but never starts a video or retries a load.
    package override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        showsImage && play.isHidden && click.acts()
    }

    /// A press on a box that opens takes the click; on any other box it goes to the row, as before. A press on Load or
    /// Try Again reaches that button, which is the box's subview, and never this.
    package override func mouseDown(with event: NSEvent) {
        guard click.acts() else {
            super.mouseDown(with: event)
            return
        }
        if Self.viewerPreparation == nil {
            let tasks = ModelTasks()
            Self.viewerPreparation = tasks
            tasks.spawn { await MediaViewerBacking.prepare() }
        }
        click.press(event, in: self)
    }

    /// A release over the box after a press on it opens the picture or video in Quick Look: one click, as Slack's.
    package override func mouseUp(with event: NSEvent) {
        guard click.pressed else {
            super.mouseUp(with: event)
            return
        }
        click.release(event, in: self) { onOpen?() }
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The background and image live on the layer.
    package override var wantsUpdateLayer: Bool {
        true
    }

    /// Whether the picture is shown (tests read it), still or animated; a blurred preview is not the picture.
    package var showsImage: Bool {
        switch shown {
        case .picture, .animation: true
        case .preview, .placeholder, .needsLoad, .failed: false
        }
    }

    /// The words the tile shows (tests and VoiceOver read them).
    package var words: String {
        title.isHidden ? "" : title.stringValue
    }

    /// The play control is part of the tile in every video state.
    package var showsPlay: Bool { !play.isHidden && !play.frame.isEmpty && play.image != nil }

    /// The visible duration, empty when the badge is hidden.
    package var videoDurationText: String { duration.isHidden ? "" : duration.stringValue }
    /// The visible size text, empty while the size label is hidden.
    package var videoSizeText: String { videoSize.isHidden ? "" : videoSize.stringValue }

    /// Configures the overlay for the current row, including a video whose event has no info object.
    func setVideo(_ isVideo: Bool, info: MediaInfo?) {
        play.isHidden = !isVideo
        if isVideo, case .valid(let time)? = info?.duration {
            duration.stringValue = ClockText.text(wholeSeconds: time.milliseconds / 1_000)
        } else {
            duration.stringValue = ""
        }
        videoSize.stringValue = isVideo ? MediaTileShown.size(of: info?.byteCount ?? .absent) : ""
        needsLayout = true
    }

    /// Shows `shown` in `box`; `name` is the file's name the tile shows while there is no picture.
    package func show(box: DisplayBox?, shown: MediaTileShown, name: String) {
        self.box = box
        self.shown = shown
        if case .animation(let animation) = shown {
            if player?.animation !== animation {
                player?.stop()
                player = nil
                drawn = animation.first.image
                startPlaying(animation)
            }
        } else {
            player?.stop()
            player = nil
            playButton.isHidden = true
            drawn = nil
        }
        picture.isHidden = true
        switch shown {
        case .animation:
            layer?.contents = nil
            picture.isHidden = false
            glyph.isHidden = true
            title.isHidden = true
            detail.isHidden = true
            action.isHidden = true
        case .picture(let image):
            layer?.contents = nil
            drawn = image
            picture.isHidden = false
            glyph.isHidden = true
            title.isHidden = true
            detail.isHidden = true
            action.isHidden = true
        case .preview(let image):
            layer?.contents = image
            glyph.isHidden = true
            title.isHidden = true
            detail.isHidden = true
            action.isHidden = true
        case .placeholder:
            layer?.contents = nil
            glyph.image = FabricSymbol.image(SymbolUse(.photoFill, MessageMediaTile.photoGlyph))
            title.stringValue = name
            detail.stringValue = ""
            action.isHidden = true
        case .needsLoad(let size):
            layer?.contents = nil
            glyph.image = FabricSymbol.image(SymbolUse(.photoFill, MessageMediaTile.photoGlyph))
            title.stringValue = name
            detail.stringValue = size
            action.title = L10n.mediaTileLoad()
            action.image = FabricSymbol.image(SymbolUse(.arrowDownToLine, MessageMediaTile.actionGlyph))
            action.isHidden = false
        case .failed(let failure):
            layer?.contents = nil
            glyph.image = FabricSymbol.image(SymbolUse(.exclamationmarkTriangle, MessageMediaTile.failureGlyph))
            title.stringValue = failure.words
            detail.stringValue = ""
            action.title = L10n.mediaTileTryAgain()
            action.image = FabricSymbol.image(SymbolUse(.arrowClockwise, MessageMediaTile.actionGlyph))
            action.isHidden = !failure.canRetry
        }
        action.imagePosition = .imageLeading
        action.setVoiceOverLabel(action.title)
        needsLayout = true
        needsDisplay = true
    }

    /// Places the glyph, the words and the button centred in the box; a box too small for words keeps the glyph and the
    /// button, then the button alone (its title then gives way to its glyph).
    package override func layout() {
        super.layout()
        if play.isHidden {
            duration.isHidden = true
            videoSize.isHidden = true
            layoutTile()
        } else {
            layoutVideo()
        }
    }

    /// Overlays on a video, including a placeholder or blurred preview.
    private func layoutVideo() {
        title.isHidden = true
        detail.isHidden = true
        glyph.isHidden = true
        action.isHidden = true
        duration.isHidden = duration.stringValue.isEmpty
        videoSize.isHidden = showsImage || videoSize.stringValue.isEmpty

        MessageMediaTile.placeVideo(in: bounds, play: play, duration: duration, size: videoSize, rightToLeft: userInterfaceLayoutDirection == .rightToLeft)
    }

    /// The tile's parts, centred.
    private func layoutTile() {
        MessageMediaTile.placeAnimationControl(
            playButton, in: bounds, picture: pictureFrame, rightToLeft: userInterfaceLayoutDirection == .rightToLeft)
        player?.refresh()
        MessageMediaTile.place(picture: picture, in: pictureFrame ?? .zero)
        switch shown {
        case .picture, .preview, .animation: return
        case .placeholder, .needsLoad, .failed: break
        }
        MessageMediaTile.placePlaceholder(in: bounds, glyph: glyph, title: title, detail: detail, action: action)
    }

    /// Where the picture is drawn while it shows: its own size (the box's `pictureWidth` × `pictureHeight`, scaled as the
    /// row scales the box), its aspect kept, never larger, at the box's leading top; nil while no picture shows.
    package var pictureFrame: NSRect? {
        let image: CGImage
        switch shown {
        case .picture(let still): image = still
        case .animation(let animation): image = animation.first.image
        case .preview, .placeholder, .needsLoad, .failed: return nil
        }
        guard image.width > 0, image.height > 0 else {
            return nil
        }
        let available: CGSize
        if let box, box.width > 0 {
            let scale = bounds.width / CGFloat(box.width)
            available = CGSize(width: CGFloat(box.pictureWidth) * scale, height: CGFloat(box.pictureHeight) * scale)
        } else {
            available = bounds.size
        }
        return MessageMediaTile.pictureFrame(
            imageSize: CGSize(width: image.width, height: image.height), available: available, in: bounds,
            rightToLeft: userInterfaceLayoutDirection == .rightToLeft)
    }

    /// The tile's fill behind everything but a picture or a preview, and the 1 pt hairline edge (DESIGN C42); a drawn
    /// picture carries Slack's stronger keyline itself and the box around it is clear, so a small picture stands alone.
    package override func updateLayer() {
        MessageMediaTile.apply(
            to: layer, picture: picture, glyph: glyph, labels: [title, detail], badges: [duration, videoSize],
            showsPicture: showsImage, appearance: effectiveAppearance
        ) {
            MessageMediaTile.Palette(
                fill: FabricColor.color(.tileFill), border: FabricColor.color(showsImage ? .pictureEdge : .hairline),
                metadata: FabricColor.color(.metaText), badge: FabricColor.color(.mediaDim))
        }
    }

    /// Load or Try Again was pressed.
    @objc private func pressed(_ sender: NSButton) {
        onAction()
    }

    /// The inline control toggles playback.
    @objc private func playPressed(_ sender: NSButton) {
        togglePlayback()
    }

    /// Toggles inline playback from the circle, Return or VoiceOver. Returns whether the tile handled it.
    @discardableResult
    package func togglePlayback() -> Bool {
        player?.togglePlayback() == true
    }

    /// The image the layer draws now, read in-app by the acceptance runner.
    package var drawnImage: CGImage? {
        guard let drawn, !picture.isHidden, picture.contents as AnyObject? === drawn else {
            return nil
        }
        return drawn
    }

    /// Whether the inline playback control shows.
    package var offersPlay: Bool {
        !playButton.isHidden
    }

    /// The playback action the tile offers to assistive clients.
    var playbackAction: String {
        player?.playingManually == true ? L10n.mediaTileStopAnimation() : L10n.mediaTilePlay()
    }

    /// Restarts the shown animation with the current playback context.
    private func restartPlaying() {
        guard case .animation(let animation) = shown else {
            return
        }
        player?.stop()
        player = nil
        drawn = animation.first.image
        startPlaying(animation)
    }

    /// Starts a player of `animation` over this box.
    private func startPlaying(_ animation: AnimatedImage) {
        guard let tileAnimations else {
            playButton.isHidden = true
            return
        }
        let player = TileAnimationPlayer(
            animation, context: tileAnimations, conditions: { [weak self] in self?.conditions() },
            show: { [weak self] frame in self?.drawn = frame },
            decided: { [weak self] decision in self?.showPlaybackControl(for: decision) })
        self.player = player
        player.refresh()
    }

    /// Shows Play or Stop exactly when the inline control can be used.
    private func showPlaybackControl(for decision: AnimationDecision) {
        let manual = player?.playingManually == true
        playButton.isHidden = decision != .still && !manual
        let title = playbackAction
        if playButton.toolTip != title {
            playButton.image = FabricSymbol.image(SymbolUse(manual ? .stopFill : .playFill, 11))
            playButton.toolTip = title
        }
    }

    /// The conditions of this box now: visible while in a window, not hidden and not scrolled out of its clip view.
    private func conditions() -> AnimationConditions? {
        let window = FormKit.window(of: self)
        let visible = window != nil && !isHiddenOrHasHiddenAncestor && !visibleRect.isEmpty
        return tileAnimations?.conditions(visibility: visible ? .visible : .hidden, window: window)
    }

    /// A box that joined or left a window follows its clip view's scrolling and decides again.
    package override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        scrolling?.cancel()
        scrolling = nil
        if FormKit.window(of: self) != nil, let clip = enclosingScrollView?.contentView {
            scrolling = NotificationObservation(
                center: .default, names: [NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification], object: clip,
                delivery: .duringPost
            ) { [weak self] in
                self?.player?.refresh()
            }
        }
        player?.refresh()
    }

    /// A box hidden or shown again decides again.
    package override func viewDidHide() {
        super.viewDidHide()
        player?.refresh()
    }

    /// A box shown again decides again.
    package override func viewDidUnhide() {
        super.viewDidUnhide()
        player?.refresh()
    }

    /// The frames stop when the box goes.
    isolated deinit {
        player?.stop()
        scrolling?.cancel()
    }
}

/// The play circle over an animated picture kept still (DESIGN C42): 24 pt of `mediaDim` with `play.fill` in white. It
/// toggles playback here, so it takes the first click. VoiceOver reaches it through the row's action.
package final class PicturePlayButton: MessagePicturePlayButton {
    /// Connects the action to the window's existing pointer treatment.
    private let pointerHand = PointerHand()

    /// A play circle.
    init() {
        super.init(
            image: FabricSymbol.image(SymbolUse(.playFill, Self.glyph)), ink: FabricColor.color(.viewerText),
            tooltip: L10n.mediaTilePlay(), fill: { FabricColor.color(.mediaDim) })
        KeyStopButton.installShellInput(on: self, pointerHand: pointerHand)
        hideFromVoiceOver()
    }

    /// Built in code only.
    package required init?(coder: NSCoder) {
        nil
    }
}

/// What a media box shows.
package enum MediaTileShown: Equatable {
    /// The picture.
    case picture(CGImage)
    /// An animated picture: its frames, played as `AnimationPolicy` allows.
    case animation(AnimatedImage)
    /// The message's blurred preview, while the picture is on its way.
    case preview(CGImage)
    /// The tile with the file's name, while the picture is on its way and the message carries no preview.
    case placeholder
    /// The tile with the file's name, this size and Load.
    case needsLoad(String)
    /// The tile with why there is no picture, and Try Again when it can help.
    case failed(MediaTileFailure)

    /// What a box shows for `tile`, with `preview` the message's blurred preview when it carries one.
    package init(_ tile: MediaTileState, preview: CGImage?) {
        switch tile {
        case .picture(let image): self = .picture(image)
        case .animation(let animation): self = .animation(animation)
        case .waiting: self = preview.map(MediaTileShown.preview) ?? .placeholder
        case .needsLoad(let declared): self = .needsLoad(Self.size(of: declared))
        case .failed(let failure): self = .failed(failure)
        }
    }

    /// A declared size as a person reads it ("4.5 MB"); empty when the message declares none.
    static func size(of declared: DeclaredByteCount) -> String {
        guard case .valid(let count) = declared else {
            return ""
        }
        return ByteCountFormatter.string(fromByteCount: count.value, countStyle: .file)
    }
}
