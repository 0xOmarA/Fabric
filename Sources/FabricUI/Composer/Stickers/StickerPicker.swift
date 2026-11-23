package import AppKit
internal import FabricCore
package import FabricPresentation
internal import FabricProtocol
internal import FabricRichText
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
    /// Whether the tabs carry their menu (Use in All Conversations, Manage Packs…), which writes account data: a
    /// guest's do not (`guest_access.md`).
    package let tabMenus: Bool

    /// Content from its parts.
    package init(shelf: StickerShelf, recents: [StickerChoice], encrypted: Bool, locale: Locale, loading: Bool = false, tabMenus: Bool = true) {
        self.shelf = shelf
        self.recents = recents
        self.encrypted = encrypted
        self.locale = locale
        self.loading = loading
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
    /// The picker's inset from the pane's edges.
    package static let inset: CGFloat = 16
    /// The gap between the button and the picker.
    package static let gap: CGFloat = 8

    /// The frame of a picker of `size` for a button at `anchor` in a pane at `pane` (window coordinates, y up); without
    /// a pane, centred on the button.
    package static func frame(size: CGSize, anchor: CGRect, pane: CGRect?) -> CGRect {
        var x = anchor.midX - size.width / 2
        if let pane {
            x = min(x, pane.maxX - inset - size.width)
            x = max(x, pane.minX + inset)
        }
        return CGRect(x: x, y: anchor.maxY + gap, width: size.width, height: size.height)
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
/// and a footer with the hovered or selected sticker's body and, in an encrypted conversation, the line saying pack
/// images are not encrypted, which opens to say more. A click on a sticker, or Return or Space on the selected one,
/// chooses it: the picker closes, then hands it on to be sent. Hovering, selecting, searching and switching tabs send
/// nothing, and a click that only brings Fabric forward chooses nothing (`StickerCell.acceptsFirstMouse`).
///
/// Off screen (`SurfacePresentation.offscreen`) nothing is ordered and the recorder notes each show and close.
///
/// ```swift
/// let picker = StickerPickerController(content: content, images: inlineImages, presentation: .onScreen)
/// picker.onChoose = { sticker in send(sticker) }
/// picker.show(from: plusButton)
/// ```
package final class StickerPickerController: NSViewController, NSTextFieldDelegate {
    /// Called with the sticker chosen; the picker closes first.
    package var onChoose: @MainActor (StickerChoice) -> Void = { _ in }
    /// Called once the picker closed.
    package var onClose: @MainActor () -> Void = {}
    /// Called with a pack and whether it is now used in all conversations (a tab's Use in All Conversations).
    package var onUseEverywhere: @MainActor (ImagePackID, Bool) -> Void = { _, _ in }
    /// Called by Manage Packs…, once the picker closed.
    package var onManagePacks: @MainActor () -> Void = {}
    /// The picker's view.
    package let pickerView: StickerPickerView
    /// Whether the card goes on screen.
    private let presentation: SurfacePresentation
    /// The click monitor that closes the card on a click outside it, while it shows on screen.
    private var outsideClicks: Any?
    /// What had the keyboard before the card took it, which gets it back when the card closes.
    private weak var previousResponder: NSResponder?
    /// The button and the pane the card was placed from, in window coordinates, so a change of its height keeps it there.
    private var placement: (anchor: CGRect, pane: CGRect?)?
    /// Whether the picker shows.
    package private(set) var isShown = false

    /// A picker of `content`, its images read from `images`, shown as `presentation` says.
    package init(content: StickerPickerContent, images: any InlineImageSource, presentation: SurfacePresentation) {
        self.presentation = presentation
        pickerView = StickerPickerView(content: content, images: images)
        super.init(nibName: nil, bundle: nil)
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

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The picker's view.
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
        placement = (anchor.convert(anchor.bounds, to: nil), pane.map { $0.convert($0.bounds, to: nil) })
        place(size: pickerView.preferredSize)
        switch presentation {
        case .onScreen:
            guard let window = FormKit.window(of: anchor), let content = window.contentView, let frame = placedFrame else {
                isShown = false
                onClose()
                return
            }
            pickerView.frame = content.convert(frame, from: nil)
            content.addSubview(pickerView, positioned: .above, relativeTo: nil)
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

    /// Places the card of `size` from the button and pane it was shown from (`StickerPickerPlacement`), moving it there
    /// when it shows in a window.
    private func place(size: CGSize) {
        guard let placement else {
            return
        }
        let frame = StickerPickerPlacement.frame(size: size, anchor: placement.anchor, pane: placement.pane)
        placedFrame = frame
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
        close()
        onChoose(sticker)
    }

    /// Closes the picker; nothing is chosen.
    package func close() {
        guard isShown else {
            return
        }
        isShown = false
        pickerView.releaseImages()
        switch presentation {
        case .onScreen:
            let window = FormKit.window(of: pickerView)
            pickerView.removeFromSuperview()
            if let outsideClicks {
                NSEvent.removeMonitor(outsideClicks)
            }
            outsideClicks = nil
            window?.makeFirstResponder(previousResponder)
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
        case ComposerPickerCommand.stickerUp.shortcut.id: return { grid.moveSelection(by: -StickerGridView.columns) }
        case ComposerPickerCommand.stickerDown.shortcut.id: return { grid.moveSelection(by: StickerGridView.columns) }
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
            if let sticker = pickerView.grid.selectedSticker ?? pickerView.grid.stickers.first {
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
package final class StickerPickerView: ComposerFlippedView {
    /// The picker's width.
    package static let width: CGFloat = 344
    /// The tallest the picker is with its footer closed.
    package static let maximumHeight: CGFloat = 420
    /// The tab strip's height.
    package static let stripHeight: CGFloat = 32
    /// A pack tab's avatar.
    package static let tabAvatar: CGFloat = 20
    /// The search band's height.
    package static let searchHeight: CGFloat = 40
    /// The pack header's height.
    package static let headerHeight: CGFloat = 44
    /// The header's avatar.
    package static let headerAvatar: CGFloat = 28
    /// The footer's height.
    package static let footerHeight: CGFloat = 32
    /// The encryption line's height.
    package static let encryptionLineHeight: CGFloat = 28
    /// The side inset.
    package static let inset: CGFloat = 12

    /// What the picker shows.
    package private(set) var content: StickerPickerContent
    /// The tabs: Recents, then one per pack.
    package private(set) var tabs: [StickerTabButton] = []
    /// The underline under the active tab.
    package let tabUnderline = EmojiTabUnderline()
    /// The hairline under the strip.
    private let stripRule = ComposerFillView(fill: .hairline, radius: 0)
    /// The search field's box.
    private let searchBox = ComposerFillView(fill: nil, radius: 6, edge: .pickerSearchEdge)
    /// The search field.
    package let search = AccessibleTextField(string: "")
    /// The header's avatar.
    package let headerAvatar = StickerImageView()
    /// The header's pack name.
    package let headerName = NSTextField(labelWithString: "")
    /// The header's room and counts.
    package let headerSource = NSTextField(labelWithString: "")
    /// The grid's scroll view.
    private let scroll = NSScrollView()
    /// The grid.
    package let grid: StickerGridView
    /// Shown in the grid's place when there is nothing to show.
    package let emptyTitle = NSTextField(labelWithString: "")
    /// Under the empty title.
    package let emptyDetail = NSTextField(wrappingLabelWithString: "")
    /// The footer's hairline.
    private let footerRule = ComposerFillView(fill: .hairline, radius: 0)
    /// The hovered or selected sticker's body.
    package let footerBody = NSTextField(labelWithString: "")
    /// The encryption line's hairline.
    private let encryptionRule = ComposerFillView(fill: .hairline, radius: 0)
    /// "Stickers aren't encrypted, so your server can see them.": a disclosure button, in an encrypted conversation only.
    package let encryptionLine = StickerDisclosureButton()
    /// What the encryption line opens.
    package let encryptionDetail = NSTextField(wrappingLabelWithString: L10n.stickerPickerUnencryptedDetail())
    /// The tab shown.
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
    /// The packs whose Use in All Conversations was chosen or cleared here, which the checkmark follows at once.
    private var usedEverywhere: [ImagePackID: Bool] = [:]
    /// The image source.
    private let images: any InlineImageSource
    /// The header avatar's subscription.
    private var headerToken: MediaInterestToken?

    /// A picker of `content`, reading its images from `images`.
    init(content: StickerPickerContent, images: any InlineImageSource) {
        self.content = content
        self.images = images
        grid = StickerGridView(images: images)
        activeTab = content.recents.isEmpty && !content.shelf.packs.isEmpty ? .pack(0) : .recents
        super.init(frame: CGRect(origin: .zero, size: CGSize(width: Self.width, height: Self.maximumHeight)))
        identifier = NSUserInterfaceItemIdentifier("fabric.sticker-picker")
        wantsLayer = true
        shadow = MenuCardLayout.shadow()
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L10n.stickerPickerLabel())
        build()
        show(activeTab)
        frame.size = preferredSize
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The card under the picker's parts: the reaction picker's `menuCardFill` with its radius, since it is drawn inside the
    /// window rather than in a popover's chrome.
    override package func draw(_ dirtyRect: NSRect) {
        FabricColor.color(.menuCardFill).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8).fill()
    }

    /// Whether any pack offers stickers here.
    private var hasPacks: Bool {
        !content.shelf.packs.isEmpty
    }

    /// The picker's size: 420 pt with the footer closed, taller by the opened text.
    package var preferredSize: CGSize {
        let opened = encryptionLine.isOpen ? detailHeight + 8 : 0
        let wrapped = content.encrypted ? lineHeight - Self.encryptionLineHeight : 0
        return CGSize(width: Self.width, height: Self.maximumHeight + opened + wrapped)
    }

    /// The encryption line's height at the picker's width: one line's, or taller as its words wrap.
    package var lineHeight: CGFloat {
        Self.encryptionLineHeight(of: L10n.stickerPickerUnencrypted(), width: Self.width)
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
        encryptionDetail.preferredMaxLayoutWidth = Self.width - 2 * Self.inset
        return ceil(encryptionDetail.intrinsicContentSize.height)
    }

    /// Shows `content` in place of the picker's: the tabs are made again, the tab shown stays when it is still there,
    /// and the first pack opens when the picker had none.
    func update(_ content: StickerPickerContent) {
        let hadPacks = hasPacks
        self.content = content
        tabs.forEach { $0.releaseImage(); $0.removeFromSuperview() }
        tabs = []
        buildTabs()
        let fallback: StickerTab = content.recents.isEmpty && hasPacks ? .pack(0) : .recents
        switch activeTab {
        case .pack(let index) where index < content.shelf.packs.count: show(activeTab)
        case .recents where hadPacks || !content.recents.isEmpty: show(.recents)
        case .pack, .recents: show(fallback)
        }
        linkKeyLoop()
    }

    /// The tabs: Recents, then one per pack.
    private func buildTabs() {
        let recents = StickerTabButton(symbol: .clock, label: L10n.stickerPickerRecents())
        recents.target = self
        recents.action = #selector(tabChosen(_:))
        recents.tag = -1
        tabs.append(recents)
        for (index, pack) in content.shelf.packs.enumerated() {
            let tab = StickerTabButton(pack: pack, label: content.name(of: pack), images: images)
            tab.target = self
            tab.action = #selector(tabChosen(_:))
            tab.tag = index
            tab.toolTip = content.name(of: pack)
            tabs.append(tab)
        }
        tabs.forEach(addSubview)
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

    /// The parts.
    private func build() {
        buildTabs()
        addSubview(stripRule)
        addSubview(tabUnderline)
        search.isBordered = false
        search.drawsBackground = false
        search.focusRingType = .none
        search.font = FabricFont.font(size: 13, weight: .regular, design: .standard)
        search.textColor = FabricColor.color(.composerText)
        search.placeholderAttributedString = NSAttributedString(
            string: L10n.stickerPickerSearch(),
            attributes: [.font: FabricFont.font(size: 13, weight: .regular, design: .standard), .foregroundColor: FabricColor.color(.composerPlaceholder)])
        search.setVoiceOverLabel(L10n.stickerPickerSearch())
        search.cell?.isScrollable = true
        searchBox.addSubview(search)
        addSubview(searchBox)
        headerName.font = FabricFont.font(size: 13, weight: .semibold, design: .standard)
        headerName.textColor = FabricColor.color(.bodyText)
        headerSource.font = FabricFont.font(size: 12, weight: .regular, design: .standard)
        headerSource.textColor = FabricColor.color(.metaText)
        for label in [headerName, headerSource, footerBody] {
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
        }
        headerAvatar.radius = 6
        headerAvatar.hideFromVoiceOver()
        [headerAvatar, headerName, headerSource].forEach(addSubview)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = grid
        addSubview(scroll)
        emptyTitle.font = FabricFont.font(size: 13, weight: .semibold, design: .standard)
        emptyTitle.textColor = FabricColor.color(.bodyText)
        emptyTitle.alignment = .center
        emptyDetail.font = FabricFont.font(size: 12, weight: .regular, design: .standard)
        emptyDetail.textColor = FabricColor.color(.metaText)
        emptyDetail.alignment = .center
        [emptyTitle, emptyDetail].forEach(addSubview)
        footerBody.font = FabricFont.font(size: 12, weight: .regular, design: .standard)
        footerBody.textColor = FabricColor.color(.metaText)
        addSubview(footerRule)
        addSubview(footerBody)
        if content.encrypted {
            encryptionLine.target = self
            encryptionLine.action = #selector(toggleEncryptionDetail(_:))
            addSubview(encryptionRule)
            addSubview(encryptionLine)
            encryptionDetail.font = FabricFont.font(size: 12, weight: .regular, design: .standard)
            encryptionDetail.textColor = FabricColor.color(.metaText)
            encryptionDetail.isHidden = true
            addSubview(encryptionDetail)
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
        KeyViewLinkIsland.link(search, to: grid)
        if content.encrypted {
            KeyViewLinkIsland.link(grid, to: encryptionLine)
            KeyViewLinkIsland.link(encryptionLine, to: tabs.first)
        } else {
            KeyViewLinkIsland.link(grid, to: tabs.first)
        }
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
    private func refresh(query: String = "") {
        if let headerToken {
            images.release(headerToken)
            self.headerToken = nil
        }
        headerAvatar.image = nil
        let stickers: [StickerChoice]
        let empty: (String, String)?
        if !query.isEmpty {
            let folded = query.lowercased()
            stickers = content.shelf.packs.flatMap { content.shelf.stickers(of: $0) }.filter {
                $0.label.lowercased().contains(folded) || $0.image.shortcode.lowercased().contains(folded)
            }
            headerName.stringValue = L10n.stickerPickerResults()
            headerSource.stringValue = ""
            empty = stickers.isEmpty ? (L10n.stickerPickerNoMatch(), "") : nil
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
        footerBody.stringValue = ""
        for tab in tabs {
            tab.isActive = query.isEmpty && (tab.tag == -1 ? activeTab == .recents : activeTab == .pack(tab.tag))
        }
        needsLayout = true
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

    /// Places the strip, the search, the header, the grid and the footer.
    override package func layout() {
        super.layout()
        let width = bounds.width
        var x = Self.inset
        for tab in tabs {
            tab.frame = CGRect(x: x, y: 0, width: 32, height: Self.stripHeight - 2)
            x += 32
        }
        stripRule.frame = CGRect(x: 0, y: Self.stripHeight - 1, width: width, height: 1)
        if let active = tabs.first(where: \.isActive) {
            tabUnderline.isHidden = false
            tabUnderline.frame = CGRect(x: active.frame.minX + 4, y: Self.stripHeight - 2, width: active.frame.width - 8, height: 2)
        } else {
            tabUnderline.isHidden = true
        }
        var y = Self.stripHeight + 6
        searchBox.frame = CGRect(x: Self.inset, y: y, width: width - 2 * Self.inset, height: Self.searchHeight - 12)
        search.frame = CGRect(x: 8, y: (searchBox.frame.height - 18) / 2, width: searchBox.frame.width - 16, height: 18)
        y = Self.stripHeight + Self.searchHeight
        let textX = headerAvatar.isHidden ? Self.inset : Self.inset + Self.headerAvatar + 8
        headerAvatar.frame = CGRect(x: Self.inset, y: y + (Self.headerHeight - Self.headerAvatar) / 2, width: Self.headerAvatar, height: Self.headerAvatar)
        if headerSource.stringValue.isEmpty {
            headerName.frame = CGRect(x: textX, y: y + 13, width: width - textX - Self.inset, height: 18)
        } else {
            headerName.frame = CGRect(x: textX, y: y + 5, width: width - textX - Self.inset, height: 17)
            headerSource.frame = CGRect(x: textX, y: y + 23, width: width - textX - Self.inset, height: 16)
        }
        headerSource.isHidden = headerSource.stringValue.isEmpty
        y += Self.headerHeight
        let encryption = content.encrypted ? lineHeight + (encryptionLine.isOpen ? detailHeight + 8 : 0) : 0
        let footerTop = bounds.height - Self.footerHeight - encryption
        scroll.frame = CGRect(x: Self.inset - 4, y: y, width: width - 2 * Self.inset + 8, height: max(footerTop - y, 2 * StickerGridView.cell))
        grid.layoutCells(width: scroll.contentSize.width)
        emptyTitle.frame = CGRect(x: Self.inset, y: y + 40, width: width - 2 * Self.inset, height: 18)
        emptyDetail.preferredMaxLayoutWidth = width - 4 * Self.inset
        emptyDetail.frame = CGRect(x: 2 * Self.inset, y: y + 62, width: width - 4 * Self.inset, height: 34)
        footerRule.frame = CGRect(x: 0, y: footerTop, width: width, height: 1)
        footerBody.frame = CGRect(x: Self.inset, y: footerTop + 8, width: width - 2 * Self.inset, height: 16)
        if content.encrypted {
            let lineTop = footerTop + Self.footerHeight
            encryptionRule.frame = CGRect(x: 0, y: lineTop, width: width, height: 1)
            encryptionLine.frame = CGRect(x: Self.inset, y: lineTop + 1, width: width - 2 * Self.inset, height: lineHeight - 1)
            encryptionDetail.frame = CGRect(x: Self.inset, y: lineTop + lineHeight, width: width - 2 * Self.inset, height: detailHeight)
        }
    }
}

/// The grid of stickers: four columns of 76 pt cells with 68 pt stickers, the hovered or selected one on a `rowHover`
/// square. It takes the keyboard: arrows move the selection, Return or Space chooses it, Escape closes the picker.
package final class StickerGridView: ComposerFlippedView {
    /// A cell's side.
    package static let cell: CGFloat = 76
    /// A sticker's side inside its cell.
    package static let sticker: CGFloat = 68
    /// The columns.
    package static let columns = 4

    /// The stickers shown.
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
    /// The image source.
    private let images: any InlineImageSource

    /// A grid reading its images from `images`.
    init(images: any InlineImageSource) {
        self.images = images
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The selected sticker.
    package var selectedSticker: StickerChoice? {
        selected.map { stickers[$0] }
    }

    /// Shows `stickers`, labelled `label` for VoiceOver (the pack's name); nothing is selected.
    func show(_ stickers: [StickerChoice], label: String) {
        cells.forEach { $0.release(); $0.removeFromSuperview() }
        self.stickers = stickers
        selected = nil
        setAccessibilityLabel(label)
        cells = stickers.enumerated().map { index, sticker in
            let cell = StickerCell(sticker: sticker, images: images)
            cell.tag = index
            cell.target = self
            cell.action = #selector(cellClicked(_:))
            cell.onHover = { [weak self] hovered in
                self?.onPreview(hovered ? sticker : self?.selectedSticker)
            }
            addSubview(cell)
            return cell
        }
        layoutCells(width: width)
    }

    /// The width the cells were last laid out in.
    private var width = CGFloat(StickerGridView.columns) * StickerGridView.cell

    /// Places the cells in rows of four.
    func layoutCells(width: CGFloat) {
        self.width = width
        let rows = (cells.count + Self.columns - 1) / Self.columns
        setFrameSize(CGSize(width: width, height: CGFloat(rows) * Self.cell))
        let gap = max((width - CGFloat(Self.columns) * Self.cell) / CGFloat(Self.columns + 1), 0)
        for (index, cell) in cells.enumerated() {
            let column = CGFloat(index % Self.columns), row = CGFloat(index / Self.columns)
            cell.frame = CGRect(x: gap + column * (Self.cell + gap), y: row * Self.cell, width: Self.cell, height: Self.cell)
        }
    }

    /// A cell was clicked: its sticker is chosen.
    @objc private func cellClicked(_ sender: NSButton) {
        guard stickers.indices.contains(sender.tag) else {
            return
        }
        onChoose(stickers[sender.tag])
    }

    /// Moves the selection by `offset` cells (0 selects the first when none is), keeping it inside the grid.
    package func moveSelection(by offset: Int) {
        guard !stickers.isEmpty else {
            return
        }
        let next = selected.map { min(max($0 + offset, 0), stickers.count - 1) } ?? 0
        selected = next
        for (index, cell) in cells.enumerated() {
            cell.isSelected = index == next
        }
        cells[next].scrollToVisible(cells[next].bounds)
        onPreview(stickers[next])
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
        case 125: moveSelection(by: Self.columns)
        case 126: moveSelection(by: -Self.columns)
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
    /// The sticker.
    package let sticker: StickerChoice
    /// Whether the keyboard selected it.
    package var isSelected = false {
        didSet { needsDisplay = true }
    }
    /// Called when the pointer comes over it (true) or leaves (false).
    var onHover: @MainActor (Bool) -> Void = { _ in }
    /// The drawn image.
    package let picture = StickerImageView()
    /// Whether the pointer is over it.
    private var hovered = false {
        didSet { needsDisplay = true }
    }
    /// The image source.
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
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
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

    /// The pointer came over the cell.
    override package func mouseEntered(with event: NSEvent) {
        hovered = true
        onHover(true)
    }

    /// The pointer left the cell.
    override package func mouseExited(with event: NSEvent) {
        hovered = false
        onHover(false)
    }

    /// The hovered or selected cell sits on the `rowHover` square.
    override package func draw(_ dirtyRect: NSRect) {
        guard hovered || isSelected else {
            return
        }
        FabricColor.color(.rowHover).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
    }
}

/// An image drawn to fit its bounds, its aspect kept: a sticker, a pack's avatar.
package final class StickerImageView: NSView {
    /// The image, nil while it loads.
    package var image: CGImage? {
        didSet { needsDisplay = true }
    }
    /// The corner radius.
    var radius: CGFloat = 0

    /// Drawn as AppKit draws.
    override package var isFlipped: Bool {
        true
    }

    /// Draws the image fitted and centred.
    override package func draw(_ dirtyRect: NSRect) {
        guard let image, let graphics = NSGraphicsContext.current, image.width > 0, image.height > 0 else {
            return
        }
        let context = graphics.cgContext
        let scale = min(bounds.width / CGFloat(image.width), bounds.height / CGFloat(image.height))
        let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        let rect = CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
        graphics.saveGraphicsState()
        if radius > 0 {
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).addClip()
        }
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height))
        graphics.restoreGraphicsState()
    }
}

/// One tab of the strip: the clock for Recents, or a pack's 20 pt avatar (its name's first letter while it has none),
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

    /// The tab of a symbol.
    init(symbol: SymbolName, label: String) {
        images = nil
        super.init(frame: .zero)
        configure(label: label)
        image = FabricSymbol.image(SymbolUse(symbol, 15))
        imagePosition = .imageOnly
        contentTintColor = FabricColor.color(.composerGlyph)
    }

    /// The tab of `pack`, named `label`, its avatar read from `images`.
    init(pack: ImagePack, label: String, images: any InlineImageSource) {
        self.images = images
        super.init(frame: .zero)
        configure(label: label)
        imagePosition = .noImage
        avatar.radius = 4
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
            title = label.first.map { String($0).uppercased() } ?? ""
            font = FabricFont.font(size: 13, weight: .semibold, design: .standard)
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
    static let font = FabricFont.font(size: 12, weight: .regular, design: .standard)
    /// The words' leading inset, after the shield.
    static let textLeading: CGFloat = 18

    /// Whether the text under it shows.
    package var isOpen = false {
        didSet { setVoiceOverValue(isOpen ? L10n.a11yDisclosureExpanded() : L10n.a11yDisclosureCollapsed()) }
    }

    /// The line.
    init() {
        super.init(frame: .zero)
        isBordered = false
        setButtonType(.momentaryChange)
        let words = L10n.stickerPickerUnencrypted()
        attributedTitle = NSAttributedString(
            string: words, attributes: [.font: Self.font, .foregroundColor: FabricColor.color(.metaText)])
        cell?.wraps = true
        cell?.lineBreakMode = .byWordWrapping
        image = FabricSymbol.image(SymbolUse(.shieldSlash, 11))
        imagePosition = .imageLeading
        alignment = .left
        contentTintColor = FabricColor.color(.metaText)
        setVoiceOverLabel(words)
        setVoiceOverRole(.disclosureTriangle)
        setVoiceOverHelp(L10n.stickerPickerUnencryptedHelp())
        setVoiceOverValue(L10n.a11yDisclosureCollapsed())
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }
}
