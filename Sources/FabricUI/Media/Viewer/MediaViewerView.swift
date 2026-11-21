package import FabricMedia
package import AppKit
package import FabricCore
package import FabricPresentation
internal import FabricStrings

/// What a viewer control asks for.
nonisolated package enum MediaViewerCommand: Sendable, Equatable, CaseIterable {
    /// Close the viewer.
    case close
    /// The older picture.
    case previous
    /// The newer picture.
    case next
    /// Zoom In.
    case zoomIn
    /// Zoom Out.
    case zoomOut
    /// Actual Size.
    case actualSize
    /// Zoom to Fit.
    case zoomToFit
    /// Ask for the original again.
    case tryAgain
    /// Save….
    case save
    /// Copy the picture.
    case copy
    /// Share.
    case share
    /// Open the More menu.
    case more
}

/// The media viewer over the main window's content (DESIGN.md C71): `viewerBackdrop` edge to edge, the header with the
/// sender's picture, the file name and "sender · time", the actions capsule with More and Close, the picture with its
/// previous and next arrows, the zoom capsule, the loading bar, and the failure state with Try Again.
///
/// The view is dark in both appearances, as Slack's viewer is, so its glass and symbols take their dark look in light
/// mode too. A click on the backdrop (not on the picture or a control) closes; the backdrop never takes the first click
/// into an inactive window. VoiceOver reads it as a group named by the file.
@MainActor
package final class MediaViewerView: NSView {
    // MARK: Geometry (C71)

    /// The header's height under the toolbar band.
    package static let headerHeight: CGFloat = 56
    /// The side insets of the header and the arrows.
    package static let inset: CGFloat = 16
    /// The space left and right of the picture for the arrows.
    package static let sideRoom: CGFloat = 72
    /// The band under the picture that holds the zoom capsule.
    package static let footRoom: CGFloat = 60
    /// The sender's picture.
    package static let avatarSide: CGFloat = 36
    /// The small glass controls.
    package static let controlSide: CGFloat = 28
    /// The arrows.
    package static let arrowSide: CGFloat = 36
    /// The loading bar's thickness.
    package static let barHeight: CGFloat = 3

    // MARK: Parts

    /// The picture.
    package let picture = MediaViewerPictureView()
    /// The sender's picture.
    package let avatar = AvatarView(side: MediaViewerView.avatarSide, surface: .card)
    /// The file name line.
    package let title = NSTextField(labelWithString: "")
    /// "Sender · time".
    package let subtitle = NSTextField(labelWithString: "")
    /// The actions capsule, More and Close: region `media-viewer-controls`.
    package let controls = NSGlassEffectContainerView()
    /// The capsule of Save…, Copy and Share.
    package let actionsCapsule = NSGlassEffectView()
    /// Save….
    package let saveButton = MediaViewerView.plainButton(.squareAndArrowDown, MediaStrings.viewerSave)
    /// Copy.
    package let copyButton = MediaViewerView.plainButton(.docOnDoc, MediaStrings.viewerCopy)
    /// Share.
    package let shareButton = MediaViewerView.plainButton(.squareAndArrowUp, MediaStrings.viewerShare)
    /// More.
    package let moreButton = MediaViewerView.glassButton(.ellipsis, MediaStrings.viewerMore, side: MediaViewerView.controlSide)
    /// Close.
    package let closeButton = MediaViewerView.glassButton(.xmark, MediaStrings.viewerClose, side: MediaViewerView.controlSide)
    /// The arrows: region `media-viewer-paging`.
    package let paging: NSGlassEffectContainerView = PassThroughGlassContainer()
    /// The older picture.
    package let previousButton = MediaViewerView.glassButton(.chevronLeft, MediaStrings.viewerPrevious, side: MediaViewerView.arrowSide)
    /// The newer picture.
    package let nextButton = MediaViewerView.glassButton(.chevronRight, MediaStrings.viewerNext, side: MediaViewerView.arrowSide)
    /// The zoom capsule: region `media-viewer-zoom`.
    package let zoomControls = NSGlassEffectContainerView()
    /// The capsule's glass.
    private let zoomCapsule = NSGlassEffectView()
    /// Zoom Out.
    package let zoomOutButton = MediaViewerView.plainButton(.minusMagnifyingglass, MediaStrings.viewerZoomOut)
    /// Actual Size or Zoom to Fit.
    package let fitButton = MediaViewerView.plainButton(.arrowUpLeftAndArrowDownRight, MediaStrings.viewerActualSize)
    /// Zoom In.
    package let zoomInButton = MediaViewerView.plainButton(.plusMagnifyingglass, MediaStrings.viewerZoomIn)
    /// Play over an animated picture when autoplay is off: a 24 pt `mediaDim` circle with `play.fill` in
    /// white, 6 pt inside the picture's bottom trailing corner, as C42 draws it inline; it plays the picture once.
    package let playButton = MediaViewerPlayButton()
    /// The effective autoplay setting last applied to the current original.
    private var originalAutoplay: AutoplaySetting?
    /// The loading bar along the picture's bottom edge.
    package let progressBar = MediaViewerProgressBar()
    /// The indicator while there is nothing to show yet.
    package let spinner = NSProgressIndicator()
    /// The `mediaDim` over the preview while the failure shows: the picture stays opaque, so nothing behind shows through.
    private let failureDim = MediaDimView()
    /// The failure: its symbol.
    private let failureSymbol = NSImageView()
    /// The failure's line.
    package let failureTitle = NSTextField(labelWithString: "")
    /// The failure's reason.
    package let failureReason = NSTextField(wrappingLabelWithString: "")
    /// Try Again: region `media-viewer-retry`.
    package let retry = NSGlassEffectContainerView()
    /// The Try Again button.
    package let retryButton = KeyStopButton()

    // MARK: State

    /// The shown picture.
    package private(set) var item: MediaViewerItem?
    /// Where it stands.
    package private(set) var phase: MediaViewerPhase = .loading(.waiting)
    /// Whether a picture (the preview or the original) shows.
    package private(set) var showsPicture = false
    /// Whether the original shows, not the preview.
    package private(set) var showsOriginal = false
    /// Hears every control.
    package var onCommand: (MediaViewerCommand) -> Void = { _ in }
    /// The place among the pictures, for VoiceOver: position and count.
    private var place: (Int, Int) = (1, 1)
    /// What fades the original in over its preview (`LayerFading`; tests record).
    package var fader: any MediaViewerFading = LayerFading()
    /// Where the place announcements go (tests record them).
    package var poster: any AccessibilityPosting = SystemAccessibilityPoster()
    /// Whether VoiceOver runs, read before an announcement (DESIGN.md 3.32.6: announcements only while it runs).
    package var screenReader: any ScreenReaderStatus = SystemScreenReaderStatus()
    /// Increase Contrast, read on each picture shown: the controls' symbols and the opaque shapes' fill and `hairline`
    /// edge take their high-contrast values (DESIGN.md 2.6), which offscreen no appearance reports; the glass is the
    /// system's.
    package var contrast: ContrastSetting = .standard {
        didSet {
            if contrast != oldValue {
                needsLayout = true
            }
        }
    }
    /// Reduce Transparency, read on each picture shown: under `.reduced` every glass control is an opaque shape in
    /// `floatingPillOpaque`'s dark value with a 1 pt `hairline` edge, the same frame and the same button (DESIGN.md
    /// 2.9.9), since the controls sit over a picture or a video that moves.
    package var transparency: TransparencySetting = .standard {
        didSet {
            if transparency != oldValue {
                applyTransparency()
            }
        }
    }

    /// A viewer with nothing shown.
    package init() {
        super.init(frame: .zero)
        appearance = NSAppearance(named: .darkAqua)
        // A layer of its own, so a page crossfades the header and the picture together (`MediaViewer.fade`).
        wantsLayer = true
        identifier = NSUserInterfaceItemIdentifier("fabric.design.media-viewer")
        buildHeader()
        buildControls()
        buildPicture()
        buildFailure()
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left origin, as the field.
    override package var isFlipped: Bool {
        true
    }

    /// The viewer takes the keyboard while it shows.
    override package var acceptsFirstResponder: Bool {
        true
    }

    /// The click that only brings the window forward closes nothing.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        false
    }

    /// Draws `viewerBackdrop` over everything under the viewer, as the delete modal's scrim draws its own.
    override package func draw(_ dirtyRect: NSRect) {
        FabricColor.color(.viewerBackdrop).setFill()
        dirtyRect.fill()
    }

    /// A click on the backdrop itself closes the viewer; a click on the picture or a control never reaches here.
    override package func mouseDown(with event: NSEvent) {
        onCommand(.close)
    }

    // MARK: Showing

    /// Shows `item`, `position` of `count` pictures, with `preview` (what its row draws) until the original arrives;
    /// `hasPrevious` and `hasNext` decide the arrows.
    package func show(
        _ item: MediaViewerItem, preview: CGImage?, position: Int, count: Int, hasPrevious: Bool, hasNext: Bool,
        avatars: (any RoomAvatarImages)? = nil, room: RoomId? = nil
    ) {
        self.item = item
        place = (position, count)
        title.stringValue = item.fileName
        subtitle.stringValue = L10n.mediaViewerSenderAndTime(sender: item.media.header.senderLabel.userText, time: item.time)
        avatar.show(person: item.sender, photo: item.media.header.senderAvatar, in: room, from: avatars)
        previousButton.isHidden = !hasPrevious
        nextButton.isHidden = !hasNext
        copyButton.isHidden = item.kind != .image
        showsOriginal = false
        originalAutoplay = nil
        playButton.isHidden = true
        picture.imageView.animates = true
        let size = Self.pictureSize(item: item, preview: preview)
        if let preview, let size {
            picture.show(NSImage(cgImage: preview, size: size), size: size, keepingScale: false)
            showsPicture = true
        } else {
            picture.show(nil, size: size ?? .zero, keepingScale: false)
            showsPicture = false
        }
        setAccessibilityLabel(L10n.mediaViewerLabel(name: item.fileName))
        update(.loading(.waiting))
        needsLayout = true
    }

    /// Takes the shown picture's new place among the pictures (older pictures arrived, or one left): the arrows and
    /// VoiceOver's place follow; the picture stays as it is.
    package func updatePlace(position: Int, count: Int, hasPrevious: Bool, hasNext: Bool) {
        place = (position, count)
        previousButton.isHidden = !hasPrevious
        nextButton.isHidden = !hasNext
        updatePictureAccessibility()
    }

    /// Shows `preview`, a viewer-size picture that arrived after the viewer opened on a picture no row draws, in place of
    /// the indicator; nothing once the original or a preview shows.
    package func showLatePreview(_ preview: CGImage) {
        guard let item, !showsPicture, let size = Self.pictureSize(item: item, preview: preview) else {
            return
        }
        picture.show(NSImage(cgImage: preview, size: size), size: size, keepingScale: false)
        showsPicture = true
        update(phase)
        needsLayout = true
    }

    /// Shows the original `image` of the shown picture in place of its preview, in one crossfade (none under Reduce
    /// Motion), keeping the zoom.
    package func showOriginal(_ image: NSImage, reducesMotion: Bool = false, autoplay: AutoplaySetting = .on) {
        guard let item else {
            return
        }
        let size = item.declaredSize?.cgSize ?? image.size
        let wasShowing = showsPicture
        picture.show(image, size: size, keepingScale: wasShowing)
        if wasShowing, !reducesMotion {
            fader.fade(picture.imageView)
        }
        showsPicture = true
        showsOriginal = true
        originalAutoplay = nil
        applyAutoplay(autoplay)
        update(.shown)
    }

    /// Applies autoplay immediately for the current original, resetting a stopped animation to its first frame.
    func applyAutoplay(_ autoplay: AutoplaySetting) {
        guard showsOriginal, originalAutoplay != autoplay,
            let image = picture.imageView.image, Self.isAnimated(image)
        else {
            return
        }
        originalAutoplay = autoplay
        let allowed = autoplay == .on
        picture.imageView.animates = allowed
        playButton.isHidden = allowed
        if !allowed {
            for rep in image.representations {
                (rep as? NSBitmapImageRep)?.setProperty(.currentFrame, withValue: 0)
            }
            image.recache()
            picture.imageView.needsDisplay = true
        }
    }

    /// Takes `phase`: the bar and its value while loading, the indicator while nothing shows yet, the failure state.
    package func update(_ phase: MediaViewerPhase) {
        self.phase = phase
        switch phase {
        case .loading(let progress):
            progressBar.isHidden = !showsPicture
            progressBar.progress = progress
            spinner.isHidden = showsPicture
            if showsPicture {
                spinner.stopAnimation(nil)
            } else {
                spinner.startAnimation(nil)
            }
            setFailureHidden(true)
        case .shown:
            progressBar.isHidden = true
            spinner.isHidden = true
            spinner.stopAnimation(nil)
            setFailureHidden(true)
        case .failed(let reason, let canRetry):
            progressBar.isHidden = true
            spinner.isHidden = true
            spinner.stopAnimation(nil)
            failureTitle.stringValue = item?.kind == .video ? MediaStrings.viewerFailedVideo : MediaStrings.viewerFailedPicture
            failureReason.stringValue = reason
            setFailureHidden(false)
            retry.isHidden = !canRetry
        }
        let loaded = phase == .shown
        for button in [saveButton, copyButton] {
            button.isEnabled = loaded
            button.toolTip = loaded ? button.accessibilityLabel() : MediaStrings.viewerAvailableAfterDownload
        }
        failureDim.isHidden = !(phase.isFailed && showsPicture)
        updateZoomControls()
        needsLayout = true
    }

    /// Hides or shows the failure's parts.
    private func setFailureHidden(_ hidden: Bool) {
        failureSymbol.isHidden = hidden
        failureTitle.isHidden = hidden
        failureReason.isHidden = hidden
        retry.isHidden = hidden
    }

    /// Whether `image` has more than one frame.
    static func isAnimated(_ image: NSImage) -> Bool {
        image.representations.contains { rep in
            ((rep as? NSBitmapImageRep)?.value(forProperty: .frameCount) as? Int ?? 1) > 1
        }
    }

    /// Play: the still animated picture plays once and Play goes.
    package func playOnce() {
        for rep in picture.imageView.image?.representations ?? [] {
            (rep as? NSBitmapImageRep)?.setProperty(.loopCount, withValue: 1)
        }
        picture.imageView.animates = true
        playButton.isHidden = true
    }

    /// The size the picture is laid out at: the original's declared size, else the preview's own.
    static func pictureSize(item: MediaViewerItem, preview: CGImage?) -> CGSize? {
        if let declared = item.declaredSize {
            return declared.cgSize
        }
        return preview.map { CGSize(width: $0.width, height: $0.height) }
    }

    // MARK: Layout

    /// Places every part (C71's geometry): the header under the toolbar band, the arrows at the sides, the picture
    /// between them, the zoom capsule 16 pt above the foot.
    override package func layout() {
        super.layout()
        // The symbols take the viewer's own text colour, resolved, so a glass bezel draws them in every render.
        let ink = FabricColor.resolved(.viewerText, in: DesignAppearance(effectiveAppearance, contrast: contrast)).color
        for button in [saveButton, copyButton, shareButton, moreButton, closeButton, previousButton, nextButton, zoomOutButton, fitButton, zoomInButton] {
            button.contentTintColor = ink
        }
        let top = safeAreaInsets.top
        let width = bounds.width
        let headerMid = top + Self.headerHeight / 2
        avatar.frame = CGRect(x: Self.inset, y: headerMid - Self.avatarSide / 2, width: Self.avatarSide, height: Self.avatarSide)
        let actions = [saveButton, copyButton, shareButton].filter { !$0.isHidden }
        let capsuleWidth = CGFloat(actions.count) * Self.controlSide
        let controlsWidth = capsuleWidth + 8 + Self.controlSide + 16 + Self.controlSide
        controls.frame = CGRect(x: width - Self.inset - controlsWidth, y: headerMid - Self.controlSide / 2, width: controlsWidth, height: Self.controlSide)
        actionsCapsule.frame = CGRect(x: 0, y: 0, width: capsuleWidth, height: Self.controlSide)
        for (index, button) in actions.enumerated() {
            button.frame = CGRect(x: CGFloat(index) * Self.controlSide, y: 0, width: Self.controlSide, height: Self.controlSide)
        }
        moreButton.frame = CGRect(x: capsuleWidth + 8, y: 0, width: Self.controlSide, height: Self.controlSide)
        closeButton.frame = CGRect(x: controlsWidth - Self.controlSide, y: 0, width: Self.controlSide, height: Self.controlSide)
        let textX = avatar.frame.maxX + 10
        let textWidth = max(0, controls.frame.minX - 16 - textX)
        title.frame = CGRect(x: textX, y: headerMid - 20, width: textWidth, height: 20)
        subtitle.frame = CGRect(x: textX, y: headerMid + 1, width: textWidth, height: 18)

        let pictureTop = top + Self.headerHeight
        let area = CGRect(x: Self.sideRoom, y: pictureTop, width: max(0, width - 2 * Self.sideRoom), height: max(0, bounds.height - pictureTop - Self.footRoom))
        picture.frame = area
        paging.frame = CGRect(x: 0, y: area.midY - Self.arrowSide / 2, width: width, height: Self.arrowSide)
        previousButton.frame = CGRect(x: Self.inset, y: 0, width: Self.arrowSide, height: Self.arrowSide)
        nextButton.frame = CGRect(x: width - Self.inset - Self.arrowSide, y: 0, width: Self.arrowSide, height: Self.arrowSide)
        let zoomWidth = 3 * Self.controlSide + 8
        zoomControls.frame = CGRect(x: (width - zoomWidth) / 2, y: bounds.height - 16 - Self.controlSide, width: zoomWidth, height: Self.controlSide)
        zoomCapsule.frame = zoomControls.bounds
        for (index, button) in [zoomOutButton, fitButton, zoomInButton].enumerated() {
            button.frame = CGRect(x: 4 + CGFloat(index) * Self.controlSide, y: 0, width: Self.controlSide, height: Self.controlSide)
        }

        let shown = shownPictureFrame()
        failureDim.frame = shown
        playButton.frame = CGRect(x: shown.maxX - 6 - MediaViewerPlayButton.side, y: shown.maxY - 6 - MediaViewerPlayButton.side,
                                  width: MediaViewerPlayButton.side, height: MediaViewerPlayButton.side)
        progressBar.frame = CGRect(x: shown.minX, y: shown.maxY - Self.barHeight, width: shown.width, height: Self.barHeight)
        spinner.frame = CGRect(x: area.midX - 16, y: area.midY - 16, width: 32, height: 32)
        let failureWidth = min(420, area.width)
        failureSymbol.frame = CGRect(x: area.midX - 16, y: area.midY - 64, width: 32, height: 28)
        failureTitle.frame = CGRect(x: area.midX - failureWidth / 2, y: area.midY - 26, width: failureWidth, height: 20)
        let reasonHeight = ceil(failureReason.cell?.cellSize(forBounds: CGRect(x: 0, y: 0, width: failureWidth, height: 200)).height ?? 18)
        failureReason.frame = CGRect(x: area.midX - failureWidth / 2, y: area.midY - 2, width: failureWidth, height: reasonHeight)
        let retryWidth = retryGlassWidth
        retry.frame = CGRect(x: area.midX - retryWidth / 2, y: failureReason.frame.maxY + 14, width: retryWidth, height: Self.controlSide)
        retryButton.frame = retry.bounds
        placeOpaqueShapes()
    }

    /// Try Again's width as its glass capsule draws it, whether or not the glass shows: under Reduce Transparency the
    /// opaque shape keeps the glass's frame (DESIGN.md 2.9.9), though a borderless button fits narrower.
    private lazy var retryGlassWidth: CGFloat = Self.glassCapsuleWidth(of: MediaStrings.viewerTryAgain)

    /// The width of a large glass capsule button titled `title`, as `retry` lays Try Again out: at least 96 pt.
    private static func glassCapsuleWidth(of title: String) -> CGFloat {
        let button = KeyStopButton()
        button.bezelStyle = .glass
        button.borderShape = .capsule
        button.controlSize = .large
        button.title = title
        return max(96, button.fittingSize.width + 24)
    }

    // MARK: Reduce Transparency (DESIGN.md 2.9.9)

    /// The views that draw the controls' glass: the five glass buttons draw their own bezel; the two capsules' contents
    /// cover their glass in the opaque form.
    private var glassShapes: [NSView] {
        [moreButton, closeButton, previousButton, nextButton, retryButton, actionsCapsule.contentView, zoomCapsule.contentView].compactMap { $0 }
    }

    /// The buttons whose bezel is glass, with the shape it takes.
    private var glassButtons: [(KeyStopButton, NSControl.BorderShape)] {
        [(moreButton, .circle), (closeButton, .circle), (previousButton, .circle), (nextButton, .circle), (retryButton, .capsule)]
    }

    /// Gives every glass control the form `transparency` asks for: the glass bezel, or none over an opaque shape.
    private func applyTransparency() {
        let reduced = transparency == .reduced
        for (button, shape) in glassButtons {
            button.isBordered = !reduced
            if !reduced {
                button.bezelStyle = .glass
                button.borderShape = shape
            }
        }
        for view in glassShapes {
            view.wantsLayer = true
            if reduced, view.layer?.sublayers?.contains(where: { $0 is InsideEdgeLayer }) != true {
                view.layer?.addSublayer(InsideEdgeLayer())
            }
        }
        needsLayout = true
    }

    /// The opaque shapes' fill and edge at their laid-out frames, in the viewer's own (dark) appearance; nothing on
    /// glass.
    private func placeOpaqueShapes() {
        let appearance = DesignAppearance(effectiveAppearance, contrast: contrast)
        let reduced = transparency == .reduced
        let fill = FabricColor.resolved(.floatingPillOpaque, in: appearance).color.cgColor
        let hairline = FabricColor.resolved(.hairline, in: appearance).color.cgColor
        for view in glassShapes {
            guard let layer = view.layer else {
                continue
            }
            let radius = min(view.bounds.width, view.bounds.height) / 2
            layer.backgroundColor = reduced ? fill : nil
            layer.cornerRadius = reduced ? radius : 0
            let edge = layer.sublayers?.lazy.compactMap { $0 as? InsideEdgeLayer }.first
            edge?.place(in: view.bounds, radius: radius, width: reduced ? 1 : 0, colour: hairline)
        }
    }

    /// Where the picture shows in the viewer: its scaled size, centred in its area, clipped to it.
    package func shownPictureFrame() -> CGRect {
        let area = picture.frame
        guard let zoom = picture.zoom, zoom.picture.width > 0 else {
            return area
        }
        let width = min(area.width, CGFloat(zoom.picture.width * zoom.scale))
        let height = min(area.height, CGFloat(zoom.picture.height * zoom.scale))
        return CGRect(x: area.midX - width / 2, y: area.midY - height / 2, width: width, height: height)
    }

    // MARK: Zoom controls

    /// The zoom capsule's states follow the scale; a video has no zoom.
    private func updateZoomControls() {
        let zoom = picture.zoom
        zoomControls.isHidden = item?.kind != .image || !showsPicture
        zoomInButton.isEnabled = zoom?.canZoomIn ?? false
        zoomOutButton.isEnabled = zoom?.canZoomOut ?? false
        let fitted = zoom?.isFitted ?? true
        let fitTitle = fitted ? MediaStrings.viewerActualSize : MediaStrings.viewerZoomToFit
        fitButton.image = FabricSymbol.image(SymbolUse(fitted ? .arrowUpLeftAndArrowDownRight : .arrowDownRightAndArrowUpLeft, 15))
        fitButton.setVoiceOverLabel(fitTitle)
        fitButton.toolTip = fitTitle
        fitButton.isEnabled = zoom.map { abs($0.fitted - 1) > 0.001 || !$0.isFitted } ?? false
        updatePictureAccessibility()
    }

    /// VoiceOver's name of the picture: the file name, the message's description when it has one, and the zoom.
    private func updatePictureAccessibility() {
        guard let item else {
            return
        }
        var parts = [item.fileName]
        if let caption = item.media.caption.map({ _ in item.media.body.revealForDisplay() }) {
            parts.append(caption)
        }
        if let zoom = picture.zoom, item.kind == .image {
            parts.append(zoom.isFitted ? MediaStrings.viewerFitted : L10n.mediaViewerZoomed(percent: Int((zoom.scale * 100).rounded())))
        }
        if place.1 > 1 {
            parts.append(L10n.mediaViewerPosition(position: place.0, count: place.1))
        }
        picture.imageView.setVoiceOverLabel(parts.joined(separator: ", "))
        picture.imageView.viewerActions = pictureActions()
    }

    /// The picture's custom actions (C71): Zoom In, Zoom Out, Actual Size and Zoom to Fit on a shown image, Previous
    /// Picture and Next Picture, each only while it can act; each acts once VoiceOver's call has its answer, as a
    /// message row's do (`TimelineMessageElement.afterAnswering`), since a page or a zoom changes the elements.
    private func pictureActions() -> [NSAccessibilityCustomAction] {
        var offered: [(String, MediaViewerCommand)] = []
        if item?.kind == .image, showsPicture, let zoom = picture.zoom {
            if zoom.canZoomIn {
                offered.append((MediaStrings.viewerZoomIn, .zoomIn))
            }
            if zoom.canZoomOut {
                offered.append((MediaStrings.viewerZoomOut, .zoomOut))
            }
            if abs(zoom.scale - 1) > 0.001 {
                offered.append((MediaStrings.viewerActualSize, .actualSize))
            }
            if !zoom.isFitted {
                offered.append((MediaStrings.viewerZoomToFit, .zoomToFit))
            }
        }
        if !previousButton.isHidden {
            offered.append((MediaStrings.viewerPrevious, .previous))
        }
        if !nextButton.isHidden {
            offered.append((MediaStrings.viewerNext, .next))
        }
        return offered.map { name, command in
            NSAccessibilityCustomAction(name: name) { [weak self] in
                TimelineMessageElement.afterAnswering { self?.onCommand(command) }
                return true
            }
        }
    }

    /// Tells VoiceOver where the shown picture stands, while it runs and there are several: "3 of 12" on opening, the
    /// file name and the place on a new page (C71).
    package func announcePlace(paging: Bool) {
        guard screenReader.state == .running, place.1 > 1, let item else {
            return
        }
        let spot = L10n.mediaViewerPosition(position: place.0, count: place.1)
        poster.announce(paging ? item.fileName + ", " + spot : spot, priority: .medium, from: picture.imageView)
    }

    // MARK: Building

    /// The header's picture and two lines.
    private func buildHeader() {
        title.font = FabricFont.font(size: 15, weight: .bold, design: .standard)
        title.textColor = FabricColor.color(.viewerText)
        title.lineBreakMode = .byTruncatingMiddle
        subtitle.font = FabricFont.font(size: 13, weight: .regular, design: .standard)
        subtitle.textColor = FabricColor.color(.viewerSecondaryText)
        subtitle.lineBreakMode = .byTruncatingTail
        avatar.setAccessibilityElement(false)
        for view in [avatar, title, subtitle] {
            addSubview(view)
        }
    }

    /// The glass controls: the actions capsule, More and Close; the arrows; the zoom capsule.
    private func buildControls() {
        controls.identifier = NSUserInterfaceItemIdentifier("fabric.design.media-viewer-controls")
        controls.spacing = 0
        actionsCapsule.cornerRadius = Self.controlSide / 2
        let actions = NSView()
        for button in [saveButton, copyButton, shareButton] {
            actions.addSubview(button)
        }
        actionsCapsule.contentView = actions
        let row = NSView()
        row.addSubview(actionsCapsule)
        row.addSubview(moreButton)
        row.addSubview(closeButton)
        controls.contentView = row
        addSubview(controls)

        paging.identifier = NSUserInterfaceItemIdentifier("fabric.design.media-viewer-paging")
        paging.spacing = 0
        let arrows = PassThroughView()
        arrows.addSubview(previousButton)
        arrows.addSubview(nextButton)
        paging.contentView = arrows

        zoomControls.identifier = NSUserInterfaceItemIdentifier("fabric.design.media-viewer-zoom")
        zoomControls.spacing = 0
        zoomCapsule.cornerRadius = Self.controlSide / 2
        let zoomRow = NSView()
        for button in [zoomOutButton, fitButton, zoomInButton] {
            zoomRow.addSubview(button)
        }
        zoomCapsule.contentView = zoomRow
        let zoomHost = NSView()
        zoomHost.addSubview(zoomCapsule)
        zoomControls.contentView = zoomHost

        let commands: [(NSButton, MediaViewerCommand)] = [
            (saveButton, .save), (copyButton, .copy), (shareButton, .share), (moreButton, .more), (closeButton, .close),
            (previousButton, .previous), (nextButton, .next), (zoomOutButton, .zoomOut), (zoomInButton, .zoomIn), (fitButton, .zoomToFit),
            (retryButton, .tryAgain),
        ]
        for (button, command) in commands {
            button.target = self
            button.action = #selector(controlClicked(_:))
            button.tag = MediaViewerCommand.allCases.firstIndex(of: command) ?? 0
        }
    }

    /// The picture, its bar and the indicator.
    private func buildPicture() {
        picture.onBackgroundClick = { [weak self] in self?.onCommand(.close) }
        picture.onZoom = { [weak self] _ in
            self?.updateZoomControls()
            self?.needsLayout = true
        }
        spinner.style = .spinning
        spinner.controlSize = .regular
        spinner.isDisplayedWhenStopped = false
        spinner.setAccessibilityLabel(MediaStrings.viewerLoading)
        progressBar.setAccessibilityLabel(MediaStrings.viewerLoading)
        addSubview(picture)
        // A layer of its own from the start, so the original replacing the preview crossfades whether or not the
        // window has drawn yet.
        picture.imageView.wantsLayer = true
        playButton.isHidden = true
        playButton.target = self
        playButton.action = #selector(playClicked(_:))
        addSubview(playButton)
        addSubview(progressBar)
        addSubview(spinner)
        addSubview(paging)
        addSubview(zoomControls)
    }

    /// The failure's symbol, lines and Try Again.
    private func buildFailure() {
        failureSymbol.image = FabricSymbol.image(SymbolUse(.exclamationmarkTriangle, 28))
        failureSymbol.contentTintColor = FabricColor.color(.viewerSecondaryText)
        failureSymbol.hideFromVoiceOver()
        failureTitle.font = FabricFont.font(size: 15, weight: .semibold, design: .standard)
        failureTitle.textColor = FabricColor.color(.viewerText)
        failureTitle.alignment = .center
        failureReason.font = FabricFont.font(size: 13, weight: .regular, design: .standard)
        failureReason.textColor = FabricColor.color(.viewerSecondaryText)
        failureReason.alignment = .center
        retry.identifier = NSUserInterfaceItemIdentifier("fabric.design.media-viewer-retry")
        retry.spacing = 0
        retryButton.bezelStyle = .glass
        retryButton.borderShape = .capsule
        retryButton.controlSize = .large
        retryButton.title = MediaStrings.viewerTryAgain
        retryButton.setVoiceOverLabel(MediaStrings.viewerTryAgain)
        let retryHost = NSView()
        retryHost.addSubview(retryButton)
        retry.contentView = retryHost
        failureDim.isHidden = true
        for view in [failureDim, failureSymbol, failureTitle, failureReason, retry] {
            addSubview(view)
        }
        setFailureHidden(true)
    }

    /// Play was clicked.
    @objc private func playClicked(_ sender: NSButton) {
        playOnce()
    }

    /// A control was clicked.
    @objc private func controlClicked(_ sender: NSButton) {
        let all = MediaViewerCommand.allCases
        guard all.indices.contains(sender.tag) else {
            return
        }
        onCommand(all[sender.tag])
    }

    /// A symbol button drawn inside a glass capsule: borderless, the symbol in the label role.
    static func plainButton(_ symbol: SymbolName, _ label: String) -> KeyStopButton {
        let button = KeyStopButton()
        button.isBordered = false
        button.image = FabricSymbol.image(SymbolUse(symbol, 15))
        button.imagePosition = .imageOnly
        button.title = ""
        button.toolTip = label
        button.setVoiceOverLabel(label)
        return button
    }

    /// A glass circle with `symbol`.
    static func glassButton(_ symbol: SymbolName, _ label: String, side: CGFloat) -> KeyStopButton {
        let button = KeyStopButton()
        button.bezelStyle = .glass
        button.borderShape = .circle
        button.controlSize = side > 30 ? .extraLarge : .large
        button.image = FabricSymbol.image(SymbolUse(symbol, side > 30 ? 17 : 15, side > 30 ? .semibold : .regular))
        button.imagePosition = .imageOnly
        button.title = ""
        button.toolTip = label
        button.setVoiceOverLabel(label)
        return button
    }
}

