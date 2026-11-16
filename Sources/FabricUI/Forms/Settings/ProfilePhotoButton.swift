package import AppKit
package import FabricCore

/// The 64 pt profile photo of Account Information (DESIGN 3.24.2, [C28]): the account's photo on a rounded square, or
/// the coloured monogram from the Matrix ID while it has none (or its picture has not arrived).
///
/// Where the server lets the photo be changed it is one button, "Profile photo": pointer hover and keyboard focus show
/// "Edit" in 10 pt Semibold white on a dark band across the photo's lower third; a click, Space or Return opens its menu
/// (Choose Photo…, and Remove Photo while the account has a photo), and VoiceOver offers the same two as the button's
/// actions. While a chosen photo uploads, the photo shows at 50 percent opacity under a small spinner and offers
/// nothing. Where the photo cannot be changed it is the picture alone, no button.
///
/// ```swift
/// let photo = ProfilePhotoButton()
/// photo.show(ProfilePhotoLook(user: me, picture: image, editable: true, hasPhoto: true, uploading: false))
/// photo.onChoose = { model.perform(.choosePhoto) }
/// ```
package final class ProfilePhotoButton: NSView {
    /// The photo's side.
    package static let side: CGFloat = 64
    /// The band's share of the photo's height.
    package static let bandShare: CGFloat = 1.0 / 3.0

    /// Choose Photo…: the menu's item and the VoiceOver action.
    package var onChoose: () -> Void = {}
    /// Remove Photo: the menu's item and the VoiceOver action, offered only while the account has a photo.
    package var onRemove: () -> Void = {}

    /// What the photo shows now.
    package private(set) var look = ProfilePhotoLook(user: nil, picture: nil, editable: false, hasPhoto: false, uploading: false)
    /// The picture or monogram.
    private let picture = NSImageView()
    /// The dark band with "Edit".
    package let band = NSView()
    /// The band's word.
    private let editWord = NSTextField(labelWithString: AccountFormCopy.edit)
    /// The spinner while a photo uploads.
    package let spinner = NSProgressIndicator()
    /// Whether the pointer is over the photo.
    private var hovering = false
    /// Whether the photo holds keyboard focus.
    private var focused = false
    /// The hover tracking area.
    private var tracking: NSTrackingArea?

    /// A photo showing nothing yet.
    package init() {
        super.init(frame: CGRect(x: 0, y: 0, width: Self.side, height: Self.side))
        wantsLayer = true
        layer?.cornerRadius = FabricMetric.avatarRadius(side: Self.side)
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.frame = bounds
        picture.autoresizingMask = [.width, .height]
        picture.hideFromVoiceOver()
        addSubview(picture)
        band.wantsLayer = true
        band.layer?.backgroundColor = FabricColor.color(.mediaDim).cgColor
        band.isHidden = true
        band.setAccessibilityElement(false)
        editWord.font = FabricFont.font(size: 10, weight: .semibold, design: .standard)
        editWord.textColor = .white
        editWord.alignment = .center
        editWord.hideFromVoiceOver()
        band.addSubview(editWord)
        addSubview(band)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isIndeterminate = true
        spinner.isDisplayedWhenStopped = false
        spinner.setAccessibilityElement(false)
        addSubview(spinner)
        setAccessibilityElement(true)
        setAccessibilityLabel(AccountFormCopy.profilePhoto)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The photo is 64 pt square.
    override package var intrinsicContentSize: NSSize {
        NSSize(width: Self.side, height: Self.side)
    }

    /// Shows `look`.
    package func show(_ look: ProfilePhotoLook) {
        let changed = look != self.look
        self.look = look
        guard changed else {
            return
        }
        picture.image = look.picture.map { NSImage(cgImage: $0, size: NSSize(width: Self.side, height: Self.side)) } ?? monogram(of: look.user)
        picture.alphaValue = look.uploading ? 0.5 : 1
        if look.uploading {
            spinner.startAnimation(nil)
        } else {
            spinner.stopAnimation(nil)
        }
        setAccessibilityRole(look.offersMenu ? .button : .image)
        if !look.offersMenu, focused, let window = FormKit.window(of: self) {
            window.makeFirstResponder(nil)
        }
        refreshBand()
        needsLayout = true
    }

    /// Whether the band with "Edit" shows: on hover or keyboard focus, while the menu is offered.
    package var showsEditBand: Bool {
        !band.isHidden
    }

    /// The photo's menu: Choose Photo…, and Remove Photo while the account has a photo; empty while it offers none.
    package func photoMenu() -> NSMenu {
        let menu = NSMenu()
        guard look.offersMenu else {
            return menu
        }
        let choose = NSMenuItem(title: AccountFormCopy.choosePhoto, action: #selector(choosePicked), keyEquivalent: "")
        choose.target = self
        menu.addItem(choose)
        if look.hasPhoto {
            let remove = NSMenuItem(title: AccountFormCopy.removePhoto, action: #selector(removePicked), keyEquivalent: "")
            remove.target = self
            menu.addItem(remove)
        }
        return menu
    }

    /// The button's VoiceOver actions while it offers its menu, none otherwise. The class answers them itself, as the
    /// timeline's rows do: an assistive application out of process listed only the press of a photo whose actions were
    /// set with `setAccessibilityCustomActions(_:)` (row B20, 2026-11-15), so VoiceOver could not choose or remove a photo.
    override package func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        look.offersMenu ? customActions() : nil
    }

    /// The button's VoiceOver actions, named as 3.24.2 names them.
    private func customActions() -> [NSAccessibilityCustomAction] {
        var actions = [
            NSAccessibilityCustomAction(name: AccountFormCopy.choosePhotoAction) { [weak self] in
                Log.ui.notice("profile photo: Choose Photo taken through Accessibility")
                self?.onChoose()
                return true
            }
        ]
        if look.hasPhoto {
            actions.append(
                NSAccessibilityCustomAction(name: AccountFormCopy.removePhoto) { [weak self] in
                    self?.onRemove()
                    return true
                })
        }
        return actions
    }

    /// Lays the picture, the band across the lower third and the spinner in the middle out.
    override package func layout() {
        super.layout()
        let height = (bounds.height * Self.bandShare).rounded()
        band.frame = CGRect(x: 0, y: 0, width: bounds.width, height: height)
        let wordHeight = ceil(editWord.intrinsicContentSize.height)
        editWord.frame = CGRect(x: 0, y: ((height - wordHeight) / 2).rounded(), width: bounds.width, height: wordHeight)
        let spin = CGSize(width: 16, height: 16)
        spinner.frame = CGRect(x: ((bounds.width - spin.width) / 2).rounded(), y: ((bounds.height - spin.height) / 2).rounded(), width: spin.width, height: spin.height)
    }

    // MARK: Pointer and keyboard

    /// Tracks the pointer for the band.
    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking {
            removeTrackingArea(tracking)
        }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    /// The pointer entered: the band shows.
    override package func mouseEntered(with event: NSEvent) {
        hovering = true
        refreshBand()
    }

    /// The pointer left: the band goes unless the photo has focus.
    override package func mouseExited(with event: NSEvent) {
        hovering = false
        refreshBand()
    }

    /// A click opens the menu.
    override package func mouseDown(with event: NSEvent) {
        openMenu()
    }

    /// Space and Return open the menu.
    override package func keyDown(with event: NSEvent) {
        guard look.offersMenu, let characters = event.charactersIgnoringModifiers, characters == " " || characters == "\r" else {
            super.keyDown(with: event)
            return
        }
        openMenu()
    }

    /// VoiceOver's press opens the menu, as a click does.
    override package func accessibilityPerformPress() -> Bool {
        guard look.offersMenu else {
            return false
        }
        openMenu()
        return true
    }

    /// The photo takes keyboard focus while it offers its menu.
    override package var acceptsFirstResponder: Bool {
        look.offersMenu
    }

    /// Focus shows the band.
    override package func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        focused = became
        refreshBand()
        return became
    }

    /// Losing focus hides it unless the pointer is over the photo.
    override package func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            focused = false
        }
        refreshBand()
        return resigned
    }

    /// The focus ring follows the rounded square.
    override package var focusRingMaskBounds: NSRect {
        bounds
    }

    /// Draws the focus ring's mask.
    override package func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: FabricMetric.avatarRadius(side: Self.side), yRadius: FabricMetric.avatarRadius(side: Self.side)).fill()
    }

    /// Records that the pointer is over the photo, as `mouseEntered` does (tests drive hover through it, as no test
    /// posts events).
    package func pointerMoved(inside: Bool) {
        hovering = inside
        refreshBand()
    }

    /// Opens the menu under the photo, while it offers one.
    private func openMenu() {
        guard look.offersMenu else {
            return
        }
        photoMenu().popUp(positioning: nil, at: CGPoint(x: 0, y: -4), in: self)
    }

    /// Shows the band while the menu is offered and the pointer is over the photo or the photo has focus.
    private func refreshBand() {
        band.isHidden = !(look.offersMenu && (hovering || focused))
    }

    /// The monogram of `user`, or an empty square before the account is known.
    private func monogram(of user: UserId?) -> NSImage? {
        user.map { DefaultAvatarRenderer.image(DefaultAvatarPalette.pair(for: $0.rawValue), side: Self.side) }
    }

    /// Choose Photo… was chosen in the menu.
    @objc private func choosePicked() {
        onChoose()
    }

    /// Remove Photo was chosen in the menu.
    @objc private func removePicked() {
        onRemove()
    }
}

