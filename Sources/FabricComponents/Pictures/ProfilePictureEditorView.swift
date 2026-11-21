public import AppKit
package import FabricCore

/// Localised text shared by the visible editor, its menu and its VoiceOver actions.
package struct ProfilePictureEditorCopy {
    /// The photo or button's accessible name.
    package let label: String
    /// The visible word on the editable photo's band.
    package let edit: String
    /// The menu item for replacing the current photo.
    package let chooseMenu: String
    /// The accessible action for choosing a new photo.
    package let chooseAction: String
    /// The command that removes an existing photo.
    package let remove: String

    /// Names the control and its actions in the host's language.
    package init(label: String, edit: String, chooseMenu: String, chooseAction: String, remove: String) {
        self.label = label
        self.edit = edit
        self.chooseMenu = chooseMenu
        self.chooseAction = chooseAction
        self.remove = remove
    }
}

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
/// let photo = ProfilePictureEditorView(copy: labels, editFont: font, editInk: ink, bandInk: background)
/// photo.show(ProfilePictureEditorLook(user: me, picture: image, editable: true, hasPhoto: true, uploading: false))
/// photo.onChoose = { model.perform(.choosePhoto) }
/// ```
open class ProfilePictureEditorView: NSView {
    /// The photo's side.
    nonisolated package static let pictureSide = PersonPictureTokens.profileEditorSide
    /// The band's share of the photo's height.
    nonisolated package static let bandShare: CGFloat = 1.0 / 3.0
    /// The word marking the profile picture as editable (DESIGN 3.24.2).
    nonisolated package static let editFontSize: CGFloat = 10
    /// The compact progress spinner in the uploading state.
    private static let spinnerSide: CGFloat = 16
    /// The underlying picture's opacity while an upload is in flight.
    private static let uploadingOpacity: CGFloat = 0.5
    /// The space from the photo to the menu it opens.
    private static let menuGap: CGFloat = 4

    /// The editor's localised copy.
    private let copy: ProfilePictureEditorCopy
    /// The mounted window resolves cursor rectangles and the picture's current key-view stop.
    private let attachedWindow: (NSView) -> NSWindow?

    /// Choose Photo…: the menu's item and the VoiceOver action.
    package var onChoose: () -> Void = {}
    /// Remove Photo: the menu's item and the VoiceOver action, offered only while the account has a photo.
    package var onRemove: () -> Void = {}

    /// What the photo shows now.
    package private(set) var look = ProfilePictureEditorLook(user: nil, picture: nil, editable: false, hasPhoto: false, uploading: false)
    /// The picture or monogram.
    private let picture = PersonPictureView(size: .avatar(ProfilePictureEditorView.pictureSide))
    /// The dark band with "Edit".
    package let band = NSView()
    /// The band's word.
    private let editWord: NSTextField
    /// The spinner while a photo uploads.
    package let spinner = NSProgressIndicator()
    /// Whether the pointer is over the photo.
    private var hovering = false
    /// Whether the photo holds keyboard focus.
    private var focused = false
    /// The hover tracking area.
    private var tracking: NSTrackingArea?

    /// A photo showing nothing yet.
    package init(copy: ProfilePictureEditorCopy, editFont: NSFont, editInk: NSColor, bandInk: NSColor,
                 attachedWindow: @escaping (NSView) -> NSWindow? = { _ in nil }) {
        self.copy = copy
        self.attachedWindow = attachedWindow
        editWord = NSTextField(labelWithString: copy.edit)
        super.init(frame: CGRect(x: 0, y: 0, width: Self.pictureSide, height: Self.pictureSide))
        wantsLayer = true
        layer?.cornerRadius = PersonPictureTokens.radius(side: Self.pictureSide)
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        picture.frame = bounds
        picture.autoresizingMask = [.width, .height]
        addSubview(picture)
        band.wantsLayer = true
        band.layer?.backgroundColor = bandInk.cgColor
        band.isHidden = true
        band.setAccessibilityElement(false)
        editWord.font = editFont
        editWord.textColor = editInk
        editWord.alignment = .center
        editWord.setAccessibilityElement(false)
        editWord.cell?.setAccessibilityElement(false)
        band.addSubview(editWord)
        addSubview(band)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isIndeterminate = true
        spinner.isDisplayedWhenStopped = false
        spinner.setAccessibilityElement(false)
        addSubview(spinner)
        setAccessibilityElement(true)
        setAccessibilityLabel(copy.label)
    }

    /// Views are built in code only.
    public required init?(coder: NSCoder) {
        nil
    }

    /// The photo is 64 pt square.
    override public var intrinsicContentSize: NSSize {
        NSSize(width: Self.pictureSide, height: Self.pictureSide)
    }

