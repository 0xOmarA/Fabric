public import AppKit

/// What a viewer control asks for.
nonisolated package enum MediaViewerCommand: Sendable, Hashable, CaseIterable {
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
open class MediaViewerPane: NSView {
    // MARK: Parts

    /// The picture.
    package let picture = MediaViewerPictureView()
    /// Provides the coordinate space AppKit uses for hit testing.
    private weak var host: NSView?
    /// The solid matte under the opening fade stays opaque until the live picture and header are visible.
    private let transitionBackdrop = NSView()
    /// The native playback view installed by the host, when its item is ready.
    private var playbackView: NSView?
    private weak var playbackControls: NSView?

    /// Places keyboard-operable playback controls in the footer reserved below the picture.
    package func showPlaybackControls(_ controls: NSView?) {
        playbackControls?.removeFromSuperview()
        playbackControls = controls
        if let controls { addSubview(controls) }
        needsLayout = true
    }
    /// The sender's picture.
    private let avatar: NSView
    /// The file name line.
    package let title = NSTextField(labelWithString: "")
    /// "Sender · time".
    package let subtitle = NSTextField(labelWithString: "")
    /// The actions capsule, More and Close: region `media-viewer-controls`.
    package let controls = NSGlassEffectContainerView()
    /// The capsule of Save…, Copy and Share.
    package let actionsCapsule = NSGlassEffectView()
    /// Save….
    package let saveButton: ActionButtonView
    /// Copy.
    package let copyButton: ActionButtonView
    /// Share.
    package let shareButton: ActionButtonView
    /// More.
    package let moreButton: ActionButtonView
    /// Close.
    package let closeButton: ActionButtonView
    /// The arrows: region `media-viewer-paging`.
    package let paging: NSGlassEffectContainerView = PassThroughGlassContainer()
    /// The older picture.
    package let previousButton: ActionButtonView
    /// The newer picture.
    package let nextButton: ActionButtonView
    /// The zoom capsule: region `media-viewer-zoom`.
    package let zoomControls = NSGlassEffectContainerView()
    /// The capsule's glass.
    private let zoomCapsule = NSGlassEffectView()
    /// Zoom Out.
    package let zoomOutButton: ActionButtonView
    /// Actual Size or Zoom to Fit.
    package let fitButton: ActionButtonView
    /// Zoom In.
    package let zoomInButton: ActionButtonView
    /// The manual Play or Stop control over an animated picture.
    package let playButton = MediaViewerPlayButton()
    /// The symbol and label the same button uses before and during the run.
    private let playFace: (image: NSImage?, title: String)
    /// The running animation's symbol and accessible name.
    private let stopFace: (image: NSImage?, title: String)
    /// The bitmap whose current frame AppKit displays.
    private var animation: NSBitmapImageRep?
    /// The original loop count, restored when turning autoplay on.
    private var originalLoops = 0
    /// The policy last applied to the current animation.
    private var autoplays: Bool?
    /// The host starts or stops one run and tracks when it finishes.
    package var onAnimationToggle: () -> Void = {}
    /// The loading bar over the viewer's backdrop.
    package let progressBar = MediaViewerProgressBar()
    /// The visible name of the progress shown while the preview is retained.
    private let loadingLabel = NSTextField(labelWithString: "")
    /// The indicator while there is nothing to show yet.
    package let spinner = NSProgressIndicator()
    /// The failure veil over a retained preview.
    private let failureDim = ViewerFailureVeil()
    /// The failure: its symbol.
    private let failureSymbol = NSImageView()
    /// The failure's line.
    package let failureTitle = NSTextField(labelWithString: "")
    /// The failure's reason.
    package let failureReason = NSTextField(wrappingLabelWithString: "")
    /// Try Again: region `media-viewer-retry`.
    package let retry = NSGlassEffectContainerView()
    /// The Try Again button.
    package let retryButton: ActionButtonView

    // MARK: State

    /// The display facts for the current item.
    private var content: MediaViewerContent?
    /// How the current image is presented.
    private var displayState: MediaViewerDisplayState = .loading(nil)
    /// The downloaded original can be saved even when decoding the preview failed.
    private var saveWithoutPreview = false
    /// Whether an image preview or original is visible.
    package private(set) var showsPicture = false
    /// Whether the original image has arrived.
    package private(set) var showsOriginal = false
    /// Hears every control.
    package var onCommand: (MediaViewerCommand) -> Void = { _ in }
    /// The place among the pictures, for VoiceOver: position and count.
    private var place: (Int, Int) = (1, 1)
    /// Fades an image replacing its preview where motion is allowed.
    package var fadeOriginal: (NSView) -> Void = { _ in }
    /// Posts the localized paging announcement while assistive technology is active.
    package var announce: (String, NSView) -> Void = { _, _ in }
    /// Delays accessibility actions until the accessibility call has answered.
    private let afterAnswering: (@escaping @MainActor () -> Void) -> Void
    /// Resolves semantic colours in the current appearance.
    private let palette: (NSAppearance, Bool) -> MediaViewerPalette
    /// Configures the reduced-transparency edge using the host's glass treatment.
    private let placeEdge: (NSView, CGFloat, NSColor?) -> Void
    /// Returns localized control titles.
    private let controlTitle: (MediaViewerCommand) -> String
    /// Returns the host's button, with its native keyboard policy.
    private let makeButton: () -> ActionButtonView
    /// The actual-size glyph for the fit toggle.
    private let actualSizeImage: NSImage?
    /// The alternative glyph for the fit toggle.
    private let zoomToFitImage: NSImage?
    /// Explains why actions are disabled while an original is loading.
    private let waitingForDownload: String
    /// Reduce Motion keeps an indeterminate progress segment still.
    package var reducesMotion = false {
        didSet { progressBar.reducesMotion = reducesMotion }
    }
    /// Increase Contrast applies to symbols, copy, and the opaque control shapes.
    package var increasesContrast = false {
        didSet { needsLayout = true }
    }
    /// Reduce Transparency, read on each picture shown: when enabled every glass control is an opaque shape in
    /// `floatingPillOpaque`'s dark value with a 1 pt `hairline` edge, the same frame and the same button (DESIGN.md
    /// 2.9.9), since the controls sit over a picture or a video that moves.
    package var reducesTransparency = false {
        didSet {
            if reducesTransparency != oldValue {
                applyTransparency()
            }
        }
    }

    /// A viewer with nothing shown.
    package init(
        avatar: NSView, controlTitle: @escaping (MediaViewerCommand) -> String, playTitle: String, stopTitle: String, loadingTitle: String,
        waitingForDownload: String, makeButton: @escaping () -> ActionButtonView,
        symbol: (String, CGFloat, NSFont.Weight) -> NSImage?,
        fonts: MediaViewerFonts, palette: @escaping (NSAppearance, Bool) -> MediaViewerPalette,
        placeEdge: @escaping (NSView, CGFloat, NSColor?) -> Void,
        afterAnswering: @escaping (@escaping @MainActor () -> Void) -> Void
    ) {
        self.avatar = avatar
        self.controlTitle = controlTitle
        self.waitingForDownload = waitingForDownload
        self.makeButton = makeButton
        self.palette = palette
        self.placeEdge = placeEdge
        self.afterAnswering = afterAnswering
        zoomToFitImage = symbol("arrow.down.right.and.arrow.up.left", MediaViewerMetrics.controlGlyph, .regular)
        saveButton = Self.button(makeButton(), symbol("square.and.arrow.down", MediaViewerMetrics.controlGlyph, .regular), controlTitle(.save))
        copyButton = Self.button(makeButton(), symbol("doc.on.doc", MediaViewerMetrics.controlGlyph, .regular), controlTitle(.copy))
        shareButton = Self.button(makeButton(), symbol("square.and.arrow.up", MediaViewerMetrics.controlGlyph, .regular), controlTitle(.share))
        moreButton = Self.button(makeButton(), symbol("ellipsis", MediaViewerMetrics.controlGlyph, .regular), controlTitle(.more), glass: .large)
        closeButton = Self.button(makeButton(), symbol("xmark", MediaViewerMetrics.controlGlyph, .regular), controlTitle(.close), glass: .large)
        previousButton = Self.button(makeButton(), symbol("chevron.left", MediaViewerMetrics.arrowGlyph, .semibold), controlTitle(.previous), glass: .extraLarge)
        nextButton = Self.button(makeButton(), symbol("chevron.right", MediaViewerMetrics.arrowGlyph, .semibold), controlTitle(.next), glass: .extraLarge)
        zoomOutButton = Self.button(makeButton(), symbol("minus.magnifyingglass", MediaViewerMetrics.controlGlyph, .regular), controlTitle(.zoomOut))
        actualSizeImage = symbol("arrow.up.left.and.arrow.down.right", MediaViewerMetrics.controlGlyph, .regular)
        fitButton = Self.button(makeButton(), actualSizeImage, controlTitle(.actualSize))
        zoomInButton = Self.button(makeButton(), symbol("plus.magnifyingglass", MediaViewerMetrics.controlGlyph, .regular), controlTitle(.zoomIn))
        playFace = (symbol("play.fill", MediaViewerMetrics.playGlyph, .regular), playTitle)
        stopFace = (symbol("stop.fill", MediaViewerMetrics.playGlyph, .regular), stopTitle)
        retryButton = makeButton()
        super.init(frame: .zero)
        appearance = NSAppearance(named: .darkAqua)
        // A layer of its own, so a page crossfades the header and the picture together (`MediaViewer.fade`).
        wantsLayer = true
        identifier = NSUserInterfaceItemIdentifier("fabric.design.media-viewer")
        buildHeader(fonts)
        buildControls()
        buildPicture(loadingTitle, font: fonts.secondary)
        buildFailure(
            fonts, symbol: symbol("exclamationmark.triangle", MediaViewerMetrics.failureGlyph, .regular))
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    /// Views are built in code only.
    public required init?(coder: NSCoder) {
        nil
    }

    /// Installs an opaque matte before the viewer so its entrance cannot reveal the conversation.
    package func install(in host: NSView) {
        self.host = host
        frame = host.bounds
        autoresizingMask = [.width, .height]
        transitionBackdrop.frame = frame
        transitionBackdrop.autoresizingMask = autoresizingMask
        transitionBackdrop.wantsLayer = true
        transitionBackdrop.layer?.backgroundColor = palette(viewerAppearance, increasesContrast).backdrop.cgColor
        transitionBackdrop.setAccessibilityElement(false)
        host.addSubview(transitionBackdrop, positioned: .above, relativeTo: nil)
        host.addSubview(self, positioned: .above, relativeTo: transitionBackdrop)
    }

    /// Takes away the live viewer and the opening matte together.
    package func uninstall() {
        removeFromSuperview()
        transitionBackdrop.removeFromSuperview()
        host = nil
    }

    /// Top-left origin, as the field.
    override public var isFlipped: Bool {
        true
    }

    /// The viewer takes the keyboard while it shows.
    override public var acceptsFirstResponder: Bool {
        true
    }

    /// The click that only brings the window forward closes nothing.
    override public func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        false
    }

    /// Viewer chrome always resolves in dark appearance, including in offscreen light hosts.
    private var viewerAppearance: NSAppearance {
        NSAppearance(named: .darkAqua) ?? effectiveAppearance
    }

    /// Draws `viewerBackdrop` over everything under the viewer, as the delete modal's scrim draws its own.
    override public func draw(_ dirtyRect: NSRect) {
        palette(viewerAppearance, increasesContrast).backdrop.setFill()
        dirtyRect.fill()
    }

    /// Tracks the same click across the outside scrim and the blank clip around the picture.
    private var backdropClick = ClickRelease()

    /// Remembers a possible backdrop click until the pointer is released.
    override public func mouseDown(with event: NSEvent) {
        backdropClick.press(inside: backdropContains(event))
    }

    /// A release over the image, a button, or outside the viewer cancels a backdrop press.
    override public func mouseUp(with event: NSEvent) {
        if backdropClick.release(inside: backdropContains(event)) {
            onCommand(.close)
        }
    }

    /// AppKit hit testing distinguishes the actual visible image and controls from their surrounding blank area.
    private func backdropContains(_ event: NSEvent) -> Bool {
        guard let hit = viewerHit(at: event.locationInWindow) else { return false }
        if hit === self || hit === picture.contentView || hit === picture || hit.isDescendant(of: avatar) {
            return true
        }
        return hit === title || hit === subtitle || (!showsPicture && hit === picture.imageView)
    }

    /// The view at a window-coordinate point in this overlay.
    private func viewerHit(at point: CGPoint) -> NSView? {
        hitTest(host?.convert(point, from: nil) ?? point)
    }

    /// Chooses the cursor for the visible pan area or for the control under the release.
    package func panReleaseCursor(at point: CGPoint) -> NSCursor {
        guard let hit = viewerHit(at: point) else { return .arrow }
        if hit === picture.imageView, picture.zoom?.overfills == true { return .openHand }
        let buttons = [saveButton, copyButton, shareButton, moreButton, closeButton, previousButton, nextButton, playButton, retryButton] + zoomButtons
        if buttons.contains(where: { $0.isEnabled && (hit === $0 || hit.isDescendant(of: $0)) }) {
            return .pointingHand
        }
        return .arrow
    }

    // MARK: Showing

    /// Opens a display item. Available actions and the sender portrait come from the host.
    package func show(
        _ content: MediaViewerContent, preview: CGImage?, position: Int, count: Int, hasPrevious: Bool, hasNext: Bool
    ) {
        self.content = content
        place = (position, count)
        title.stringValue = content.name
        subtitle.stringValue = content.subtitle
        previousButton.isHidden = !hasPrevious
        nextButton.isHidden = !hasNext
        saveButton.isHidden = !content.actions.contains(.save)
        copyButton.isHidden = !content.actions.contains(.copy)
        shareButton.isHidden = !content.actions.contains(.share)
        actionsCapsule.isHidden = saveButton.isHidden && copyButton.isHidden && shareButton.isHidden
        showsOriginal = false
        playButton.isHidden = true
        picture.imageView.animates = false
        animation = nil
        autoplays = nil
        showManualAnimationFace(playing: false)
        let size = pictureSize(preview: preview)
        if let preview, let size {
            picture.show(NSImage(cgImage: preview, size: size), size: size, keepingScale: false)
            showsPicture = true
        } else {
            picture.show(nil, size: size ?? .zero, keepingScale: false)
            showsPicture = false
        }
        setAccessibilityLabel(content.accessibilityLabel)
        display(.loading(nil))
    }

    /// Places the ready native player in the picture viewport and keeps it fitted on resize.
    package func showPlayer(_ player: NSView?) {
        guard player !== playbackView else { return }
        playbackView?.removeFromSuperview()
        playbackView = player
        if let player {
            player.frame = shownPictureFrame()
            addSubview(player, positioned: .above, relativeTo: picture)
        }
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
        guard content != nil, !showsPicture, let size = pictureSize(preview: preview) else {
            return
        }
        picture.show(NSImage(cgImage: preview, size: size), size: size, keepingScale: false)
        showsPicture = true
        display(displayState, saveWithoutPreview: saveWithoutPreview)
        needsLayout = true
    }

    /// Shows the original `image` of the shown picture in place of its preview, in one crossfade (none under Reduce
    /// Motion), keeping the zoom.
    package func showOriginal(_ image: NSImage, reducesMotion: Bool = false, autoplay: Bool = true) {
        guard let content else {
            return
        }
        let size = content.size ?? image.size
        let wasShowing = showsPicture
        animation = Self.animatedBitmap(in: image)
        originalLoops = animation?.value(forProperty: .loopCount) as? Int ?? 0
        autoplays = nil
        picture.show(image, size: size, keepingScale: wasShowing)
        applyAnimationAutoplay(autoplay)
        if wasShowing, !reducesMotion {
            fadeOriginal(picture.imageView)
        }
        showsPicture = true
        showsOriginal = true
        display(.shown)
    }

    /// Takes `phase`: the bar and its value while loading, the indicator while nothing shows yet, the failure state.
    package func display(_ phase: MediaViewerDisplayState, saveWithoutPreview: Bool = false) {
        displayState = phase
        self.saveWithoutPreview = saveWithoutPreview
        switch phase {
        case .loading(let progress):
            let showBar = showsPicture && content?.isImage == true
            progressBar.isHidden = !showBar
            progressBar.progress = progress
            spinner.isHidden = showBar
            if showBar {
                spinner.stopAnimation(nil)
            } else {
                spinner.startAnimation(nil)
            }
            setFailureHidden(true)
        case .shown:
            progressBar.isHidden = true
            progressBar.refreshAnimation()
            spinner.isHidden = true
            spinner.stopAnimation(nil)
            setFailureHidden(true)
        case .failed(let reason, let canRetry):
            progressBar.isHidden = true
            progressBar.refreshAnimation()
            spinner.isHidden = true
            spinner.stopAnimation(nil)
            failureTitle.stringValue = content?.failureTitle ?? ""
            failureReason.stringValue = reason
            setFailureHidden(false)
            retry.isHidden = !canRetry
        }
        loadingLabel.isHidden = progressBar.isHidden
        let loaded = phase == .shown
        saveButton.isEnabled = loaded || saveWithoutPreview
        copyButton.isEnabled = loaded
        for button in [saveButton, copyButton] {
            button.toolTip = button.isEnabled ? button.accessibilityLabel() : waitingForDownload
        }
        failureDim.isHidden = !(phase.isFailure && showsPicture)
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
    package static func isAnimated(_ image: NSImage) -> Bool {
        animatedBitmap(in: image) != nil
    }

    /// Uses AppKit's animated bitmap for the picture in its original size.
    private static func animatedBitmap(in image: NSImage) -> NSBitmapImageRep? {
        image.representations.lazy.compactMap { $0 as? NSBitmapImageRep }.first {
            ($0.value(forProperty: .frameCount) as? Int ?? 1) > 1
        }
    }

    /// Applies the effective policy to the current picture and gives back Play when autoplay turns off.
    package func applyAnimationAutoplay(_ autoplay: Bool) {
        guard let animation, autoplays != autoplay else { return }
        autoplays = autoplay
        finishManualAnimation()
        animation.setProperty(.loopCount, withValue: originalLoops)
        picture.imageView.animates = autoplay
        playButton.isHidden = autoplay
    }

    /// Starts one native loop, keeping the action in place so it can stop the run.
    package func beginManualAnimation() -> Bool {
        guard autoplays == false, let animation else { return false }
        animation.setProperty(.loopCount, withValue: 1)
        showManualAnimationFace(playing: true)
        picture.imageView.animates = true
        return true
    }

    /// Stops at the first frame and leaves the picture and zoom in place.
    package func finishManualAnimation() {
        picture.imageView.animates = false
        animation?.setProperty(.currentFrame, withValue: 0)
        picture.imageView.needsDisplay = true
        showManualAnimationFace(playing: false)
    }

    /// Changes only the symbol and name of the native control, so focus stays with it.
    private func showManualAnimationFace(playing: Bool) {
        let face = playing ? stopFace : playFace
        playButton.image = face.image
        playButton.toolTip = face.title
        Self.label(playButton, face.title)
    }

    /// The size the picture is laid out at: the original's declared size, else the preview's own.
    private func pictureSize(preview: CGImage?) -> CGSize? {
        content?.size ?? preview.map { CGSize(width: $0.width, height: $0.height) }
    }

    // MARK: Layout

    /// Places every part (C71's geometry): the header under the toolbar band, the arrows at the sides, the picture
    /// between them, the zoom capsule 16 pt above the foot.
    override public func layout() {
        super.layout()
        // The symbols take the viewer's own text colour, resolved, so a glass bezel draws them in every render.
        let colours = palette(viewerAppearance, increasesContrast)
        let ink = colours.text
        title.textColor = ink
        subtitle.textColor = colours.secondaryText
        failureTitle.textColor = ink
        failureReason.textColor = colours.secondaryText
        failureSymbol.contentTintColor = colours.secondaryText
        loadingLabel.textColor = colours.secondaryText
        failureDim.colour = colours.failureVeil
        progressBar.apply(track: colours.progressTrack, fill: ink)
        let playFill = colours.playFill
        playButton.plateColour = { MediaViewerPlayButton.fill(playFill, for: $0) }
        playButton.contentTintColor = ink
        for button in [saveButton, copyButton, shareButton, moreButton, closeButton, previousButton, nextButton, zoomOutButton, fitButton, zoomInButton] {
            button.contentTintColor = ink
        }
        inkRetry(ink)
        let top = safeAreaInsets.top
        let width = bounds.width
        let headerMid = top + MediaViewerMetrics.headerHeight / 2
        avatar.frame = CGRect(x: MediaViewerMetrics.inset, y: headerMid - MediaViewerMetrics.avatarSide / 2, width: MediaViewerMetrics.avatarSide, height: MediaViewerMetrics.avatarSide)
        let actions = [saveButton, copyButton, shareButton].filter { !$0.isHidden }
        let capsuleWidth = CGFloat(actions.count) * MediaViewerMetrics.controlSide
        let moreOffset = actions.isEmpty ? 0 : capsuleWidth + MediaViewerMetrics.actionGap
        let controlsWidth = moreOffset + 2 * MediaViewerMetrics.controlSide + MediaViewerMetrics.inset
        controls.frame = CGRect(x: width - MediaViewerMetrics.inset - controlsWidth, y: headerMid - MediaViewerMetrics.controlSide / 2, width: controlsWidth, height: MediaViewerMetrics.controlSide)
        actionsCapsule.frame = CGRect(x: 0, y: 0, width: capsuleWidth, height: MediaViewerMetrics.controlSide)
        for (index, button) in actions.enumerated() {
            button.frame = CGRect(x: CGFloat(index) * MediaViewerMetrics.controlSide, y: 0, width: MediaViewerMetrics.controlSide, height: MediaViewerMetrics.controlSide)
        }
        moreButton.frame = CGRect(x: moreOffset, y: 0, width: MediaViewerMetrics.controlSide, height: MediaViewerMetrics.controlSide)
        closeButton.frame = CGRect(x: controlsWidth - MediaViewerMetrics.controlSide, y: 0, width: MediaViewerMetrics.controlSide, height: MediaViewerMetrics.controlSide)
        let textX = avatar.frame.maxX + MediaViewerMetrics.avatarGap
        let textWidth = max(0, controls.frame.minX - MediaViewerMetrics.inset - textX)
        title.frame = CGRect(x: textX, y: headerMid - MediaViewerMetrics.titleLine, width: textWidth, height: MediaViewerMetrics.titleLine)
        subtitle.frame = CGRect(x: textX, y: headerMid + MediaViewerMetrics.lineOffset, width: textWidth, height: MediaViewerMetrics.subtitleLine)

        let pictureTop = top + MediaViewerMetrics.headerHeight
        let area = CGRect(x: MediaViewerMetrics.sideRoom, y: pictureTop, width: max(0, width - 2 * MediaViewerMetrics.sideRoom), height: max(0, bounds.height - pictureTop - MediaViewerMetrics.footRoom))
        picture.frame = area
        paging.frame = CGRect(x: 0, y: area.midY - MediaViewerMetrics.arrowSide / 2, width: width, height: MediaViewerMetrics.arrowSide)
        previousButton.frame = CGRect(x: MediaViewerMetrics.inset, y: 0, width: MediaViewerMetrics.arrowSide, height: MediaViewerMetrics.arrowSide)
        nextButton.frame = CGRect(x: width - MediaViewerMetrics.inset - MediaViewerMetrics.arrowSide, y: 0, width: MediaViewerMetrics.arrowSide, height: MediaViewerMetrics.arrowSide)
        let zoomWidth = CGFloat(zoomButtons.count) * MediaViewerMetrics.controlSide + 2 * MediaViewerMetrics.zoomInset
        zoomControls.frame = CGRect(x: (width - zoomWidth) / 2, y: bounds.height - MediaViewerMetrics.inset - MediaViewerMetrics.controlSide, width: zoomWidth, height: MediaViewerMetrics.controlSide)
        let transportWidth = min(560, max(0, width - 32))
        playbackControls?.frame = CGRect(x: (width - transportWidth) / 2, y: zoomControls.frame.midY - 16, width: transportWidth, height: 32)
        zoomCapsule.frame = zoomControls.bounds
        for (index, button) in zoomButtons.enumerated() {
            button.frame = CGRect(x: MediaViewerMetrics.zoomInset + CGFloat(index) * MediaViewerMetrics.controlSide, y: 0, width: MediaViewerMetrics.controlSide, height: MediaViewerMetrics.controlSide)
        }

        let shown = shownPictureFrame()
        playbackView?.frame = shown
        failureDim.frame = shown
        let playInset = MediaViewerMetrics.playInset
        let playSide = MediaViewerMetrics.playSide
        playButton.frame = CGRect(x: shown.maxX - playInset - playSide, y: shown.maxY - playInset - playSide, width: playSide, height: playSide)
        let gap = MediaViewerMetrics.loadingLabelGap
        let barWidth = min(MediaViewerMetrics.loadingBarWidth, area.width / 3)
        let labelMeasure = loadingLabel.attributedStringValue.size().width.rounded(.up) + gap
        let labelWidth = min(labelMeasure, max(area.width - barWidth - gap, 0))
        let x = area.midX - (labelWidth + gap + barWidth) / 2
        let middle = area.maxY + (MediaViewerMetrics.footRoom - MediaViewerMetrics.inset - MediaViewerMetrics.controlSide) / 2
        loadingLabel.frame = CGRect(x: x, y: middle - MediaViewerMetrics.subtitleLine / 2, width: labelWidth, height: MediaViewerMetrics.subtitleLine)
        progressBar.frame = CGRect(
            x: loadingLabel.frame.maxX + gap, y: middle - MediaViewerMetrics.barHeight / 2, width: barWidth, height: MediaViewerMetrics.barHeight)
        let spinnerSide = MediaViewerMetrics.spinnerSide
        spinner.frame = CGRect(x: area.midX - spinnerSide / 2, y: area.midY - spinnerSide / 2, width: spinnerSide, height: spinnerSide)
        placeFailure(in: area)
        placeOpaqueShapes(colours)
    }

    /// Gives Try Again the viewer's text colour, its words as well as its tint: its title is words, not a symbol, and
    /// kept the default ink otherwise, black on the dark stage (N28L-1).
    private func inkRetry(_ ink: NSColor) {
        retryButton.contentTintColor = ink
        let centred = NSMutableParagraphStyle()
        centred.alignment = .center
        var attributes: [NSAttributedString.Key: Any] = [.foregroundColor: ink, .paragraphStyle: centred]
        if let font = retryButton.font {
            attributes[.font] = font
        }
        let title = NSAttributedString(string: retryButton.title, attributes: attributes)
        if retryButton.attributedTitle != title {
            retryButton.attributedTitle = title
        }
    }

    /// Fits the full reason at its actual width before placing the retry control.
    private func placeFailure(in area: CGRect) {
        let width = min(MediaViewerMetrics.failureMeasure, area.width)
        let x = area.midX - width / 2
        let measure = CGSize(width: width, height: .greatestFiniteMagnitude)
        let reasonHeight = width > 0 ? ceil(failureReason.sizeThatFits(measure).height) : 0
        let actionHeight = retry.isHidden ? 0 : MediaViewerMetrics.retryGap + MediaViewerMetrics.controlSide
        let totalHeight = MediaViewerMetrics.failureGlyph + MediaViewerMetrics.failureTitleGap + MediaViewerMetrics.titleLine
            + MediaViewerMetrics.failureReasonGap + reasonHeight + actionHeight
        let top = area.midY - totalHeight / 2
        let symbolWidth = MediaViewerMetrics.spinnerSide
        failureSymbol.frame = CGRect(x: area.midX - symbolWidth / 2, y: top,
                                     width: symbolWidth, height: MediaViewerMetrics.failureGlyph)
        failureTitle.frame = CGRect(x: x, y: failureSymbol.frame.maxY + MediaViewerMetrics.failureTitleGap, width: width, height: MediaViewerMetrics.titleLine)
        failureReason.frame = CGRect(x: x, y: failureTitle.frame.maxY + MediaViewerMetrics.failureReasonGap, width: width, height: reasonHeight)
        let retryWidth = retryGlassWidth
        retry.frame = CGRect(x: area.midX - retryWidth / 2, y: failureReason.frame.maxY + MediaViewerMetrics.retryGap,
                             width: retryWidth, height: MediaViewerMetrics.controlSide)
        retryButton.frame = retry.bounds
    }

    /// Try Again's width as its glass capsule draws it, whether or not the glass shows: under Reduce Transparency the
    /// opaque shape keeps the glass's frame (DESIGN.md 2.9.9), though a borderless button fits narrower.
    private lazy var retryGlassWidth: CGFloat = glassCapsuleWidth(of: controlTitle(.tryAgain))

    /// The width of a large glass capsule button titled `title`, as `retry` lays Try Again out: at least 96 pt.
    private func glassCapsuleWidth(of title: String) -> CGFloat {
        let button = makeButton()
        button.bezelStyle = .glass
        button.borderShape = .capsule
        button.controlSize = .large
        button.title = title
        return max(MediaViewerMetrics.retryMinWidth, button.fittingSize.width + MediaViewerMetrics.retryHorizontalPadding)
    }

    // MARK: Reduce Transparency (DESIGN.md 2.9.9)

    /// The views that draw the controls' glass: the five glass buttons draw their own bezel; the two capsules' contents
    /// cover their glass in the opaque form.
    private var glassShapes: [NSView] {
        [moreButton, closeButton, previousButton, nextButton, retryButton, actionsCapsule.contentView, zoomCapsule.contentView].compactMap { $0 }
    }

    /// The buttons whose bezel is glass, with the shape it takes.
    private var glassButtons: [(ActionButtonView, NSControl.BorderShape)] {
        [(moreButton, .circle), (closeButton, .circle), (previousButton, .circle), (nextButton, .circle), (retryButton, .capsule)]
    }

    /// Gives every glass control the form `transparency` asks for: the glass bezel, or none over an opaque shape.
    private func applyTransparency() {
        let reduced = reducesTransparency
        for (button, shape) in glassButtons {
            button.isBordered = !reduced
            if !reduced {
                button.bezelStyle = .glass
                button.borderShape = shape
            }
        }
        needsLayout = true
    }

    /// Resolves each opaque glass substitute at its current measured frame.
    private func placeOpaqueShapes(_ colours: MediaViewerPalette) {
        let reduced = reducesTransparency
        for view in glassShapes {
            view.wantsLayer = true
            guard let layer = view.layer else {
                continue
            }
            let radius = min(view.bounds.width, view.bounds.height) / 2
            let opaque = reduced || view === retryButton
            layer.backgroundColor = opaque ? colours.opaqueGlass.cgColor : nil
            layer.cornerRadius = opaque ? radius : 0
            placeEdge(view, radius, opaque ? colours.glassEdge : nil)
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
        let hidden = content?.isImage != true || !showsPicture
        zoomControls.isHidden = hidden
        for button in zoomButtons { button.isHidden = hidden }
        zoomInButton.isEnabled = zoom?.canZoomIn ?? false
        zoomOutButton.isEnabled = zoom?.canZoomOut ?? false
        let fitted = zoom?.isFitted ?? true
        let fitTitle = controlTitle(fitted ? .actualSize : .zoomToFit)
        fitButton.image = fitted ? actualSizeImage : zoomToFitImage
        Self.label(fitButton, fitTitle)
        fitButton.toolTip = fitTitle
        fitButton.isEnabled = zoom.map { abs($0.fitted - 1) > 0.001 || !$0.isFitted } ?? false
        updatePictureAccessibility()
    }

    /// VoiceOver's name of the picture: the file name, the message's description when it has one, and the zoom.
    private func updatePictureAccessibility() {
        guard let content else {
            return
        }
        var parts = [content.name]
        if let caption = content.caption {
            parts.append(caption)
        }
        if let zoom = picture.zoom, content.isImage {
            parts.append(content.zoomLabel(zoom))
        }
        if place.1 > 1 {
            parts.append(content.placeLabel(place.0, place.1))
        }
        Self.label(picture.imageView, parts.joined(separator: ", "))
        picture.imageView.viewerActions = pictureActions()
    }

    /// The picture's custom actions (C71): Zoom In, Zoom Out, Actual Size and Zoom to Fit on a shown image, Previous
    /// Picture and Next Picture, each only while it can act; each acts once VoiceOver's call has its answer, as a
    /// message row's do (`TimelineMessageElement.afterAnswering`), since a page or a zoom changes the elements.
    private func pictureActions() -> [NSAccessibilityCustomAction] {
        var offered: [(String, MediaViewerCommand)] = []
        if content?.isImage == true, showsPicture, let zoom = picture.zoom {
            if zoom.canZoomIn {
                offered.append((controlTitle(.zoomIn), .zoomIn))
            }
            if zoom.canZoomOut {
                offered.append((controlTitle(.zoomOut), .zoomOut))
            }
            if abs(zoom.scale - 1) > 0.001 {
                offered.append((controlTitle(.actualSize), .actualSize))
            }
            if !zoom.isFitted {
                offered.append((controlTitle(.zoomToFit), .zoomToFit))
            }
        }
        if !previousButton.isHidden {
            offered.append((controlTitle(.previous), .previous))
        }
        if !nextButton.isHidden {
            offered.append((controlTitle(.next), .next))
        }
        return offered.map { name, command in
            NSAccessibilityCustomAction(name: name) { [weak self] in
                self?.afterAnswering { self?.onCommand(command) }
                return true
            }
        }
    }

    /// Tells VoiceOver where the shown picture stands, while it runs and there are several: "3 of 12" on opening, the
    /// file name and the place on a new page (C71).
    package func announcePlace(paging: Bool) {
        guard place.1 > 1, let content else {
            return
        }
        let spot = content.placeLabel(place.0, place.1)
        announce(paging ? content.name + ", " + spot : spot, picture.imageView)
    }

    // MARK: Building

    /// The header's picture and two lines.
    private func buildHeader(_ fonts: MediaViewerFonts) {
        title.font = fonts.title
        title.lineBreakMode = .byTruncatingMiddle
        subtitle.font = fonts.secondary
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
        actionsCapsule.cornerRadius = MediaViewerMetrics.controlSide / 2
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
        zoomCapsule.cornerRadius = MediaViewerMetrics.controlSide / 2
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
    private func buildPicture(_ loadingTitle: String, font: NSFont) {
        picture.onBackgroundPress = { [weak self] in self?.mouseDown(with: $0) }
        picture.onBackgroundRelease = { [weak self] in self?.mouseUp(with: $0) }
        picture.imageView.panReleaseCursor = { [weak self] in self?.panReleaseCursor(at: $0) ?? .arrow }
        picture.onZoom = { [weak self] _ in
            self?.updateZoomControls()
            self?.needsLayout = true
        }
        spinner.style = .spinning
        spinner.controlSize = .regular
        spinner.isDisplayedWhenStopped = false
        spinner.setAccessibilityLabel(loadingTitle)
        progressBar.setAccessibilityLabel(loadingTitle)
        loadingLabel.stringValue = loadingTitle
        loadingLabel.font = font
        loadingLabel.lineBreakMode = .byTruncatingTail
        loadingLabel.setAccessibilityElement(false)
        loadingLabel.cell?.setAccessibilityElement(false)
        loadingLabel.isHidden = true
        addSubview(picture)
        // A layer of its own from the start, so the original replacing the preview crossfades whether or not the
        // window has drawn yet.
        picture.imageView.wantsLayer = true
        playButton.isHidden = true
        _ = Self.button(playButton, playFace.image, playFace.title)
        playButton.target = self
        playButton.action = #selector(playClicked(_:))
        addSubview(playButton)
        addSubview(progressBar)
        addSubview(loadingLabel)
        addSubview(spinner)
        addSubview(paging)
        addSubview(zoomControls)
    }

    /// The failure's symbol, lines and Try Again.
    private func buildFailure(_ fonts: MediaViewerFonts, symbol: NSImage?) {
        failureSymbol.image = symbol
        failureSymbol.setAccessibilityElement(false)
        failureSymbol.cell?.setAccessibilityElement(false)
        failureTitle.font = fonts.failure
        failureTitle.alignment = .center
        failureReason.font = fonts.secondary
        failureReason.alignment = .center
        failureReason.maximumNumberOfLines = 0
        failureReason.lineBreakMode = .byWordWrapping
        failureReason.cell?.wraps = true
        retry.identifier = NSUserInterfaceItemIdentifier("fabric.design.media-viewer-retry")
        retry.spacing = 0
        retryButton.bezelStyle = .glass
        retryButton.borderShape = .capsule
        retryButton.isBordered = true
        retryButton.font = fonts.secondary
        retryButton.controlSize = .large
        retryButton.title = controlTitle(.tryAgain)
        Self.label(retryButton, retryButton.title)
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
        onAnimationToggle()
    }

    /// A control was clicked.
    @objc private func controlClicked(_ sender: NSButton) {
        let all = MediaViewerCommand.allCases
        guard all.indices.contains(sender.tag) else {
            return
        }
        onCommand(all[sender.tag])
    }

    /// The viewer's available keyboard commands in reading order while it covers the main window.
    package var keyButtons: [NSView] {
        let buttons = [saveButton, copyButton, shareButton, moreButton, closeButton, previousButton, nextButton,
                       playButton, retryButton] + zoomButtons
        return buttons.filter { $0.isEnabled && !$0.isHiddenOrHasHiddenAncestor }
    }

    /// The picture's zoom controls, in visual and keyboard order.
    private var zoomButtons: [ActionButtonView] { [zoomOutButton, fitButton, zoomInButton] }

    /// Names both the control and the cell AppKit exposes to VoiceOver.
    private static func label(_ control: NSControl, _ title: String) {
        control.setAccessibilityLabel(title)
        control.cell?.setAccessibilityLabel(title)
    }

    /// Configures a native button for a symbol inside the capsule or for a separate glass circle.
    private static func button(
        _ button: ActionButtonView, _ image: NSImage?, _ title: String, glass: NSControl.ControlSize? = nil
    ) -> ActionButtonView {
        button.isBordered = glass != nil
        if let glass {
            button.bezelStyle = .glass
            button.borderShape = .circle
            button.controlSize = glass
        }
        button.image = image
        button.imagePosition = .imageOnly
        button.title = ""
        button.toolTip = title
        label(button, title)
        return button
    }
}

/// The 3 pt loading bar (C71): `viewerText` over `viewerProgressTrack`; a fraction when the size is known, otherwise a
/// segment that runs along the track.
@MainActor
package final class MediaViewerProgressBar: NSView {
    /// A unit-width layer means a resize changes scale without touching the current sweep.
    private let trackSpace = CALayer()
    /// The fill, positioned in fractions of the full width.
    private let fill = CALayer()
    /// Suppresses movement without hiding the indicator.
    var reducesMotion = false {
        didSet { refreshAnimation() }
    }
    /// The sweep's Core Animation key.
    private static let sweepKey = "run"
    /// The current sweep, kept through resizes and repeated updates.
    private var sweep: CABasicAnimation?
    /// What it shows.
    package var progress: Double? {
        didSet { update() }
    }

    /// An empty bar.
    init() {
        super.init(frame: .zero)
        wantsLayer = true
        trackSpace.masksToBounds = true
        trackSpace.anchorPoint = .zero
        trackSpace.addSublayer(fill)
        layer?.addSublayer(trackSpace)
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The track and fill use the current viewer palette.
    func apply(track: NSColor, fill ink: NSColor) {
        layer?.backgroundColor = track.cgColor
        fill.backgroundColor = ink.cgColor
    }

    /// Lays the fill out for the progress.
    override package func layout() {
        super.layout()
        update()
    }

    /// Positions the fill in unit-width coordinates.
    private func update() {
        let fraction = progress.map { min(1, max(0, $0)) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        trackSpace.bounds = CGRect(x: 0, y: 0, width: 1, height: bounds.height)
        trackSpace.setAffineTransform(CGAffineTransform(scaleX: bounds.width, y: 1))
        fill.frame = CGRect(x: 0, y: 0, width: fraction ?? MediaViewerMetrics.progressSegment, height: bounds.height)
        CATransaction.commit()
        setAccessibilityValue(fraction.map { NSNumber(value: $0) })
        refreshAnimation()
    }

    /// Keeps an existing sweep across layout and waiting updates, ending it when its state leaves.
    func refreshAnimation() {
        guard isIndeterminate, !reducesMotion, !isHidden, bounds.width > 0 else {
            sweep = nil
            fill.removeAnimation(forKey: Self.sweepKey)
            return
        }
        guard sweep == nil else { return }
        let halfSegment = MediaViewerMetrics.progressSegment / 2
        let run = CABasicAnimation(keyPath: "position.x")
        run.fromValue = -halfSegment
        run.toValue = 1 + halfSegment
        run.duration = MediaViewerMetrics.progressDuration
        run.repeatCount = .infinity
        sweep = run
        fill.add(run, forKey: Self.sweepKey)
    }

    /// Whether the bar runs without a value.
    package var isIndeterminate: Bool { progress == nil }

    /// The running animation's identity, so the gallery can verify that layout keeps it.
    package var sweepIdentity: ObjectIdentifier? { sweep.map(ObjectIdentifier.init) }
}

/// A non-interactive veil over the retained preview while the failure text is shown.
@MainActor
private final class ViewerFailureVeil: NSView {
    /// The contrast-safe failure veil.
    var colour: NSColor = .clear {
        didSet { needsDisplay = true }
    }

    /// Draws the veil.
    override func draw(_ dirtyRect: NSRect) {
        let picture = dirtyRect.intersection(bounds)
        guard !picture.isEmpty else { return }
        colour.setFill()
        picture.fill()
    }

    /// Clicks reach the picture and the backdrop.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A view whose own area leaves clicks to its surroundings, including the media viewer's space between arrows.
@MainActor
package final class PassThroughView: NSView {
    /// Carries a native tooltip over content that already provides its own accessibility.
    package static func tooltip(frame: NSRect) -> PassThroughView {
        let view = PassThroughView(frame: frame)
        view.setAccessibilityElement(false)
        return view
    }

    /// Only the installed child controls take clicks.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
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
