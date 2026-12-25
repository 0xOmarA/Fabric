package import AppKit
package import FabricComponents
internal import FabricCore
package import FabricPresentation
internal import FabricProtocol
internal import FabricRichText
internal import FabricRuntime
internal import FabricStrings
package import FabricSync
internal import FabricTextLayout

/// What the sticker picker shows in one conversation (DESIGN.md C57): the packs offering stickers here, the Recents
/// they hold, the names of the packs' rooms, and whether the conversation is encrypted, which adds the footer saying
/// pack images are not.
package struct StickerPickerContent {
    /// The packs, in priority order.
    package let shelf: StickerShelf
    /// The recent stickers the shelf holds, newest first.
    package let recents: [StickerChoice]
    /// Whether the conversation has `m.room.encryption`.
    package let encrypted: Bool
    /// The locale room names are written in.
    package let locale: Locale
    /// Whether a room whose packs are offered here is not loaded completely yet, so packs may still come
    /// (`ImagePackSet.incompleteRooms`): with none on the shelf, the picker says it is loading instead of "No Sticker
    /// Packs".
    package let loading: Bool
    /// The local catalogue could not be read.
    package let unavailable: Bool
    /// Whether the tabs carry their menu (Use in All Conversations, Manage Packs…), which writes account data: a
    /// guest's do not (`guest_access.md`).
    package let tabMenus: Bool

    /// Content from its parts.
    package init(
        shelf: StickerShelf, recents: [StickerChoice], encrypted: Bool, locale: Locale, loading: Bool = false, unavailable: Bool = false, tabMenus: Bool = true
    ) {
        self.shelf = shelf
        self.recents = recents
        self.encrypted = encrypted
        self.locale = locale
        self.loading = loading
        self.unavailable = unavailable
        self.tabMenus = tabMenus
    }

    /// The name `pack` is shown by: its own, else its room's.
    package func name(of pack: ImagePack) -> String {
        Self.name(of: pack, locale: locale)
    }

    /// The name `pack` is shown by in `locale`: its own, else its room's (the sticker picker, the `:` rows, the packs
    /// sheet).
    nonisolated package static func name(of pack: ImagePack, locale: Locale) -> String {
        switch pack.name {
        case .declared(let text): text.revealForDisplay()
        case .room(let name): RoomListText.title(RoomTitle(name, locale: locale), locale: locale)
        }
    }

    /// The pack header's second line: the room that defines `pack` and its images counted by usage.
    package func source(of pack: ImagePack) -> String {
        let counts = StickerShelf.counts(of: pack)
        let stickers = L10n.stickerPickerStickerCount(count: counts.stickers)
        let emoji = L10n.stickerPickerEmojiCount(count: counts.emoji)
        let counted =
            switch (counts.stickers > 0, counts.emoji > 0) {
            case (true, true): L10n.stickerPickerBothCounts(stickers: stickers, emoji: emoji)
            case (false, true): emoji
            case (true, false), (false, false): stickers
            }
        return L10n.stickerPickerPackSource(room: RoomListText.title(RoomTitle(pack.roomName, locale: locale), locale: locale), counts: counted)
    }
}

/// Where the sticker picker sits (DESIGN.md C57): above its button, centred on it, inside the conversation's own pane
/// as Slack's picker stays over the messages: where it would cross the pane's leading (or trailing) edge it is clamped
/// to that edge with a 16 pt inset, so it extends to the other side of the button instead.
nonisolated package enum StickerPickerPlacement {
    /// The horizontal margin in the containing pane.
    package static let inset = ComposerStickerMetrics.paneInset
    /// Separates the picker from its Add button.
    package static let gap = ComposerStickerMetrics.anchorGap

    /// Fits the picker inside the pane in the window's coordinates.
    package static func frame(size: CGSize, anchor: CGRect, pane: CGRect?) -> CGRect {
        ComposerStickerPlacement.frame(size: size, anchor: anchor, pane: pane)
    }
}

/// The tab the sticker picker shows.
package enum StickerTab: Equatable {
    /// The stickers last sent from this Mac.
    case recents
    /// One pack, by its place on the shelf.
    case pack(Int)
}

