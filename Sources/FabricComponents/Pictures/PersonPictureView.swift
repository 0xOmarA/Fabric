package import AppKit
package import FabricCore
package import SwiftUI

/// Whether a portrait supplies the person's accessible name or sits beside an existing name or action.
package enum PersonPictureAccessibility {
    /// The enclosing control or adjacent text already names this person.
    case decorative
    /// The picture itself is the only element that names this person.
    case labelled(String)
}

/// The identity and optional room-local photo address supplied to either UI framework.
nonisolated package struct PersonPictureInput: Equatable, Sendable {
    /// The person to show.
    package let user: UserId
    /// A known photo address from the same account.
    package let photo: MxcUri?
    /// The room whose identity facts take precedence.
    package let room: RoomId?
    /// Whether an unspecified address should be looked up through the source.
    package let lookupIfMissing: Bool

    /// A known person, optionally named and pictured in a room.
    package init(user: UserId, photo: MxcUri? = nil, room: RoomId? = nil, lookupIfMissing: Bool = true) {
        self.user = user
        self.photo = photo
        self.room = room
        self.lookupIfMissing = lookupIfMissing
    }
}

/// The AppKit picture. The same view embeds directly in AppKit or through `PersonPictureHost` in SwiftUI.
package final class PersonPictureView: ProgrammaticView {
    /// The photo observation for the current identity.
    private let picture = PersonPicture()

    /// The person and image the view currently represents.
    package var state: PersonPictureState { picture.state }
    /// An enclosing avatar can describe its current pixels to the test driver.
    package var onPictureChange: (PersonPictureState) -> Void = { _ in }
    /// The measured size and corner variant.
    package var pictureSize: PersonPictureSize {
        didSet {
            guard pictureSize != oldValue else { return }
            invalidateIntrinsicContentSize()
            if input == nil || decodePixels != nil {
                display(picture.state)
            } else {
                refreshBinding()
            }
        }
    }
    /// The resolved skeleton fill when a placement needs a neutral tile before identity arrives.
    package var unknownFill: NSColor? {
        didSet { display(picture.state) }
    }
    /// A room monogram, when this tile is embedded in an avatar that can also represent a room.
    private var roomImage: NSImage?
    /// The picture layer. Avatar marks cut holes out of it without covering surrounding content.
    private let tile = CALayer()
    /// The same vector image is reused when appearance, placement, or presence changes.
    private var fallback: (user: UserId, side: CGFloat, image: Any)?
    /// The current facts, when the view owns a live binding.
    private var input: PersonPictureInput?
    /// The requested resolution when the caller controls decoding independently of the layout size.
    private var decodePixels: Int?
    /// The source belongs to its account and can disappear while AppKit retains a reused view.
    private weak var source: (any PersonPictureSource)?
    /// Whether the view should renew demand the next time it joins a window.
    private var needsRenewal = false
    /// Whether AppKit had installed the picture in a window.
    private var wasAttached = false

    /// Starts with an unknown identity at a measured size.
    package init(size: PersonPictureSize, accessibility: PersonPictureAccessibility = .decorative) {
        pictureSize = size
        super.init(frame: CGRect(origin: .zero, size: CGSize(width: size.side, height: size.side)))
        wantsLayer = true
        tile.cornerCurve = .continuous
        tile.masksToBounds = true
        tile.contentsGravity = .resizeAspectFill
        layer?.addSublayer(tile)
        setPictureAccessibility(accessibility)
        picture.changed = { [weak self] state in
            self?.display(state)
            self?.onPictureChange(state)
        }
        display(picture.state)
    }

    /// The size a stack or representable proposes.
    override package var intrinsicContentSize: NSSize {
        NSSize(width: pictureSize.side, height: pictureSize.side)
    }

    /// Update accessibility when the picture is reused for a different person.
    package func setPictureAccessibility(_ accessibility: PersonPictureAccessibility) {
        switch accessibility {
        case .decorative:
            setAccessibilityElement(false)
            setAccessibilityLabel(nil)
        case .labelled(let label):
            setAccessibilityElement(true)
            setAccessibilityRole(.image)
            setAccessibilityLabel(label)
        }
    }

    /// Uses an existing room monogram while the surrounding avatar has no person to bind.
    package func showRoom(_ image: NSImage?, photo address: MxcUri? = nil, from source: (any PersonPictureSource)? = nil) {
        releasePicture()
        roomImage = image
        if let address, let source {
            picture.observe(address, pixels: pictureSize.pixels, from: source)
        } else {
            picture.show(.unknown)
        }
    }

    /// Shows a prepared picture, such as a local preview or a visible item with picture pixels loaded in a batch.
    package func show(_ state: PersonPictureState) {
        releasePicture()
        roomImage = nil
        picture.show(state)
    }

    /// Binds a person. Repeated SwiftUI updates of the same facts and source keep the observation.
    package func show(person input: PersonPictureInput, from source: (any PersonPictureSource)?, pixels: Int? = nil) {
        guard self.input != input || self.source !== source || decodePixels != pixels else { return }
        self.input = input
        self.source = source
        decodePixels = pixels
        roomImage = nil
        refreshBinding()
    }

    /// The enclosing cell can release its picture explicitly when it leaves the viewport.
    package func releasePicture() {
        input = nil
        source = nil
        decodePixels = nil
        needsRenewal = false
        picture.cancel()
    }

    /// Applies the current binding at the view's measured size.
    private func refreshBinding() {
        guard let input else { return }
        picture.observe(
            input.user, photo: input.photo, in: input.room, from: source, pixels: decodePixels ?? pictureSize.pixels,
            lookupIfMissing: input.lookupIfMissing)
    }

    /// The rendered image identity, for a composition test that checks presence does not reload the picture.
    package var artworkIdentity: AnyObject? {
        tile.contents as AnyObject?
    }

    /// Applies the cutout or clears it when the enclosing avatar has no overlapping mark.
    package func applyPictureMask(_ mask: CALayer?) {
        tile.mask = mask
    }

    /// The picture is passive. Its enclosing action, when present, owns the hit target.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// Lays the tile out within the component's view.
    override package func layout() {
        super.layout()
        display(picture.state)
    }

    /// Stops observing when the component leaves its window.
    override package func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil, wasAttached {
            picture.cancel()
            needsRenewal = input != nil
        }
        wasAttached = newWindow != nil
    }

    /// Restores a live observation when a view re-enters the window with the same input.
    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if wasAttached, needsRenewal {
            needsRenewal = false
            refreshBinding()
        }
    }

    /// Resolves the neutral tile in the view's new drawing appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        display(picture.state)
    }

    /// Updates one tile in place, retaining the visual rectangle across loading transitions.
    private func display(_ state: PersonPictureState) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        tile.frame = bounds
        tile.cornerRadius = pictureSize.radius
        tile.cornerCurve = pictureSize.cornerCurve
        tile.contents = artwork(for: state)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            tile.backgroundColor = tile.contents == nil ? unknownFill?.cgColor : nil
        }
    }

    /// Reuses the generated image when the same person's picture redraws at the same size.
    private func artwork(for state: PersonPictureState) -> Any? {
        if let pixels = state.pixels {
            return pixels
        }
        let side = pictureSize.side
        guard let user = state.user else {
            fallback = nil
            return roomImage
        }
        if let fallback, fallback.user == user, fallback.side == side {
            return fallback.image
        }
        guard let image = state.artwork(side: side, radius: pictureSize.radius) else { return nil }
        fallback = (user, side, image)
        return image
    }
}