    /// Shows `look`.
    package func show(_ look: ProfilePictureEditorLook) {
        let changed = look != self.look
        self.look = look
        guard changed else {
            return
        }
        if let image = look.picture {
            picture.show(.photo(look.user, image))
        } else {
            picture.show(look.user.map { .generated($0) } ?? .unknown)
        }
        picture.alphaValue = look.uploading ? Self.uploadingOpacity : 1
        if look.uploading {
            spinner.startAnimation(nil)
        } else {
            spinner.stopAnimation(nil)
        }
        setAccessibilityRole(look.offersMenu ? .button : .image)
        if let window = attachedWindow(self) {
            window.invalidateCursorRects(for: self)
            if !look.offersMenu, focused {
                window.selectKeyView(following: self)
            }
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
        let choose = NSMenuItem(title: copy.chooseMenu, action: #selector(choosePicked), keyEquivalent: "")
        choose.target = self
        menu.addItem(choose)
        if look.hasPhoto {
            let remove = NSMenuItem(title: copy.remove, action: #selector(removePicked), keyEquivalent: "")
            remove.target = self
            menu.addItem(remove)
        }
        return menu
    }

    /// The button's VoiceOver actions while it offers its menu, none otherwise. The class answers them itself, as the
    /// timeline's rows do: an assistive application out of process listed only the press of a photo whose actions were
    /// set with `setAccessibilityCustomActions(_:)` (row B20, 2026-11-15), so VoiceOver could not choose or remove a photo.
    override public func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        look.offersMenu ? customActions() : nil
    }

    /// The button's VoiceOver actions, named as 3.24.2 names them.
    private func customActions() -> [NSAccessibilityCustomAction] {
        var actions = [
            NSAccessibilityCustomAction(name: copy.chooseAction) { [weak self] in
                Log.ui.notice("profile photo: Choose Photo taken through Accessibility")
                self?.onChoose()
                return true
            }
        ]
        if look.hasPhoto {
            actions.append(
                NSAccessibilityCustomAction(name: copy.remove) { [weak self] in
                    self?.onRemove()
                    return true
                })
        }
        return actions
    }

    /// Lays the picture, the band across the lower third and the spinner in the middle out.
    override public func layout() {
        super.layout()
        let height = (bounds.height * Self.bandShare).rounded()
        band.frame = CGRect(x: 0, y: 0, width: bounds.width, height: height)
        let wordHeight = ceil(editWord.intrinsicContentSize.height)
        editWord.frame = CGRect(x: 0, y: ((height - wordHeight) / 2).rounded(), width: bounds.width, height: wordHeight)
        let spin = CGSize(width: Self.spinnerSide, height: Self.spinnerSide)
        spinner.frame = CGRect(x: ((bounds.width - spin.width) / 2).rounded(), y: ((bounds.height - spin.height) / 2).rounded(), width: spin.width, height: spin.height)
    }

    // MARK: Pointer and keyboard

    /// The edit menu is the only state with a pointing-hand target.
    package var editCursor: NSCursor { look.offersMenu ? .pointingHand : .arrow }

    /// The cursor covers the same square that opens the native menu.
    override public func resetCursorRects() {
        super.resetCursorRects()
        if look.offersMenu {
            addCursorRect(bounds, cursor: editCursor)
        }
    }

    /// Tracks the pointer for the band.
    override public func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking {
            removeTrackingArea(tracking)
        }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    /// The pointer entered: the band shows.
    override public func mouseEntered(with event: NSEvent) {
        hovering = true
        refreshBand()
    }

    /// The pointer left: the band goes unless the photo has focus.
    override public func mouseExited(with event: NSEvent) {
        hovering = false
        refreshBand()
    }

    /// A click opens the menu.
    override public func mouseDown(with event: NSEvent) {
        openMenu()
    }

    /// Space and Return open the menu.
    override public func keyDown(with event: NSEvent) {
        guard look.offersMenu, let characters = event.charactersIgnoringModifiers, characters == " " || characters == "\r" else {
            super.keyDown(with: event)
            return
        }
        openMenu()
    }

    /// VoiceOver's press opens the menu, as a click does.
    override public func accessibilityPerformPress() -> Bool {
        guard look.offersMenu else {
            return false
        }
        openMenu()
        return true
    }

    /// The photo takes keyboard focus while it offers its menu.
    override public var acceptsFirstResponder: Bool {
        look.offersMenu
    }

    /// Focus shows the band.
    override public func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        focused = became
        refreshBand()
        return became
    }

    /// Losing focus hides it unless the pointer is over the photo.
    override public func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            focused = false
        }
        refreshBand()
        return resigned
    }

    /// The focus ring follows the rounded square.
    override public var focusRingMaskBounds: NSRect {
        bounds
    }

    /// Draws the focus ring's mask.
    override public func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: PersonPictureTokens.radius(side: Self.pictureSide), yRadius: PersonPictureTokens.radius(side: Self.pictureSide)).fill()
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
        photoMenu().popUp(positioning: nil, at: CGPoint(x: 0, y: -Self.menuGap), in: self)
    }

    /// Shows the band while the menu is offered and the pointer is over the photo or the photo has focus.
    private func refreshBand() {
        band.isHidden = !(look.offersMenu && (hovering || focused))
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
package struct ProfilePictureEditorLook: Equatable {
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
    package static func == (lhs: ProfilePictureEditorLook, rhs: ProfilePictureEditorLook) -> Bool {
        lhs.user == rhs.user && lhs.picture === rhs.picture && lhs.editable == rhs.editable && lhs.hasPhoto == rhs.hasPhoto
            && lhs.uploading == rhs.uploading
    }
}