/// The sticker picker (DESIGN.md C57): Add menu > Stickers opens it from the + circle as a card drawn inside the
/// conversation's window, as the reaction picker is (`EmojiPicker`): a popover of a window whose app is not the active one
/// was never put on screen (row B17, 2026-11-18), and a transient popover closes, losing the person's place, whenever
/// the app loses focus. A click outside the card, or Escape, closes it choosing nothing. A strip of
/// tabs (Recents, then one per pack), a search over every pack's stickers, the pack header, a grid of four columns,
/// and a footer with the hovered or selected sticker's body. In an encrypted conversation the privacy disclosure
/// follows the pack header. A click on a sticker, or Return or Space on the selected one,
/// chooses it: the picker closes, then hands it on to be sent. Hovering, selecting, searching and switching tabs send
/// nothing, and a click that only brings Fabric forward chooses nothing (`StickerCell.acceptsFirstMouse`).
///
/// Off screen (`SurfacePresentation.offscreen`) nothing is ordered and the recorder notes each show and close.
///
/// ```swift
/// let picker = StickerPickerController(content: content, images: inlineImages, presentation: .onScreen)
/// picker.onChoose = { sticker, preview in send(sticker, preview) }
/// picker.show(from: plusButton)
/// ```
package final class StickerPickerController: ProgrammaticViewController, NSTextFieldDelegate {
    /// The selected sticker and the image already displayed in its cell, after the picker closes.
    package var onChoose: @MainActor (StickerChoice, CGImage?) -> Void = { _, _ in }
    /// Called once the picker closed.
    package var onClose: @MainActor () -> Void = {}
    /// Called with a pack and whether it is now used in all conversations (a tab's Use in All Conversations).
    package var onUseEverywhere: @MainActor (ImagePackID, Bool) -> Void = { _, _ in }
    /// Called by Manage Packs…, once the picker closed.
    package var onManagePacks: @MainActor () -> Void = {}
    package let pickerView: StickerPickerView
    /// Whether the card goes on screen.
    private let presentation: SurfacePresentation
    /// The click monitor that closes the card on a click outside it, while it shows on screen.
    private var outsideClicks: Any?
    private var resizeObservation: NotificationObservation?
    /// What had the keyboard before the card took it, which gets it back when the card closes.
    package private(set) weak var previousResponder: NSResponder?
    /// The button and the pane the card was placed from, in window coordinates, so a change of its height keeps it there.
    private var placement: (anchor: CGRect, pane: CGRect?)?
    package private(set) var isShown = false

    /// A picker of `content`, its images read from `images`, shown as `presentation` says.
    package init(content: StickerPickerContent, images: any InlineImageSource, presentation: SurfacePresentation) {
        self.presentation = presentation
        pickerView = StickerPickerView(content: content, images: images)
        super.init()
        pickerView.search.delegate = self
        pickerView.onChoose = { [weak self] sticker in
            self?.choose(sticker)
        }
        pickerView.onCancel = { [weak self] in
            self?.close()
        }
        pickerView.onResize = { [weak self] size in
            self?.place(size: size)
        }
        pickerView.onUseEverywhere = { [weak self] pack, used in
            self?.onUseEverywhere(pack, used)
        }
        pickerView.onManagePacks = { [weak self] in
            guard let self else {
                return
            }
            self.close()
            self.onManagePacks()
        }
    }

    override package func loadView() {
        view = pickerView
    }

    /// Where the picker was placed, in its window's coordinates (`StickerPickerPlacement`); nil until it shows.
    package private(set) var placedFrame: CGRect?

    /// Shows the picker springing from `anchor`, kept inside `pane` (the conversation's own pane) when one is given,
    /// with the focus on the grid.
    package func show(from anchor: NSView, within pane: NSView? = nil) {
        loadViewIfNeeded()
        isShown = true
        pickerView.layoutSubtreeIfNeeded()
        place(from: anchor, within: pane)
        switch presentation {
        case .onScreen:
            guard let window = FormKit.window(of: anchor), let content = window.contentView, let frame = placedFrame else {
                isShown = false
                onClose()
                return
            }
            pickerView.frame = content.convert(frame, from: nil)
            content.addSubview(pickerView, positioned: .above, relativeTo: nil)
            resizeObservation = NotificationObservation(center: .default, names: [NSWindow.didResizeNotification], object: window, delivery: .duringPost) {
                [weak self, weak window, weak anchor, weak pane] in
                guard let self, isShown, let window, let anchor else { return }
                let choice = pickerView.grid.selected
                window.layoutIfNeeded()
                place(from: anchor, within: pane)
                pickerView.layoutSubtreeIfNeeded()
                if let choice { pickerView.grid.previewResult(choice) }
            }
            previousResponder = window.firstResponder
            window.makeFirstResponder(pickerView.grid)
            outsideClicks = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
                guard let self, event.windowNumber == window.windowNumber else {
                    return event
                }
                if self.pickerView.bounds.contains(self.pickerView.convert(event.locationInWindow, from: nil)) {
                    return event
                }
                // A click outside only closes the card, as the reaction picker's does: it reaches nothing under it.
                self.close()
                return nil
            }
        case .offscreen(let recorder):
            recorder.recordShown(.stickerPicker)
        }
    }

    private func place(from anchor: NSView, within pane: NSView?) {
        placement = (anchor.convert(anchor.bounds, to: nil), pane.map { $0.convert($0.bounds, to: nil) })
        pickerView.availableWidth = ComposerStickerPlacement.width(StickerPickerView.width, within: placement?.pane)
        place(size: pickerView.preferredSize)
    }

    /// Places the card of `size` from the button and pane it was shown from (`StickerPickerPlacement`), moving it there
    /// when it shows in a window.
    private func place(size: CGSize) {
        guard let placement else {
            return
        }
        let frame = StickerPickerPlacement.frame(size: size, anchor: placement.anchor, pane: placement.pane)
        placedFrame = frame
        pickerView.setFrameSize(frame.size)
        if case .onScreen = presentation, isShown, let content = FormKit.window(of: pickerView)?.contentView {
            pickerView.frame = content.convert(frame, from: nil)
        }
    }

    /// Shows `content` in place of what the picker shows (the packs arrived), keeping the tab when it is still there.
    package func update(_ content: StickerPickerContent) {
        pickerView.update(content)
    }

    /// Chooses `sticker`: closes, then hands it on.
    package func choose(_ sticker: StickerChoice) {
        guard isShown, let cell = pickerView.grid.cells.first(where: { $0.sticker == sticker }) else { return }
        let preview = cell.picture.image
        close()
        onChoose(sticker, preview)
    }

    /// Closes the picker; nothing is chosen.
    package func close(restoringFocus: Bool = true) {
        guard isShown else {
            return
        }
        isShown = false
        resizeObservation = nil
        pickerView.releaseImages()
        switch presentation {
        case .onScreen:
            let window = FormKit.window(of: pickerView)
            pickerView.removeFromSuperview()
            if let outsideClicks {
                NSEvent.removeMonitor(outsideClicks)
            }
            outsideClicks = nil
            if restoringFocus { window?.makeFirstResponder(previousResponder) }
        case .offscreen(let recorder):
            if recorder.isVisible(.stickerPicker) {
                recorder.recordHidden(.stickerPicker)
            }
        }
        onClose()
    }

    /// Whether this picker owns the focused view.
    package var ownsKeyboard: Bool {
        guard let focused = FormKit.window(of: pickerView)?.firstResponder as? NSView else { return false }
        if let editor = focused as? NSTextView, editor.isFieldEditor {
            return (editor.delegate as? NSView)?.isDescendant(of: pickerView) == true
        }
        return focused.isDescendant(of: pickerView)
    }

    /// The existing picker action for the given command.
    package func action(for command: ShortcutCommand) -> (() -> Void)? {
        guard isShown else { return nil }
        let grid = pickerView.grid
        switch command.id {
        case ComposerPickerCommand.searchStickers.shortcut.id:
            return { [weak self] in
                if let view = self?.pickerView { FormKit.window(of: view)?.makeFirstResponder(view.search) }
            }
        case ComposerPickerCommand.recentStickers.shortcut.id: return { [weak self] in self?.pickerView.show(.recents) }
        case ComposerPickerCommand.nextStickerPack.shortcut.id: return pickerView.packAction(step: 1)
        case ComposerPickerCommand.previousStickerPack.shortcut.id: return pickerView.packAction(step: -1)
        case ComposerPickerCommand.stickerUp.shortcut.id: return { grid.moveRow(by: -1) }
        case ComposerPickerCommand.stickerDown.shortcut.id: return { grid.moveRow(by: 1) }
        case ComposerPickerCommand.stickerLeft.shortcut.id: return { grid.moveSelection(by: -1) }
        case ComposerPickerCommand.stickerRight.shortcut.id: return { grid.moveSelection(by: 1) }
        case ComposerPickerCommand.chooseSticker.shortcut.id:
            guard let sticker = grid.selectedSticker else { return nil }
            return { [weak self] in self?.choose(sticker) }
        case ComposerPickerCommand.useStickerPackEverywhere.shortcut.id: return pickerView.usePackEverywhereAction
        case ComposerPickerCommand.manageStickerPacks.shortcut.id: return pickerView.managePacksAction
        case ComposerPickerCommand.stickerEncryptionDetails.shortcut.id: return pickerView.encryptionAction
        case ComposerPickerCommand.closeStickers.shortcut.id: return { [weak self] in self?.close() }
        default: return nil
        }
    }

    /// Each keystroke in the search field filters the grid.
    package func controlTextDidChange(_ notification: Notification) {
        pickerView.filter(pickerView.search.stringValue)
    }

    /// The search field's keys: ↓ moves into the grid, Return chooses the selected sticker, Escape closes.
    package func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        switch commandSelector {
        case #selector(NSResponder.moveDown(_:)):
            FormKit.window(of: pickerView)?.makeFirstResponder(pickerView.grid)
            pickerView.grid.moveSelection(by: 0)
        case #selector(NSResponder.insertNewline(_:)):
            if let sticker = pickerView.grid.selectedSticker {
                choose(sticker)
            }
        case #selector(NSResponder.cancelOperation(_:)): close()
        default: return false
        }
        return true
    }
}