/// The 3 pt loading bar (C71): `viewerText` over `viewerProgressTrack`; a fraction when the size is known, otherwise a
/// segment that runs along the track.
@MainActor
package final class MediaViewerProgressBar: NSView {
    /// The fill.
    private let fill = CALayer()
    /// What it shows.
    package var progress: MediaViewerProgress = .waiting {
        didSet {
            update()
        }
    }

    /// An empty bar.
    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(fill)
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The track and the fill.
    override package var wantsUpdateLayer: Bool {
        true
    }

    /// Colours the track and the fill.
    override package func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = FabricColor.color(.viewerProgressTrack).cgColor
            fill.backgroundColor = FabricColor.color(.viewerText).cgColor
        }
    }

    /// Lays the fill out for the progress.
    override package func layout() {
        super.layout()
        update()
    }

    /// The fill's frame and motion.
    private func update() {
        fill.removeAnimation(forKey: "run")
        switch progress {
        case .downloading(.some(let fraction)):
            fill.frame = CGRect(x: 0, y: 0, width: bounds.width * min(1, max(0, fraction)), height: bounds.height)
            setAccessibilityValue(NSNumber(value: fraction))
        case .finishing:
            fill.frame = bounds
            setAccessibilityValue(NSNumber(value: 1))
        case .waiting, .downloading(.none):
            let segment = bounds.width / 4
            fill.frame = CGRect(x: 0, y: 0, width: segment, height: bounds.height)
            setAccessibilityValue(nil)
            guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, bounds.width > 0 else {
                return
            }
            let run = CABasicAnimation(keyPath: "position.x")
            run.fromValue = -segment / 2
            run.toValue = bounds.width + segment / 2
            run.duration = 1.2
            run.repeatCount = .infinity
            fill.add(run, forKey: "run")
        }
    }

    /// Whether the bar runs without a value (tests read it).
    package var isIndeterminate: Bool {
        switch progress {
        case .waiting, .downloading(.none): true
        case .downloading(.some), .finishing: false
        }
    }
}

