package import AppKit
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
    package static let width: CGFloat = 420
    /// A row's height.
    package static let rowHeight: CGFloat = 44

    /// The rows shown, in the document's order.
    package private(set) var packs: [ManagedPack]
    /// Called with the pack whose Remove was pressed; its row goes at once.
    package var onRemove: @MainActor (ImagePackID) -> Void = { _ in }
    /// Called by Done and Escape.
    package var onDone: @MainActor () -> Void = {}
    /// The rows' views, in order.
    package private(set) var rows: [ManagedPackRow] = []
    /// The rows' stack.
    private let list = NSStackView()
    /// Shown in the list's place when there is no row.
    package let empty = NSTextField(labelWithString: L10n.managePacksEmpty())
    /// Done.
    package let done = NSButton(title: L10n.managePacksDone(), target: nil, action: nil)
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
        let heading = NSTextField(labelWithString: L10n.managePacksTitle())
        heading.font = FabricFont.font(size: 17, weight: .bold, design: .standard)
        let sentence = NSTextField(labelWithString: L10n.managePacksSubtitle())
        sentence.font = FabricFont.font(size: 13, weight: .regular, design: .standard)
        sentence.textColor = FabricColor.color(.metaText)
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 0
        empty.font = FabricFont.font(size: 13, weight: .regular, design: .standard)
        empty.textColor = FabricColor.color(.metaText)
        done.bezelStyle = .push
        done.keyEquivalent = "\r"
        done.target = self
        done.action = #selector(finish(_:))
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let footer = NSStackView(views: [spacer, done])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.widthAnchor.constraint(equalToConstant: Self.width - 40).isActive = true
        let column = ManagePacksShortcutColumn(views: [heading, sentence, list, empty, footer])
        column.performShortcut = { [weak self] command in self?.performShortcut(command) == true }
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 12
        column.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        column.setCustomSpacing(4, after: heading)
        column.widthAnchor.constraint(equalToConstant: Self.width).isActive = true
        list.widthAnchor.constraint(equalToConstant: Self.width - 40).isActive = true
        view = column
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
            row.widthAnchor.constraint(equalToConstant: Self.width - 40).isActive = true
            list.addArrangedSubview(row)
            return row
        }
        empty.isHidden = !packs.isEmpty
        list.isHidden = packs.isEmpty
    }

    /// Runs the sheet's actions on the same controls as a click.
    private func performShortcut(_ command: ShortcutCommand) -> Bool {
        switch command.id {
        case ComposerShortcuts.finishManagePacks.id:
            finish(nil)
            return true
        case ComposerShortcuts.removeManagedPack.id:
            guard let focused = FormKit.window(of: view)?.firstResponder as? NSButton, rows.contains(where: { $0.remove === focused }) else { return false }
            removePressed(focused)
            return true
        default: return false
        }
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
    package let name = NSTextField(labelWithString: "")
    /// The room's name, or the room ID of an unavailable pack.
    package let room = NSTextField(labelWithString: "")
    /// Remove.
    package let remove = NSButton(title: L10n.managePacksRemove(), target: nil, action: nil)
    /// Where the avatar is read.
    private let images: any InlineImageSource
    /// The avatar's subscription.
    private var token: MediaInterestToken?

    /// A row of `pack`, its avatar read from `images`.
    init(pack: ManagedPack, images: any InlineImageSource) {
        self.pack = pack
        self.images = images
        monogram = AvatarView(side: 28, surface: .card)
        super.init(frame: .zero)
        name.font = FabricFont.font(size: 14, weight: .regular, design: .standard)
        room.font = FabricFont.font(size: 12, weight: .regular, design: .standard)
        room.textColor = FabricColor.color(.metaText)
        for label in [name, room] {
            label.lineBreakMode = .byTruncatingTail
        }
        remove.bezelStyle = .push
        remove.controlSize = .small
        picture.radius = 6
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
                token = images.subscribe(InlineImage(source: avatar, alt: UserText(packName), kind: .picture(.absent)), pixels: 56) { image in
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
        let avatar = CGRect(x: 0, y: (bounds.height - 28) / 2, width: 28, height: 28)
        picture.frame = avatar
        monogram.frame = avatar
        let removeSize = remove.fittingSize
        remove.frame = CGRect(x: bounds.width - removeSize.width, y: (bounds.height - removeSize.height) / 2, width: removeSize.width, height: removeSize.height)
        let textWidth = max(remove.frame.minX - 40 - 8, 0)
        name.frame = CGRect(x: 40, y: bounds.height / 2, width: textWidth, height: 18)
        room.frame = CGRect(x: 40, y: bounds.height / 2 - 16, width: textWidth, height: 15)
    }
}


/// Delivers assigned commands in the sheet's own AppKit window.
private final class ManagePacksShortcutColumn: NSStackView {
    /// The sheet controller's command action.
    var performShortcut: (ShortcutCommand) -> Bool = { _ in false }

    /// Resolves the current keys at each press.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let commands = [ComposerShortcuts.removeManagedPack, ComposerShortcuts.finishManagePacks]
        if let command = commands.first(where: { command in
            ShortcutBindings.shared.keys(for: command).contains { $0.matches(event) }
        }), performShortcut(command) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