/// The picker's content, laid out as DESIGN.md C57 gives it: a 32 pt tab strip, the search field, the 44 pt pack
/// header, the grid, and a 32 pt footer, with the encryption line under it in an encrypted conversation.
package final class StickerPickerView: ComposerPickerCard {
    package static let width = ComposerStickerMetrics.width
    /// The tallest the picker is with its footer closed.
    package static let maximumHeight = ComposerStickerMetrics.height
    package static let stripHeight = ComposerPackTabs.pitch
    /// A pack tab's avatar.
    package static let tabAvatar = ComposerStickerFrames.tabAvatar
    /// The search band's height.
    package static let searchHeight = ComposerStickerFrames.searchHeight
    /// The pack header's height.
    package static let headerHeight = ComposerStickerFrames.headerHeight
    package static let headerAvatar = ComposerStickerFrames.headerAvatar
    package static let footerHeight = ComposerStickerFrames.footerHeight
    /// The encryption line's height.
    package static let encryptionLineHeight = ComposerStickerFrames.encryptionLineHeight
    package static let inset = ComposerPackTabs.inset

    /// Semibold titles and regular supporting text keep distinct roles.
    private static let titleFont = FabricFont.font(size: ComposerPickerText.titleSize, weight: .semibold, design: .standard)
    /// Supporting text uses the compact picker detail size.
    private static let detailFont = FabricFont.font(size: ComposerPickerText.detailSize, weight: .regular, design: .standard)

    package private(set) var content: StickerPickerContent
    /// The tabs: Recents, then one per pack.
    package private(set) var tabs: [StickerTabButton] = []
    /// The pack strip scrolls horizontally when there are many packs.
    private let packTabs = ComposerPackTabs()
    /// The underline under the active tab.
    package let tabUnderline = ComposerSurfacePlate(radius: 0) { (FabricColor.color(ThemeColourRole.tabUnderline), nil) }
    /// The hairline under the strip.
    private let stripRule = ComposerFillView(fill: .hairline, radius: 0)
    private let searchBox = ComposerFillView(fill: nil, radius: ComposerPickerText.searchRadius)
    package let search = AccessibleTextField(string: "")
    package let headerAvatar = StickerImageView()
    /// The header's pack name.
    package let headerName = ComposerPickerText.label(font: StickerPickerView.titleFont, ink: FabricColor.color(.bodyText))
    /// The header's room and counts.
    package let headerSource = ComposerPickerText.label(font: StickerPickerView.detailFont, ink: FabricColor.color(.metaText))
    /// The grid's scroll view.
    private let scroll = NSScrollView()
    package let grid: StickerGridView
    /// Shown in the grid's place when there is nothing to show.
    package let emptyTitle = ComposerPickerText.label(font: StickerPickerView.titleFont, ink: FabricColor.color(.bodyText), centered: true)
    /// Under the empty title.
    package let emptyDetail = ComposerPickerText.label(font: StickerPickerView.detailFont, ink: FabricColor.color(.metaText), wrapping: true, centered: true)
    /// Lets the same picker reread a failed local catalogue.
    package let retryCatalogue = ContentLinkButton(title: L10n.designTryAgain(), font: StickerPickerView.detailFont)
    private let footerRule = ComposerFillView(fill: .hairline, radius: 0)
    /// The hovered or selected sticker's body.
    package let footerBody = ComposerPickerText.label(font: StickerPickerView.detailFont, ink: FabricColor.color(.metaText))
    /// The encryption line's hairline.
    private let encryptionRule = ComposerFillView(fill: .hairline, radius: 0)
    /// "Stickers aren't encrypted, so your server can see them.": a disclosure button, in an encrypted conversation only.
    package let encryptionLine = StickerDisclosureButton()
    /// What the encryption line opens.
    package let encryptionDetail = ComposerPickerText.label(
        font: StickerPickerView.detailFont, ink: FabricColor.color(.metaText), wrapping: true, text: L10n.stickerPickerUnencryptedDetail())
    package private(set) var activeTab: StickerTab
    /// Called with the sticker the user chose.
    var onChoose: @MainActor (StickerChoice) -> Void = { _ in }
    /// Called when the user asks to close.
    var onCancel: @MainActor () -> Void = {}
    /// Called with the picker's new size when the footer opens or closes.
    var onResize: @MainActor (CGSize) -> Void = { _ in }
    /// Called with a pack and whether it is now used in all conversations (its tab's menu).
    var onUseEverywhere: @MainActor (ImagePackID, Bool) -> Void = { _, _ in }
    /// Called by a tab menu's Manage Packs….
    var onManagePacks: @MainActor () -> Void = {}
    /// Called when the current pack catalogue should be read again.
    package var onRetryCatalogue: @MainActor () -> Void = {}
    /// The packs whose Use in All Conversations was chosen or cleared here, which the checkmark follows at once.
    private var usedEverywhere: [ImagePackID: Bool] = [:]
    private let images: any InlineImageSource
    /// The header avatar's subscription.
    private var headerToken: MediaInterestToken?

    /// A picker of `content`, reading its images from `images`.
    init(content: StickerPickerContent, images: any InlineImageSource) {
        self.content = content
        self.images = images
        grid = StickerGridView(images: images)
        activeTab = content.recents.isEmpty && !content.shelf.packs.isEmpty ? .pack(0) : .recents
        super.init(size: CGSize(width: Self.width, height: Self.maximumHeight), shadow: MenuCardLayout.shadow(), edge: { FabricColor.color(.hairline) }) {
            FabricColor.color(.menuCardFill)
        }
        identifier = NSUserInterfaceItemIdentifier("fabric.sticker-picker")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L10n.stickerPickerLabel())
        build()
        show(activeTab)
        frame.size = preferredSize
    }

    /// Whether any pack offers stickers here.
    private var hasPacks: Bool {
        !content.shelf.packs.isEmpty
    }

    /// The width allowed by the containing composer pane.
    package var availableWidth = ComposerStickerMetrics.width

    /// The picker's size: 420 pt with the footer closed, taller by the opened text.
    package var preferredSize: CGSize {
        let opened = encryptionLine.isOpen ? detailHeight + 8 : 0
        let wrapped = content.encrypted ? lineHeight - Self.encryptionLineHeight : 0
        return CGSize(width: availableWidth, height: Self.maximumHeight + opened + wrapped)
    }

    /// The encryption line's height at the picker's width: one line's, or taller as its words wrap.
    package var lineHeight: CGFloat {
        Self.encryptionLineHeight(of: L10n.stickerPickerUnencrypted(), width: availableWidth)
    }

    /// The height of the encryption line showing `text` in a picker `width` wide: one line's 28 pt, or taller as the
    /// words wrap, since a line saying something is not encrypted is never cut (DESIGN.md C57).
    package static func encryptionLineHeight(of text: String, width: CGFloat) -> CGFloat {
        let available = max(width - 2 * inset - StickerDisclosureButton.textLeading, 1)
        let bounds = (text as NSString).boundingRect(
            with: CGSize(width: available, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: StickerDisclosureButton.font])
        return max(encryptionLineHeight, ceil(bounds.height) + 13)
    }

    /// The opened text's height.
    private var detailHeight: CGFloat {
        encryptionDetail.preferredMaxLayoutWidth = max(availableWidth - 2 * Self.inset, 1)
        return ceil(encryptionDetail.intrinsicContentSize.height)
    }

    /// Shows `content` in place of the picker's: the tabs are made again, the tab shown stays when it is still there,
    /// and the first pack opens when the picker had none.
    func update(_ content: StickerPickerContent) {
        let hadPacks = hasPacks
        let pack: ImagePackID? = if case .pack(let index) = activeTab { self.content.shelf.packs[index].id } else { nil }
        let choice = grid.selectedSticker
        self.content = content
        tabs.forEach { $0.releaseImage(); $0.removeFromSuperview() }
        tabs = []
        buildTabs()
        let fallback: StickerTab = content.recents.isEmpty && hasPacks ? .pack(0) : .recents
        if let pack, let index = content.shelf.packs.firstIndex(where: { $0.id == pack }) {
            activeTab = .pack(index)
        } else if pack != nil || !hadPacks {
            activeTab = fallback
        }
        refresh(query: search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines), restoring: choice)
        linkKeyLoop()
    }

    /// The tabs: Recents, then one per pack.
    private func buildTabs() {
        let recents = StickerTabButton(symbol: .clock, label: L10n.stickerPickerRecents())
        recents.target = self
        recents.action = #selector(tabChosen(_:))
        recents.tag = -1
        tabs.append(recents)
        let names = content.shelf.packs.map { (name: content.name(of: $0), roomID: $0.id.room.rawValue) }
        let marks = SpaceTileInitials.faces(of: names, locale: content.locale)
        for (index, pack) in content.shelf.packs.enumerated() {
            let tab = StickerTabButton(pack: pack, label: names[index].name, mark: marks[index].text, images: images)
            tab.target = self
            tab.action = #selector(tabChosen(_:))
            tab.tag = index
            tabs.append(tab)
        }
        tabs.forEach(packTabs.strip.addSubview)
        if content.tabMenus {
            for tab in tabs {
                tab.menu = tabMenu(for: tab.tag)
            }
        }
    }

    /// Whether `pack` is used in all conversations: as chosen here, else as its source says.
    package func isUsedEverywhere(_ pack: ImagePack) -> Bool {
        usedEverywhere[pack.id] ?? (pack.source == .enabledGlobally)
    }

    /// The menu of the tab `tag` (-1 for Recents): Use in All Conversations, checked while the pack is, a separator and
    /// Manage Packs…; Recents' holds Manage Packs… alone (DESIGN.md C57 "Pack tab menu").
    private func tabMenu(for tag: Int) -> NSMenu {
        let menu = NSMenu()
        if content.shelf.packs.indices.contains(tag) {
            let use = NSMenuItem(title: L10n.stickerPickerUseEverywhere(), action: #selector(useEverywhereChosen(_:)), keyEquivalent: "")
            use.target = self
            use.tag = tag
            use.state = isUsedEverywhere(content.shelf.packs[tag]) ? .on : .off
            menu.addItem(use)
            menu.addItem(.separator())
        }
        let manage = NSMenuItem(title: L10n.stickerPickerManagePacks(), action: #selector(managePacksChosen(_:)), keyEquivalent: "")
        manage.target = self
        menu.addItem(manage)
        return menu
    }

    /// The next or previous pack, if the strip has one in that direction.
    func packAction(step: Int) -> (() -> Void)? {
        let index: Int
        switch activeTab {
        case .recents: index = -1
        case .pack(let pack): index = pack
        }
        let next = index + step
        guard content.shelf.packs.indices.contains(next) else { return nil }
        return { [weak self] in self?.show(.pack(next)) }
    }

    /// The active pack's tab menu action.
    var usePackEverywhereAction: (() -> Void)? {
        guard content.tabMenus, case .pack(let index) = activeTab, content.shelf.packs.indices.contains(index) else { return nil }
        return { [weak self] in
            guard let self else { return }
            let item = self.tabMenu(for: index).items.first
            if let item { self.useEverywhereChosen(item) }
        }
    }

    /// The tab menu's Manage Packs action.
    var managePacksAction: (() -> Void)? {
        guard content.tabMenus else { return nil }
        return { [weak self] in self?.onManagePacks() }
    }

    /// The details control in encrypted rooms.
    var encryptionAction: (() -> Void)? {
        content.encrypted ? { [weak self] in self?.toggleEncryptionDetail(nil) } : nil
    }

    /// Use in All Conversations was chosen: the pack's reference is added or removed, and the checkmark follows at once.
    @objc private func useEverywhereChosen(_ sender: NSMenuItem) {
        guard content.shelf.packs.indices.contains(sender.tag) else {
            return
        }
        let pack = content.shelf.packs[sender.tag]
        let now = !isUsedEverywhere(pack)
        usedEverywhere[pack.id] = now
        sender.state = now ? .on : .off
        onUseEverywhere(pack.id, now)
    }

    /// Manage Packs… was chosen.
    @objc private func managePacksChosen(_ sender: NSMenuItem) {
        onManagePacks()
    }

    /// A short viewport can still show the disclosure without pushing the grid beyond the card.
    private let detailScroll = NSScrollView()
    /// The full disclosure copy remains scrollable when its preferred height does not fit.
    private let detailDocument = ComposerFlippedView()
    /// Recomputes pointer reach when the native clip view scrolls a sticker under it.
    private var gridScrollObservation: NotificationObservation?

    /// Installs the picker controls, scroll documents and callbacks.
    private func build() {
        buildTabs()
        packTabs.strip.addSubview(tabUnderline)
        addSubview(packTabs)
        addSubview(stripRule)
        ComposerPickerText.configureSearch(
            search, placeholder: L10n.stickerPickerSearch(), font: FabricFont.font(size: ComposerPickerText.titleSize, weight: .regular, design: .standard),
            ink: FabricColor.color(.composerText), placeholderInk: FabricColor.color(.composerPlaceholder))
        search.keyboardChanged = { [weak self] _ in self?.needsDisplay = true }
        searchBox.addSubview(search)
        addSubview(searchBox)
        headerAvatar.radius = ComposerStickerFrames.avatarRadius
        headerAvatar.hideFromVoiceOver()
        [headerAvatar, headerName, headerSource].forEach(addSubview)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = grid
        scroll.contentView.postsBoundsChangedNotifications = true
        gridScrollObservation = NotificationObservation(
            center: .default, names: [NSView.boundsDidChangeNotification], object: scroll.contentView, delivery: .duringPost
        ) { [weak grid] in
            grid?.viewportDidScroll()
        }
        addSubview(scroll)
        [emptyTitle, emptyDetail].forEach(addSubview)
        retryCatalogue.target = self
        retryCatalogue.action = #selector(retryCataloguePressed(_:))
        addSubview(retryCatalogue)
        addSubview(footerRule)
        addSubview(footerBody)
        if content.encrypted {
            encryptionLine.target = self
            encryptionLine.action = #selector(toggleEncryptionDetail(_:))
            addSubview(encryptionRule)
            addSubview(encryptionLine)
            encryptionDetail.isHidden = true
            detailScroll.drawsBackground = false
            detailScroll.scrollerStyle = .overlay
            detailScroll.hasVerticalScroller = true
            detailScroll.autohidesScrollers = true
            detailScroll.documentView = detailDocument
            detailDocument.addSubview(encryptionDetail)
            detailScroll.isHidden = true
            addSubview(detailScroll)
        }
        grid.onChoose = { [weak self] sticker in
            self?.onChoose(sticker)
        }
        grid.onPreview = { [weak self] sticker in
            self?.footerBody.stringValue = sticker?.label ?? ""
        }
        grid.onCancel = { [weak self] in
            self?.onCancel()
        }
        linkKeyLoop()
    }

    /// Tab moves through the tabs, the search field, the grid and, in an encrypted conversation, the footer's line.
    private func linkKeyLoop() {
        for (tab, next) in zip(tabs, tabs.dropFirst()) {
            KeyViewLinkIsland.link(tab, to: next)
        }
        if let last = tabs.last {
            KeyViewLinkIsland.link(last, to: search)
        }
        if content.encrypted {
            KeyViewLinkIsland.link(search, to: encryptionLine)
            KeyViewLinkIsland.link(encryptionLine, to: grid)
        } else {
            KeyViewLinkIsland.link(search, to: grid)
        }
        KeyViewLinkIsland.link(grid, to: tabs.first)
    }

    /// Shows `tab`: its stickers in the grid, its pack in the header.
    package func show(_ tab: StickerTab) {
        activeTab = tab
        search.stringValue = ""
        refresh()
    }

    /// Filters every pack's stickers by `text` (their body or shortcode holds it); an empty text shows the tab again.
    package func filter(_ text: String) {
        refresh(query: text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Closes what the picker subscribed to.
    package func releaseImages() {
        grid.show([], label: "")
        tabs.forEach { $0.releaseImage() }
        if let headerToken {
            images.release(headerToken)
            self.headerToken = nil
        }
    }

    /// Puts the grid, the header and the empty text in step with the tab and the query.
    private func refresh(query: String = "", restoring choice: StickerChoice? = nil) {
        if let headerToken {
            images.release(headerToken)
            self.headerToken = nil
        }
        headerAvatar.image = nil
        let stickers: [StickerChoice]
        let empty: (String, String)?
        if content.unavailable {
            stickers = []
            headerName.stringValue = query.isEmpty ? L10n.stickerPickerRecents() : L10n.stickerPickerResults()
            headerSource.stringValue = ""
            empty = (L10n.stickerPickerCatalogueFailed(), "")
        } else if !query.isEmpty {
            let folded = query.lowercased()
            stickers = content.shelf.packs.flatMap { content.shelf.stickers(of: $0) }.filter {
                $0.label.lowercased().contains(folded) || $0.image.shortcode.lowercased().contains(folded)
            }
            headerName.stringValue = L10n.stickerPickerResults()
            headerSource.stringValue = content.loading && !stickers.isEmpty ? L10n.stickerPickerLoadingPacks() : ""
            empty = stickers.isEmpty
                ? (content.loading ? L10n.stickerPickerLoadingPacks() : L10n.stickerPickerNoMatch(), "")
                : nil
        } else if !hasPacks {
            stickers = []
            headerName.stringValue = L10n.stickerPickerRecents()
            headerSource.stringValue = ""
            empty = content.loading ? (L10n.stickerPickerLoadingPacks(), "") : (L10n.stickerPickerNoPacks(), L10n.stickerPickerNoPacksDetail())
        } else {
            switch activeTab {
            case .recents:
                stickers = content.recents
                headerName.stringValue = L10n.stickerPickerRecents()
                headerSource.stringValue = ""
                empty = stickers.isEmpty ? (L10n.stickerPickerNoRecents(), "") : nil
            case .pack(let index):
                let pack = content.shelf.packs[index]
                stickers = content.shelf.stickers(of: pack)
                headerName.stringValue = content.name(of: pack)
                headerSource.stringValue = content.source(of: pack)
                if let avatar = pack.avatar {
                    let view = headerAvatar
                    headerToken = images.subscribe(
                        InlineImage(source: avatar, alt: UserText(""), kind: .picture(.absent)),
                        pixels: Int(Self.headerAvatar * 2)
                    ) { image in
                        view.image = image
                    }
                }
                empty = nil
            }
        }
        headerAvatar.isHidden = headerToken == nil
        let header = [headerName.stringValue, headerSource.stringValue].filter { !$0.isEmpty }.joined(separator: ", ")
        let attribution: String? =
            switch (query.isEmpty, activeTab) {
            case (true, .pack(let index)): content.shelf.packs[index].attribution?.revealForDisplay()
            default: nil
            }
        headerName.toolTip = attribution
        headerSource.toolTip = attribution
        headerSource.setVoiceOverLabel(attribution.map { "\(headerSource.stringValue), \($0)" })
        grid.show(stickers, label: query.isEmpty ? headerName.stringValue : L10n.stickerPickerResults())
        grid.setAccessibilityHelp(header)
        emptyTitle.stringValue = empty?.0 ?? ""
        emptyDetail.stringValue = empty?.1 ?? ""
        emptyTitle.isHidden = empty == nil
        emptyDetail.isHidden = empty?.1.isEmpty ?? true
        scroll.isHidden = empty != nil
        retryCatalogue.isHidden = !content.unavailable
        footerBody.stringValue = ""
        if let choice {
            if let index = stickers.firstIndex(of: choice) { grid.previewResult(index) }
        } else if !query.isEmpty, !stickers.isEmpty {
            grid.previewResult(0)
        }
        for tab in tabs {
            tab.isActive = query.isEmpty && (tab.tag == -1 ? activeTab == .recents : activeTab == .pack(tab.tag))
        }
        needsLayout = true
    }

    /// Retries the current catalogue without closing or resetting the native search field.
    @objc private func retryCataloguePressed(_ sender: NSButton) {
        onRetryCatalogue()
    }

    /// A tab was clicked.
    @objc private func tabChosen(_ sender: NSButton) {
        show(sender.tag == -1 ? .recents : .pack(sender.tag))
    }

    /// The encryption line was pressed: the text under it shows or hides, and the picker grows or shrinks to hold it.
    @objc private func toggleEncryptionDetail(_ sender: Any?) {
        encryptionLine.isOpen.toggle()
        encryptionDetail.isHidden = !encryptionLine.isOpen
        let size = preferredSize
        setFrameSize(size)
        onResize(size)
        needsLayout = true
    }

    override package func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        drawPickerSearch(search, in: searchBox)
    }

    /// Places the mounted controls using the kit's picker geometry.
    override package func layout() {
        super.layout()
        let width = bounds.width
        packTabs.place(in: width, tabs: tabs, active: tabs.first(where: \.isActive), underline: tabUnderline)
        let open = content.encrypted && encryptionLine.isOpen
        let frames = ComposerStickerFrames(
            size: bounds.size, hasAvatar: !headerAvatar.isHidden, hasSource: !headerSource.stringValue.isEmpty,
            disclosureHeight: content.encrypted ? lineHeight : 0, detailHeight: open ? detailHeight : 0, detailOpen: open)
        stripRule.frame = frames.stripRule
        searchBox.frame = frames.searchBox
        search.frame = frames.search
        headerAvatar.frame = frames.avatar
        headerName.frame = frames.title
        headerSource.frame = frames.source
        headerSource.isHidden = headerSource.stringValue.isEmpty
        scroll.frame = frames.grid
        grid.layoutCells(width: scroll.contentSize.width)
        emptyTitle.frame = frames.emptyTitle
        emptyDetail.preferredMaxLayoutWidth = frames.emptyDetail.width
        emptyDetail.frame = frames.emptyDetail
        retryCatalogue.frame = frames.retry(in: retryCatalogue.fittingSize)
        footerRule.frame = frames.footerRule
        footerBody.frame = frames.footer
        footerBody.isHidden = frames.footer.isEmpty
        if content.encrypted {
            encryptionRule.frame = frames.encryptionRule
            encryptionLine.frame = frames.disclosure
            detailScroll.isHidden = !open || frames.explanation.height == 0
            detailScroll.frame = frames.explanation
            detailDocument.frame = frames.document
            encryptionDetail.frame = detailDocument.bounds
        }
    }
}

/// The grid of stickers: four columns of 76 pt cells with 68 pt stickers, the hovered or selected one on a `rowHover`
/// square. It takes the keyboard: arrows move the selection, Return or Space chooses it, Escape closes the picker.
package final class StickerGridView: ComposerFlippedView {
    package static let cell = ComposerStickerMetrics.cell
    /// A sticker's side inside its cell.
    package static let sticker = ComposerStickerMetrics.sticker
    package static let columns = ComposerStickerMetrics.columns

    package private(set) var stickers: [StickerChoice] = []
    /// One cell per sticker.
    package private(set) var cells: [StickerCell] = []
    /// The selected sticker's index.
    package private(set) var selected: Int?
    /// Called with the sticker chosen.
    var onChoose: @MainActor (StickerChoice) -> Void = { _ in }
    /// Called with the sticker hovered or selected, nil when none.
    var onPreview: @MainActor (StickerChoice?) -> Void = { _ in }
    /// Called on Escape.
    var onCancel: @MainActor () -> Void = {}
    /// Tracks hover across the visible grid, including scrolls under a stationary pointer.
    package let hover = HoverTracker<Int>()

    /// Keyboard navigation keeps the preview until the pointer actually moves again.
    private var previewFollowsPointer = true

    private let images: any InlineImageSource

    /// A grid reading its images from `images`.
    init(images: any InlineImageSource) {
        self.images = images
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        hover.element = { [weak self] point in self?.stickerIndex(at: point) }
        hover.changed = { [weak self] previous, next in self?.showHover(previous: previous, current: next) }
        hover.pointerMoved = { [weak self] current in
            guard let self, !previewFollowsPointer else { return }
            previewFollowsPointer = true
            previewHover(current)
        }
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    package var selectedSticker: StickerChoice? {
        selected.map { stickers[$0] }
    }

    /// Shows `stickers`, labelled `label` for VoiceOver (the pack's name); nothing is selected.
    func show(_ stickers: [StickerChoice], label: String) {
        cells.forEach { $0.release(); $0.removeFromSuperview() }
        hover.forget()
        self.stickers = stickers
        previewFollowsPointer = true
        selected = nil
        setAccessibilityLabel(label)
        cells = stickers.enumerated().map { index, sticker in
            let cell = StickerCell(sticker: sticker, images: images)
            cell.tag = index
            cell.target = self
            cell.action = #selector(cellClicked(_:))
            addSubview(cell)
            return cell
        }
        layoutCells(width: width)
    }

    /// The width the cells were last laid out in.
    private var width = CGFloat(StickerGridView.columns) * StickerGridView.cell

    /// The pane's width chooses the number of whole cells, without shrinking a target.
    private var fittedColumns = ComposerStickerMetrics.columns

    /// Places the cells in rows of up to four.
    func layoutCells(width: CGFloat) {
        self.width = width
        let columns = ComposerStickerPlacement.columns(for: width)
        fittedColumns = columns
        let rows = (cells.count + columns - 1) / columns
        setFrameSize(CGSize(width: width, height: CGFloat(rows) * Self.cell))
        let gap = max((width - CGFloat(columns) * Self.cell) / CGFloat(columns + 1), 0)
        for (index, cell) in cells.enumerated() {
            let column = CGFloat(index % columns), row = CGFloat(index / columns)
            cell.frame = CGRect(x: gap + column * (Self.cell + gap), y: row * Self.cell, width: Self.cell, height: Self.cell)
        }
        hover.recompute()
    }

    /// One tracking area follows the visible part of the document.
    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        hover.install(on: self)
    }

    /// Follows changes to the clip rectangle under a stationary pointer.
    package func viewportDidScroll() {
        if let selected, let viewport = enclosingScrollView?.documentVisibleRect, !viewport.isEmpty {
            let cell = cells[selected]
            if !viewport.contains(CGPoint(x: cell.frame.midX, y: cell.frame.midY)) {
                cell.isSelected = false
                self.selected = nil
                onPreview(nil)
            }
        }
        hover.recompute()
    }

    /// Identifies the button hit by the real window after overlay and clip-view checks.
    private func stickerIndex(at point: CGPoint) -> Int? {
        switch windowHit(at: point) {
        case .view(let view): return (view as? StickerCell)?.tag
        case .nothing: return nil
        case .outsideWindow:
            let local = convert(point, from: nil)
            return cells.first { $0.frame.contains(local) }?.tag
        }
    }

    /// Updates only the old and new pointer targets; while the preview follows the pointer, the sticker under it becomes
    /// the choice.
    private func showHover(previous: Int?, current: Int?) {
        if let previous, cells.indices.contains(previous) { cells[previous].showHover(false) }
        if let current, cells.indices.contains(current) { cells[current].showHover(true) }
        if previewFollowsPointer { previewHover(current) }
    }

    /// The pointer moved onto the sticker at `index`: it becomes the choice, so the outline, the footer and what Return
    /// sends name one sticker, as in Slack's picker (ledger B-45: the footer named the hovered sticker while the outline
    /// and Return kept the keyboard's). Off every sticker the choice and the footer stay.
    private func previewHover(_ index: Int?) {
        guard let index, stickers.indices.contains(index) else {
            onPreview(selectedSticker)
            return
        }
        select(index)
        onPreview(stickers[index])
    }

    /// Makes the sticker at `index` the choice and outlines it alone.
    private func select(_ index: Int) {
        if let selected { cells[selected].isSelected = false }
        selected = index
        cells[index].isSelected = true
    }

    /// Search still accepts Return immediately, with its choice visible in the grid and footer.
    func previewResult(_ index: Int) {
        guard cells.indices.contains(index) else { return }
        previewFollowsPointer = false
        select(index)
        cells[index].scrollToVisible(cells[index].bounds)
        onPreview(stickers[index])
    }

    /// A cell was clicked: its sticker is chosen.
    @objc private func cellClicked(_ sender: NSButton) {
        guard cells.indices.contains(sender.tag), cells[sender.tag] === sender else {
            return
        }
        onChoose(stickers[sender.tag])
    }

    /// Use the columns that actually fit this pane, including for a rebound shortcut.
    func moveRow(by rows: Int) {
        if let selected {
            let row = selected / fittedColumns + rows
            guard row >= 0, row * fittedColumns < stickers.count else { return }
        }
        moveSelection(by: rows * fittedColumns)
    }

    /// Moves the selection by `offset` cells (0 selects the first when none is), keeping it inside the grid.
    package func moveSelection(by offset: Int) {
        guard !stickers.isEmpty else {
            return
        }
        let next: Int
        if let selected {
            next = min(max(selected + offset, 0), stickers.count - 1)
        } else {
            let top = enclosingScrollView?.documentVisibleRect.minY ?? 0
            next = cells.firstIndex { $0.frame.minY >= top } ?? 0
        }
        previewResult(next)
        AccessibilityNotificationIsland.post(.focusedUIElementChanged, for: cells[next])
    }

    /// The grid takes the keyboard.
    override package var acceptsFirstResponder: Bool {
        true
    }

    /// Arrows move the selection, Return and Space choose, Escape closes.
    override package func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123: moveSelection(by: -1)
        case 124: moveSelection(by: 1)
        case 125: moveRow(by: 1)
        case 126: moveRow(by: -1)
        case 36, 76, 49:
            if let sticker = selectedSticker {
                onChoose(sticker)
            }
        case 53: onCancel()
        default: super.keyDown(with: event)
        }
    }

    /// Escape through the responder chain closes too.
    override package func cancelOperation(_ sender: Any?) {
        onCancel()
    }
}

