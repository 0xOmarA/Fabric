package import AppKit
package import FabricComponents
package import FabricCore
internal import FabricProtocol
internal import FabricRichText
internal import FabricStrings
package import FabricSync
internal import FabricTextLayout

/// One pack the account uses in all conversations, as the packs sheet lists it (DESIGN.md C57 "Manage Packs…").
package struct ManagedPack: Equatable {
    /// The reference: the pack's room and state key.
    package let id: ImagePackID
    /// How the store shows it.
    package let state: ManagedPackState

    /// A row from its parts.
    package init(id: ImagePackID, state: ManagedPackState) {
        self.id = id
        self.state = state
    }
}

/// Whether a referenced pack can be shown.
package enum ManagedPackState: Equatable {
    /// The pack: its name, the name of the room defining it, and its avatar when it has one.
    case available(name: String, room: String, avatar: MxcUri?)
    /// Fabric cannot read it (the room was left, the pack removed, or its state not loaded): "Unavailable Pack" with the
    /// room ID.
    case unavailable
}

/// The packs sheet (DESIGN.md C57 "Manage Packs…"): a window-modal sheet, 420 pt wide, titled "Stickers and emoji", with
/// "Packs you use in all conversations." and one 44 pt row per `m.image_pack.rooms` reference (the pack's 28 pt avatar,
/// its name in 14 pt, the defining room's name in 12 pt `metaText` and a Remove button that asks nothing), a reference
/// Fabric cannot read reading "Unavailable Pack" with the room ID under it and a monogram; with no reference, "You
/// don't use any packs in all conversations." Done, the default button, or Escape closes it.
///
/// ```swift
/// let sheet = ManagePacksViewController(packs: rows, images: inlineImages)
/// sheet.onRemove = { id in await preferences.stopUsingEverywhere(id) }
/// ```
package final class ManagePacksViewController: NSViewController {
    /// The sheet's width.
    package static let width = ComposerPackManagement.width
    /// A row's height.
    package static let rowHeight = ComposerPackManagement.rowHeight

    /// The rows shown, in the document's order.
    package private(set) var packs: [ManagedPack]
    /// Called with the pack whose Remove was pressed; its row goes at once.
    package var onRemove: @MainActor (ImagePackID) -> Void = { _ in }
    /// Called by Done and Escape.
    package var onDone: @MainActor () -> Void = {}
    /// The rows' views, in order.
    package private(set) var rows: [ManagedPackRow] = []
    /// The rows' stack.
    private let list = AppKitFormLayout.column([], spacing: 0)
    /// Shown in the list's place when there is no row.
    package let empty = ComposerPickerText.label(
        font: FabricFont.font(size: ComposerPickerText.titleSize, weight: .regular, design: .standard), ink: FabricColor.color(.metaText),
        text: L10n.managePacksEmpty())
    /// Done.
    package let done = ComposerPackManagement.action(L10n.managePacksDone(), isDefault: true)
    /// Where the rows read the packs' avatars.
    private let images: any InlineImageSource

    /// A sheet of `packs`, their avatars read from `images`.
    package init(packs: [ManagedPack], images: any InlineImageSource) {
        self.packs = packs
        self.images = images
        super.init(nibName: nil, bundle: nil)
        title = L10n.managePacksTitle()
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The title, the sentence, the rows or the empty line, and Done.
    override package func loadView() {
        let heading = ComposerPickerText.label(
            font: FabricFont.font(size: ComposerPackManagement.titleSize, weight: .bold, design: .standard),
            ink: .labelColor, text: L10n.managePacksTitle())
        let sentence = ComposerPickerText.label(
            font: FabricFont.font(size: ComposerPickerText.titleSize, weight: .regular, design: .standard),
            ink: FabricColor.color(.metaText), text: L10n.managePacksSubtitle())
        done.target = self
        done.action = #selector(finish(_:))
        view = ComposerPackManagement.sheet(heading: heading, caption: sentence, list: list, empty: empty, done: done)
        refreshRows()
    }

    /// Makes the rows again from `packs`.
    private func refreshRows() {
        rows.forEach { $0.releaseImage(); $0.removeFromSuperview() }
        rows = packs.map { pack in
            let row = ManagedPackRow(pack: pack, images: images)
            row.remove.target = self
            row.remove.action = #selector(removePressed(_:))
            row.heightAnchor.constraint(equalToConstant: Self.rowHeight).isActive = true
            row.widthAnchor.constraint(equalToConstant: ComposerPackManagement.contentWidth).isActive = true
            list.addArrangedSubview(row)
            return row
        }
        empty.isHidden = !packs.isEmpty
        list.isHidden = packs.isEmpty
    }

    /// Remove: the row goes, and the pack's reference is removed without asking.
    @objc private func removePressed(_ sender: NSButton) {
        guard let row = rows.first(where: { $0.remove === sender }) else {
            return
        }
        let id = row.pack.id
        packs.removeAll { $0.id == id }
        refreshRows()
        onRemove(id)
    }

    /// Done.
    @objc private func finish(_ sender: Any?) {
        rows.forEach { $0.releaseImage() }
        onDone()
    }

    /// Escape closes, as Done does.
    override package func cancelOperation(_ sender: Any?) {
        finish(sender)
    }
}

/// One row of the packs sheet: the pack's 28 pt avatar (its image, else a monogram), its name and its room, and Remove.
package final class ManagedPackRow: NSView {
    /// The pack.
    package let pack: ManagedPack
    /// The pack's image, when it has one.
    package let picture = StickerImageView()
    /// The monogram, when it has none.
    private let monogram: AvatarView
    /// The pack's name.
    package let name = ComposerPickerText.label(
        font: FabricFont.font(size: ComposerPackManagement.nameSize, weight: .regular, design: .standard), ink: .labelColor)
    /// The room's name, or the room ID of an unavailable pack.
    package let room = ComposerPickerText.label(
        font: FabricFont.font(size: ComposerPickerText.detailSize, weight: .regular, design: .standard), ink: FabricColor.color(.metaText))
    /// Remove.
    package let remove = ComposerPackManagement.action(L10n.managePacksRemove())
    /// Where the avatar is read.
    private let images: any InlineImageSource
    /// The avatar's subscription.
    private var token: MediaInterestToken?

    /// A row of `pack`, its avatar read from `images`.
    init(pack: ManagedPack, images: any InlineImageSource) {
        self.pack = pack
        self.images = images
        monogram = AvatarView(side: ComposerPackManagement.pictureSide, surface: .card)
        super.init(frame: .zero)
        picture.radius = ComposerStickerFrames.avatarRadius
        picture.hideFromVoiceOver()
        monogram.setAccessibilityElement(false)
        let shownName: String
        switch pack.state {
        case .available(let packName, let roomName, let avatar):
            shownName = packName
            name.stringValue = packName
            room.stringValue = roomName
            if let avatar {
                let view = picture
                token = images.subscribe(InlineImage(source: avatar, alt: UserText(packName), kind: .picture(.absent)), pixels: Int(2 * ComposerPackManagement.pictureSide)) { image in
                    view.image = image
                }
            } else {
                monogram.show(.roomMonogram(roomID: pack.id.room.rawValue, name: packName))
            }
        case .unavailable:
            shownName = L10n.managePacksUnavailable()
            name.stringValue = shownName
            room.stringValue = pack.id.room.rawValue
            monogram.show(.roomMonogram(roomID: pack.id.room.rawValue, name: nil))
        }
        picture.isHidden = token == nil
        monogram.isHidden = token != nil
        remove.setVoiceOverHelp(L10n.managePacksRemoveHelp(pack: shownName))
        [picture, monogram, name, room, remove].forEach(addSubview)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("\(name.stringValue), \(room.stringValue)")
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Ends the avatar's subscription.
    func releaseImage() {
        if let token {
            images.release(token)
            self.token = nil
        }
    }

    /// The avatar, the two lines, and Remove at the trailing edge.
    override package func layout() {
        super.layout()
        ComposerPackManagement.place(in: bounds, images: [picture, monogram], name: name, source: room, remove: remove)
    }
}
