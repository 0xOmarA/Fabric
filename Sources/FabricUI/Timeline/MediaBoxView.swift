package import AppKit
package import FabricMedia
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
    private let glyph = NSImageView()
    /// The file's name, or why there is no picture.
    private let title = NSTextField(labelWithString: "")
    /// The size of a picture waiting for Load.
    private let detail = NSTextField(labelWithString: "")
    /// Video's play affordance. The tile's existing click target opens the viewer.
    private let play = VideoPlayMark()
    /// The duration badge over a video tile.
    private let duration = NSTextField(labelWithString: "")
    /// The video's file size, shown while the tile has no picture of the video.
    private let videoSize = NSTextField(labelWithString: "")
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
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.contentsGravity = .resizeAspect
        picture.contentsGravity = .resize
        picture.cornerCurve = .continuous
        picture.masksToBounds = true
        picture.borderWidth = 1
        picture.isHidden = true
        layer?.insertSublayer(picture, at: 0)
        setAccessibilityElement(false)
        for label in [title, detail] {
            label.alignment = .center
            label.lineBreakMode = .byTruncatingMiddle
            label.maximumNumberOfLines = 2
            label.hideFromVoiceOver()
            addSubview(label)
        }
        title.font = FabricFont.font(.fileName)
        detail.font = FabricFont.font(.fileName)
        glyph.imageScaling = .scaleProportionallyDown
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
            badge.font = FabricFont.font(.listCountTile)
            badge.textColor = .white
            badge.alignment = .center
            badge.lineBreakMode = .byTruncatingTail
            badge.wantsLayer = true
            badge.layer?.cornerRadius = 9
            badge.hideFromVoiceOver()
            badge.isHidden = true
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

    /// A press on a box that opens takes the click; on any other box it goes to the row, as before. A press on Load or
    /// Try Again reaches that button, which is the box's subview, and never this.
    package override func mouseDown(with event: NSEvent) {
        guard click.acts() else {
            super.mouseDown(with: event)
            return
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
            glyph.image = FabricSymbol.image(SymbolUse(.photoFill, 20))
            title.stringValue = name
            detail.stringValue = ""
            action.isHidden = true
        case .needsLoad(let size):
            layer?.contents = nil
            glyph.image = FabricSymbol.image(SymbolUse(.photoFill, 20))
            title.stringValue = name
            detail.stringValue = size
            action.title = L10n.mediaTileLoad()
            action.image = FabricSymbol.image(SymbolUse(.arrowDownToLine, 11))
            action.isHidden = false
        case .failed(let failure):
            layer?.contents = nil
            glyph.image = FabricSymbol.image(SymbolUse(.exclamationmarkTriangle, 18))
            title.stringValue = failure.words
            detail.stringValue = ""
            action.title = L10n.mediaTileTryAgain()
            action.image = FabricSymbol.image(SymbolUse(.arrowClockwise, 11))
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

        let inset: CGFloat = 6
        let badgeHeight: CGFloat = 18
        let badgeSpace = duration.isHidden && videoSize.isHidden ? 0 : badgeHeight + inset
        play.centre(in: NSRect(x: 0, y: badgeSpace, width: bounds.width, height: max(bounds.height - badgeSpace, 0)))
        let both = !duration.isHidden && !videoSize.isHidden
        let available = max(both ? (bounds.width - 3 * inset) / 2 : bounds.width - 2 * inset, 0)
        let rightToLeft = userInterfaceLayoutDirection == .rightToLeft
        for badge in [duration, videoSize] where !badge.isHidden {
            let width = min(ceil(badge.intrinsicContentSize.width) + 12, available)
            let atRight = (badge === duration) != rightToLeft
            badge.frame = NSRect(x: atRight ? bounds.width - inset - width : inset, y: inset, width: width, height: badgeHeight)
        }
    }

    /// The tile's parts, centred.
    private func layoutTile() {
        // The play circle sits 6 pt inside the bottom trailing corner; the view is not flipped, so the bottom is y = 6.
        let side = PicturePlayButton.side
        let playInset: CGFloat = 6
        let needed = side + 2 * playInset
        let edge: NSRect
        if let frame = pictureFrame, frame.width >= needed, frame.height >= needed {
            edge = frame
        } else {
            edge = bounds
        }
        let x = userInterfaceLayoutDirection == .rightToLeft ? edge.minX + playInset : edge.maxX - playInset - side
        playButton.frame = NSRect(x: min(max(0, x), max(bounds.maxX - side, 0)), y: edge.minY + playInset, width: side, height: side)
        player?.refresh()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.frame = pictureFrame ?? .zero
        picture.cornerRadius = min(8, (min(picture.frame.width, picture.frame.height) / 2).rounded(.down))
        CATransaction.commit()
        switch shown {
        case .picture, .preview, .animation: return
        case .placeholder, .needsLoad, .failed: break
        }
        let inset: CGFloat = 8
        let width = max(bounds.width - 2 * inset, 0)
        let roomy = bounds.width >= Self.wordsWidth && bounds.height >= Self.wordsHeight
        let showsButton = !action.isHidden
        title.isHidden = !roomy || title.stringValue.isEmpty
        detail.isHidden = !roomy || detail.stringValue.isEmpty
        glyph.isHidden = !roomy && showsButton
        action.imagePosition = roomy ? .imageLeading : .imageOnly
        var parts: [(NSView, CGFloat)] = []
        if !glyph.isHidden {
            parts.append((glyph, 22))
        }
        if !title.isHidden {
            parts.append((title, min(ceil(title.sizeThatFits(NSSize(width: width, height: 40)).height), 34)))
        }
        if !detail.isHidden {
            parts.append((detail, ceil(detail.sizeThatFits(NSSize(width: width, height: 20)).height)))
        }
        if showsButton {
            parts.append((action, 22))
        }
        let gap: CGFloat = 6
        let total = parts.map(\.1).reduce(0, +) + gap * CGFloat(max(parts.count - 1, 0))
        // The view is not flipped (its layer's picture keeps its orientation), so the first part goes at the top.
        var top = bounds.height - max((bounds.height - total) / 2, 0)
        for (view, height) in parts {
            let viewWidth = view === action ? min(ceil(action.fittingSize.width), width) : width
            view.frame = NSRect(x: ((bounds.width - viewWidth) / 2).rounded(), y: (top - height).rounded(), width: viewWidth, height: height)
            top -= height + gap
        }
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
        let fit = min(available.width / CGFloat(image.width), available.height / CGFloat(image.height))
        let size = CGSize(
            width: min((CGFloat(image.width) * fit).rounded(), bounds.width), height: min((CGFloat(image.height) * fit).rounded(), bounds.height))
        // The view is not flipped: its top is its maxY.
        let x = userInterfaceLayoutDirection == .rightToLeft ? bounds.maxX - size.width : bounds.minX
        return NSRect(x: x, y: bounds.maxY - size.height, width: size.width, height: size.height)
    }

    /// The smallest box that shows words.
    static let wordsWidth: CGFloat = 120
    /// The smallest box height that shows words.
    static let wordsHeight: CGFloat = 80

    /// The tile's fill behind everything but a picture or a preview, and the 1 pt hairline edge (DESIGN C42); a drawn
    /// picture carries the edge itself and the box around it is clear, so a small picture stands alone.
    package override func updateLayer() {
        let showsPicture = showsImage
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = showsPicture ? nil : FabricColor.color(.tileFill).cgColor
            layer?.borderColor = showsPicture ? nil : FabricColor.color(.hairline).cgColor
            layer?.borderWidth = showsPicture ? 0 : 1
            picture.borderColor = FabricColor.color(.hairline).cgColor
            glyph.contentTintColor = FabricColor.color(.metaText)
            title.textColor = FabricColor.color(.metaText)
            detail.textColor = FabricColor.color(.metaText)
            let dim = FabricColor.color(.mediaDim).cgColor
            duration.layer?.backgroundColor = dim
            videoSize.layer?.backgroundColor = dim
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
package final class PicturePlayButton: KeyStopButton {
    /// The circle's side.
    package static let side: CGFloat = 24

    /// A play circle.
    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: Self.side, height: Self.side))
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = Self.side / 2
        image = FabricSymbol.image(SymbolUse(.playFill, 11))
        imagePosition = .imageOnly
        title = ""
        contentTintColor = FabricColor.color(.viewerText)
        toolTip = L10n.mediaTilePlay()
        hideFromVoiceOver()
    }

    /// Built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The circle's fill.
    override package var wantsUpdateLayer: Bool {
        true
    }

    /// Fills the circle with `mediaDim`.
    override package func updateLayer() {
        super.updateLayer()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = FabricColor.color(.mediaDim).cgColor
        }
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