/// One sticker of the grid: a button showing the image, labelled with its body, else its shortcode, for VoiceOver and
/// as its tooltip. A click chooses it; the click that only brings Fabric forward does not (a sticker is seen by
/// others), so `acceptsFirstMouse` answers false.
package final class StickerCell: NSButton {
    package let sticker: StickerChoice
    /// Whether the keyboard selected it.
    package var isSelected = false {
        didSet { needsDisplay = true }
    }
    /// The drawn image.
    package let picture = StickerImageView()
    /// Whether the pointer is over it.
    private var hovered = false {
        didSet { needsDisplay = true }
    }
    private let images: any InlineImageSource
    /// The image's subscription.
    private var token: MediaInterestToken?

    /// A cell of `sticker`, its image read from `images`.
    init(sticker: StickerChoice, images: any InlineImageSource) {
        self.sticker = sticker
        self.images = images
        super.init(frame: .zero)
        isBordered = false
        title = ""
        imagePosition = .noImage
        setButtonType(.momentaryChange)
        refusesFirstResponder = true
        toolTip = sticker.label
        setVoiceOverLabel(sticker.label)
        wantsLayer = true
        picture.hideFromVoiceOver()
        addSubview(picture)
        let view = picture
        token = images.subscribe(
            InlineImage(source: sticker.image.url, alt: UserText(sticker.label), kind: .picture(.absent)),
            pixels: Int(StickerGridView.sticker * 2)
        ) { image in
            view.image = image
        }
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Ends the image's subscription.
    func release() {
        if let token {
            images.release(token)
            self.token = nil
        }
    }

    /// The click that brings Fabric forward sends nothing.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        false
    }

    /// The image inside the cell.
    override package func layout() {
        super.layout()
        let inset = (bounds.width - StickerGridView.sticker) / 2
        picture.frame = bounds.insetBy(dx: inset, dy: inset)
    }

    /// The cell's image does not take native clicks from the button.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    /// The containing viewport supplies the live pointer reach.
    package func showHover(_ hovered: Bool) {
        self.hovered = hovered
    }

    /// The selection outline and pointer fill have independent geometry.
    override package func draw(_ dirtyRect: NSRect) {
        ComposerEmojiCell.drawPlate(
            in: bounds, state: InteractionState(isEnabled: isEnabled, isHovered: hovered, isPressed: isHighlighted, isFocused: isSelected),
            hoverInk: FabricColor.color(.rowHover), pressInk: FabricColor.color(.glassFill), focusInk: FabricColor.color(.link))
    }
}