/// The drawable portrait shared by layer-backed pictures and native menu images.
extension PersonPictureState {
    /// Photo pixels or the ID-keyed vector fallback. Kept images take precedence during loading and failure.
    fileprivate func artwork(side: CGFloat, radius: CGFloat? = nil) -> Any? {
        if let pixels {
            return pixels
        }
        guard let user else { return nil }
        return DefaultAvatarRenderer.image(DefaultAvatarPalette.pair(for: user), side: side, radius: radius)
    }

    /// A native menu or attachment image at its role size, with optional fitting by the native host.
    package func menuImage(size: PersonPictureSize, clipPhoto: Bool = true, unknownFill: NSColor? = nil) -> NSImage {
        let bounds = NSSize(width: size.side, height: size.side)
        if let pixels, !clipPhoto {
            return NSImage(cgImage: pixels, size: bounds)
        }
        if let artwork = artwork(side: size.side, radius: size.radius) as? NSImage {
            return artwork
        }
        let pixels = self.pixels
        guard pixels != nil || unknownFill != nil else { return NSImage(size: bounds) }
        return NSImage(size: bounds, flipped: false) { @Sendable rect in
            guard let context = NSGraphicsContext.current?.cgContext else {
                return false
            }
            let clip = CGMutablePath()
            clip.addRoundedRect(in: rect, cornerWidth: size.radius, cornerHeight: size.radius)
            context.addPath(clip)
            context.clip()
            if let pixels {
                context.draw(pixels, in: rect)
            } else if let unknownFill {
                unknownFill.setFill()
                rect.fill()
            }
            return true
        }
    }
}

/// SwiftUI embeds the same AppKit view. SwiftUI owns presentation and rebinds it when its value changes.
package struct PersonPictureHost: NSViewRepresentable {
    /// Facts for a live picture or a local image already prepared.
    private enum Input {
        /// The source and typed facts for a live picture.
        case person(PersonPictureInput, (any PersonPictureSource)?)
        /// A preview or a photo loaded by a virtualized collection.
        case prepared(PersonPictureState)
    }

    /// The caller's input.
    private let input: Input
    /// The picture's measured size.
    private let size: PersonPictureSize
    /// Whether adjacent SwiftUI content already names the picture.
    private let accessibility: PersonPictureAccessibility
    /// The fill the caller's design roles choose before identity arrives.
    private let unknownFill: NSColor?

    /// Embeds a prepared portrait, such as an appearance or profile-edit preview.
    package init(
        _ state: PersonPictureState, size: PersonPictureSize, accessibility: PersonPictureAccessibility = .decorative, unknownFill: NSColor? = nil
    ) {
        input = .prepared(state)
        self.unknownFill = unknownFill
        self.size = size
        self.accessibility = accessibility
    }

    /// Embeds an account-scoped picture and lets the view own its request.
    package init(person: PersonPictureInput, from source: (any PersonPictureSource)?, size: PersonPictureSize, accessibility: PersonPictureAccessibility) {
        input = .person(person, source)
        unknownFill = nil
        self.size = size
        self.accessibility = accessibility
    }

    /// Creates the same view AppKit uses.
    package func makeNSView(context: Context) -> PersonPictureView {
        PersonPictureView(size: size, accessibility: accessibility)
    }

    /// Updates the component through its regular input.
    package func updateNSView(_ view: PersonPictureView, context: Context) {
        view.pictureSize = size
        view.setPictureAccessibility(accessibility)
        view.unknownFill = unknownFill
        switch input {
        case .prepared(let state): view.show(state)
        case .person(let person, let source): view.show(person: person, from: source)
        }
    }

    /// Keeps the AppKit view's measured size under SwiftUI proposals.
    package func sizeThatFits(_ proposal: ProposedViewSize, nsView: PersonPictureView, context: Context) -> CGSize? {
        nsView.intrinsicContentSize
    }
}