/// The viewer's Play (C71): a 24 pt `mediaDim` circle with `play.fill` in white, as C42's inline Play.
@MainActor
package final class MediaViewerPlayButton: KeyStopButton {
    /// The circle's side.
    static let side: CGFloat = 24

    /// A Play circle.
    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: Self.side, height: Self.side))
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = Self.side / 2
        image = FabricSymbol.image(SymbolUse(.playFill, 11))
        imagePosition = .imageOnly
        title = ""
        contentTintColor = .white
        toolTip = MediaStrings.viewerPlay
        setVoiceOverLabel(MediaStrings.viewerPlay)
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

/// `mediaDim` over a picture: the failed original's preview (C71).
@MainActor
final class MediaDimView: NSView {
    /// Draws the dim.
    override func draw(_ dirtyRect: NSRect) {
        FabricColor.color(.mediaDim).setFill()
        dirtyRect.fill()
    }

    /// The dim is decoration: clicks reach the picture and the backdrop.
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

/// A view whose own area takes no clicks, so the arrows' row lets clicks between the arrows reach the picture and the
/// backdrop.
@MainActor
final class PassThroughView: NSView {
    /// Only the arrows take clicks.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}

/// The viewer's reading of a phase.
extension MediaViewerPhase {
    /// Whether the original failed.
    var isFailed: Bool {
        if case .failed = self {
            return true
        }
        return false
    }
}

/// A sender's label as the viewer's header writes it.
extension SenderLabel {
    /// The label as user text, for strings that isolate it.
    var userText: UserText {
        switch self {
        case .named(let name): name
        case .userId(let user): UserText(user.rawValue)
        }
    }
}

/// A glass container whose own area takes no clicks: the arrows' container spans the viewer's width, and a click
/// between the arrows reaches the picture or the backdrop.
@MainActor
final class PassThroughGlassContainer: NSGlassEffectContainerView {
    /// Only the arrows take clicks.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self || hit === contentView ? nil : hit
    }
}