/// Uses the same aspect-fit view for pack icons, stickers and emoji suggestions.
package typealias StickerImageView = ComposerPackImageView

/// One tab of the strip: the clock for Recents, or a pack's 20 pt avatar (the pack's initials if it has none),
/// labelled with the pack's name.
package final class StickerTabButton: KeyStopButton {
    /// Whether the grid shows this tab.
    package var isActive = false
    /// The pack's avatar.
    private let avatar = StickerImageView()
    /// The image source of a pack tab.
    private let images: (any InlineImageSource)?
    /// The avatar's subscription.
    private var token: MediaInterestToken?

    init(symbol: SymbolName, label: String) {
        images = nil
        super.init(frame: .zero)
        configure(label: label)
        image = FabricSymbol.image(SymbolUse(symbol, 15))
        imagePosition = .imageOnly
        contentTintColor = FabricColor.color(.composerGlyph)
    }

    /// The tab of `pack`, named `label`, its avatar read from `images`.
    init(pack: ImagePack, label: String, mark: String, images: any InlineImageSource) {
        self.images = images
        super.init(frame: .zero)
        configure(label: label)
        imagePosition = .noImage
        avatar.radius = ComposerStickerFrames.tabAvatarRadius
        avatar.hideFromVoiceOver()
        addSubview(avatar)
        if let source = pack.avatar {
            let view = avatar
            token = images.subscribe(
                InlineImage(source: source, alt: UserText(label), kind: .picture(.absent)),
                pixels: Int(StickerPickerView.tabAvatar * 2)
            ) { image in
                view.image = image
            }
        } else {
            title = mark
            let size = mark.count > 2 ? 10 : ComposerPickerText.titleSize
            font = FabricFont.font(size: size, weight: .semibold, design: .standard)
            imagePosition = .noImage
        }
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The tab's shared look.
    private func configure(label: String) {
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
        activatesFocusedReturn = true
        setVoiceOverLabel(label)
        toolTip = label
    }

    /// Ends the avatar's subscription.
    func releaseImage() {
        if let token, let images {
            images.release(token)
            self.token = nil
        }
    }

    /// The avatar in the middle.
    override package func layout() {
        super.layout()
        let side = StickerPickerView.tabAvatar
        avatar.frame = CGRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
    }
}

/// The encryption line of the picker's footer: `shield.slash` and "Stickers aren't encrypted, so your server can see
/// them.", a borderless disclosure button whose press shows the text under it and hides it again. VoiceOver reads it as
/// a disclosure, "collapsed" or "expanded", with help saying what it shows.
package final class StickerDisclosureButton: KeyStopButton {
    /// The words' font, 12 pt.
    static let font = FabricFont.font(size: ComposerPickerText.detailSize, weight: .regular, design: .standard)
    /// The words' leading inset, after the shield.
    static let textLeading = ComposerPickerText.disclosureLeading

    /// Whether the text under it shows.
    package var isOpen = false {
        didSet { setVoiceOverValue(isOpen ? L10n.a11yDisclosureExpanded() : L10n.a11yDisclosureCollapsed()) }
    }

    /// The line.
    init() {
        super.init(frame: .zero)
        ComposerPickerText.configureDisclosure(
            self, text: L10n.stickerPickerUnencrypted(), font: Self.font, ink: FabricColor.color(.metaText),
            image: FabricSymbol.image(SymbolUse(.shieldSlash, ComposerPickerText.disclosureSymbolSize)), help: L10n.stickerPickerUnencryptedHelp())
        setVoiceOverValue(L10n.a11yDisclosureCollapsed())
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }
}