/// What the profile photo shows.
package struct ProfilePhotoLook: Equatable {
    /// The account's user, whose monogram stands in for a photo.
    package let user: UserId?
    /// The photo's picture, once it arrived; nil draws the monogram.
    package let picture: CGImage?
    /// Whether the server lets the photo be changed (the menu is offered).
    package let editable: Bool
    /// Whether the menu offers Remove Photo.
    package let hasPhoto: Bool
    /// Whether a chosen photo is uploading.
    package let uploading: Bool

    /// A look of its parts.
    package init(user: UserId?, picture: CGImage?, editable: Bool, hasPhoto: Bool, uploading: Bool) {
        self.user = user
        self.picture = picture
        self.editable = editable
        self.hasPhoto = hasPhoto
        self.uploading = uploading
    }

    /// Whether the photo is a button with its menu: changeable and not uploading.
    package var offersMenu: Bool {
        editable && !uploading
    }

    /// Two looks are equal when they show the same things, the picture compared by identity.
    package static func == (lhs: ProfilePhotoLook, rhs: ProfilePhotoLook) -> Bool {
        lhs.user == rhs.user && lhs.picture === rhs.picture && lhs.editable == rhs.editable && lhs.hasPhoto == rhs.hasPhoto
            && lhs.uploading == rhs.uploading
    }
}
