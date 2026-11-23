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

/// The pack sheet distinguishes a stored list from an unavailable read.
package enum ManagedPackRead {
    /// The saved references, including members whose packs cannot be resolved.
    case ready([ManagedPack])
    /// The local reference list could not be read.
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
/// sheet.onRemove = { id, finished in ... }
/// ```
package final class ManagePacksViewController: NSViewController {
    /// The sheet's width.
    package static let width = ComposerPackManagement.width
    /// A row's height.
    package static let rowHeight = ComposerPackManagement.rowHeight
    /// The available width within the modal's C67 edges.
    private static let contentWidth = width - 2 * FabricMetric[.sheetPadding]

    /// The rows shown, in the document's order.
    package private(set) var packs: [ManagedPack]
    /// Removes the row only after the account records the write.
    package var onRemove: @MainActor (ImagePackID, @escaping @MainActor (Bool) -> Void) -> Void = { _, finished in finished(false) }
    /// Retries the local reference list without closing the sheet.
    package var onRead: @MainActor (@escaping @MainActor (ManagedPackRead) -> Void) -> Void = { finished in finished(.unavailable) }
    /// Called by Done and Escape.
    package var onDone: @MainActor () -> Void = {}
    /// The rows' views, in order.
    package private(set) var rows: [ManagedPackRow] = []
    /// The rows' stack.
    package let list = ComposerPackList(rowWidth: ManagePacksViewController.contentWidth)
    /// Shown in the list's place when there is no row.
    package let empty = ComposerPickerText.label(
        font: FabricFont.font(size: ComposerPickerText.titleSize, weight: .regular, design: .standard), ink: FabricColor.color(.metaText),
        text: L10n.managePacksEmpty())
    /// The C67 empty list card surrounds the original explanation.
    package let emptyCard = FormSurfaceView(fill: .cardBackground, edge: .hairline, radius: FabricMetric[.searchCardRadius])
    /// The dialog's default Done action.
    package let done = FormKit.dialogFilledButton(L10n.managePacksDone(), style: .green)
    /// Describes a refused removal or a local read we cannot complete.
    package let feedback = ComposerPickerText.label(
        font: FabricFont.font(size: ComposerPickerText.titleSize, weight: .regular, design: .standard), ink: FabricColor.color(.metaText), wrapping: true)
    /// Retries an unreadable reference list.
    private let retryRead = ComposerPackManagement.action(L10n.designTryAgain())
    /// Keeps load feedback and Retry together above the list.
    private lazy var status = AppKitFormLayout.column([feedback, retryRead], spacing: ComposerPackManagement.feedbackGap)
    /// The height the parent window makes available to this sheet.
    private let availableHeight: CGFloat
    /// A failed read must never be presented as an empty reference list.
    private var readUnavailable: Bool
    /// The list is replacing a failed read.
    private var reading = false
    /// Prevents duplicate writes while a particular pack is pending.
    private var pending: Set<ImagePackID> = []
    /// Failed rows retain their own retry action.
    private var failed: Set<ImagePackID> = []
    /// Where the rows read the packs' avatars.
    private let images: any InlineImageSource

    /// A sheet of `packs`, their avatars read from `images`.
    package init(packs: [ManagedPack], images: any InlineImageSource, availableHeight: CGFloat = 480, readUnavailable: Bool = false) {
        self.packs = packs
        self.images = images
        self.availableHeight = availableHeight
        self.readUnavailable = readUnavailable
        super.init(nibName: nil, bundle: nil)
        title = L10n.managePacksTitle()
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The title, the sentence, the rows or the empty line, and Done.
    override package func loadView() {
        let sentence = ComposerPickerText.label(
            font: FabricFont.font(size: ComposerPickerText.titleSize, weight: .regular, design: .standard),
            ink: FabricColor.color(.metaText), text: L10n.managePacksSubtitle())
        done.target = self
        done.keyEquivalent = "\r"
        done.action = #selector(finish(_:))
        retryRead.target = self
        retryRead.action = #selector(reload(_:))
        feedback.preferredMaxLayoutWidth = Self.contentWidth
        feedback.maximumNumberOfLines = 2
        let padding = FabricMetric[.cardPadding]
        empty.translatesAutoresizingMaskIntoConstraints = false
        emptyCard.addSubview(empty)
        NSLayoutConstraint.activate([
            empty.leadingAnchor.constraint(equalTo: emptyCard.leadingAnchor, constant: padding),
            empty.trailingAnchor.constraint(lessThanOrEqualTo: emptyCard.trailingAnchor, constant: -padding),
            empty.topAnchor.constraint(equalTo: emptyCard.topAnchor, constant: padding),
            empty.bottomAnchor.constraint(equalTo: emptyCard.bottomAnchor, constant: -padding),
        ])
        let sheet = FormSheetView(width: Self.width, title: L10n.managePacksTitle(), subtitle: sentence, body: [status, list, emptyCard], buttons: [done])
        sheet.close.target = self
        sheet.close.action = #selector(finish(_:))
        sheet.shortcut = { [weak self] event in
            let commands = [ComposerShortcuts.removeManagedPack, ComposerShortcuts.finishManagePacks]
            guard let command = commands.first(where: { command in
                ShortcutBindings.shared.keys(for: command).contains { $0.matches(event) }
            }) else { return false }
            return self?.performShortcut(command) == true
        }
        view = sheet
        refreshRows()
    }

    /// Makes the rows again from `packs`.
    private func refreshRows() {
        rows.forEach { $0.releaseImage(); $0.removeFromSuperview() }
        rows = packs.map { pack in
            let row = ManagedPackRow(pack: pack, images: images)
            row.remove.target = self
            row.remove.action = #selector(removePressed(_:))
            row.showRemoval(pending: pending.contains(pack.id), failed: failed.contains(pack.id))
            row.heightAnchor.constraint(equalToConstant: Self.rowHeight).isActive = true
            row.widthAnchor.constraint(equalToConstant: Self.contentWidth).isActive = true
            list.rows.addArrangedSubview(row)
            return row
        }
        list.fit(count: packs.count, availableHeight: availableHeight)
        let emptyHidden = !packs.isEmpty || readUnavailable || reading
        emptyCard.isHidden = emptyHidden
        empty.isHidden = emptyHidden
        refreshStatus()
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

    /// Remove and Try Again both submit this row once, without a confirmation sheet.
    @objc private func removePressed(_ sender: NSButton) {
        guard let row = rows.first(where: { $0.remove === sender }), !pending.contains(row.pack.id) else { return }
        let id = row.pack.id
        pending.insert(id)
        failed.remove(id)
        row.showRemoval(pending: true, failed: false)
        refreshStatus()
        onRemove(id) { [weak self] recorded in
            guard let self, pending.remove(id) != nil else { return }
            if recorded {
                packs.removeAll { $0.id == id }
                refreshRows()
            } else {
                failed.insert(id)
                rows.first { $0.pack.id == id }?.showRemoval(pending: false, failed: true)
                refreshStatus()
            }
        }
    }

    /// Reads the list again using the same account scope.
    @objc private func reload(_ sender: NSButton) {
        guard !reading else { return }
        reading = true
        refreshStatus()
        onRead { [weak self] read in
            guard let self else { return }
            reading = false
            switch read {
            case .ready(let packs):
                self.packs = packs
                readUnavailable = false
            case .unavailable:
                readUnavailable = true
            }
            refreshRows()
        }
    }

    /// Keeps read failure, pending work and removal failure visibly separate from the empty list.
    private func refreshStatus() {
        let text: String
        if reading {
            text = L10n.managePacksReading()
        } else if readUnavailable {
            text = L10n.managePacksReadFailed()
        } else {
            text = failed.isEmpty ? "" : L10n.managePacksRemoveFailed()
        }
        feedback.stringValue = text
        feedback.setVoiceOverLabel(text)
        retryRead.isHidden = !readUnavailable || reading
        status.isHidden = text.isEmpty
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
        font: FabricFont.font(size: ComposerPackManagement.nameSize, weight: .regular, design: .standard), ink: FabricColor.color(.bodyText))
    /// The room's name, or the room ID of an unavailable pack.
    package let room = ComposerPickerText.label(
        font: FabricFont.font(size: ComposerPickerText.detailSize, weight: .regular, design: .standard), ink: FabricColor.color(.metaText))
    /// Remove.
    package let remove = ComposerPackManagement.action(L10n.managePacksRemove())
    /// Where the avatar is read.
    private let images: any InlineImageSource
    /// The avatar's subscription.
    private var token: MediaInterestToken?
    /// The initial Remove explanation is restored after a retry.
    private let removeHelp: String

    /// A row of `pack`, its avatar read from `images`.
    init(pack: ManagedPack, images: any InlineImageSource) {
        self.pack = pack
        self.images = images
        let packName: String
        switch pack.state {
        case .available(let name, _, _): packName = name
        case .unavailable: packName = L10n.managePacksUnavailable()
        }
        removeHelp = L10n.managePacksRemoveHelp(pack: packName)
        monogram = AvatarView(side: ComposerPackManagement.pictureSide, surface: .card)
        super.init(frame: .zero)
        picture.radius = ComposerStickerFrames.avatarRadius
        picture.hideFromVoiceOver()
        monogram.setAccessibilityElement(false)
        switch pack.state {
        case .available(let packName, let roomName, let avatar):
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
            name.stringValue = L10n.managePacksUnavailable()
            room.stringValue = pack.id.room.rawValue
            monogram.show(.roomMonogram(roomID: pack.id.room.rawValue, name: nil))
        }
        picture.isHidden = token == nil
        monogram.isHidden = token != nil
        remove.setVoiceOverHelp(removeHelp)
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

    /// A refused removal leaves the pack and offers one native retry action in place.
    func showRemoval(pending: Bool, failed: Bool) {
        let title = pending ? L10n.managePacksRemoving() : failed ? L10n.designTryAgain() : L10n.managePacksRemove()
        remove.title = title
        remove.isEnabled = !pending
        remove.setVoiceOverLabel(title)
        remove.setVoiceOverHelp(failed ? L10n.managePacksRemoveFailed() : removeHelp)
        needsLayout = true
    }

    /// The avatar, the two lines, and Remove at the trailing edge.
    override package func layout() {
        super.layout()
        ComposerPackManagement.place(in: bounds, images: [picture, monogram], name: name, source: room, remove: remove)
    }
}
