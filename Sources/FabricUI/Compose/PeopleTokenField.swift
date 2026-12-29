package import AppKit
package import FabricComponents
package import FabricCore
internal import FabricPresentation
internal import FabricRuntime
internal import FabricStrings
internal import FabricTextLayout

/// One chip of the people token field (DESIGN.md 3.17.1): a person found by Matrix ID, or text that finds no one.
nonisolated package struct PersonToken: Sendable, Equatable {
    /// The person, nil for text that finds no one.
    package let user: UserId?
    /// The email address a chip invites by (DESIGN 3.17.4), nil for a person or unknown text.
    package let email: String?
    /// Keep the difference from the other search results even after the picker closes.
    var distinguishingAddress: String?
    var distinguishesPerson: Bool { distinguishingAddress != nil }

    var recipientTitle: ConversationTitle {
        let address = distinguishingAddress.flatMap { short in
            user.map { RoomListItem.AddressLabel(full: $0.rawValue, compact: short) }
        }
        return ConversationTitle(name: name, address: address)
    }
    /// What the chip reads: the display name, or the typed text.
    package let name: String
    /// Whether the person is ticked as a co-creator (3.17.2).
    package var isCoCreator: Bool
    /// The person's picture as the search found it, nil when it named none (the chip then reads the stored one).
    package let photo: MxcUri?

    /// A chip for `user` named `name`, pictured by `photo` when the search named one.
    package init(user: UserId, name: String?, isCoCreator: Bool = false, photo: MxcUri? = nil) {
        self.user = user
        email = nil
        self.name = name ?? user.rawValue
        self.isCoCreator = isCoCreator
        self.photo = photo
    }

    /// A chip for the email address `address`, which the identity server looks up or holds an invitation for.
    package init(email address: String) {
        user = nil
        email = address
        name = address
        isCoCreator = false
        photo = nil
    }

    /// A grey chip for `text`, which finds no one.
    package init(unknown text: String) {
        user = nil
        email = nil
        name = text
        isCoCreator = false
        photo = nil
    }

    /// What the chip reads, with "(Co-creator)" for a ticked person.
    package var title: String {
        isCoCreator ? FormsCopy.coCreatorChip(name) : name
    }

    /// Whether the chip found no one.
    package var isUnknown: Bool {
        user == nil && email == nil
    }
}

/// A suggestion under the token field: a person with the user ID shown only when two suggestions share a name (or
/// always, in New Message), and their picture when one is known.
nonisolated package struct PersonSuggestion: Sendable, Equatable {
    package let user: UserId
    /// The display name, when known.
    package let name: String?
    /// Whether the user ID shows after the name.
    package let showsUserID: Bool
    /// The person's picture as the search found it, nil when it named none.
    package let photo: MxcUri?

    package init(user: UserId, name: String?, showsUserID: Bool, photo: MxcUri? = nil) {
        self.user = user
        self.name = name
        self.showsUserID = showsUserID
        self.photo = photo
    }

    /// A suggestion projected from a display name in the local member index.
    package init(user: UserId, displayName: UserText?, showsUserID: Bool, photo: MxcUri?) {
        self.init(user: user, name: displayName?.revealForDisplay(), showsUserID: showsUserID, photo: photo)
    }

    /// Suggestions for `people` in order, the user ID shown for every person whose name another suggestion shares
    /// (3.17.1: "the user ID in 13 pt `metaText` only when two suggestions share a name").
    package static func list(_ people: [(UserId, String?)]) -> [PersonSuggestion] {
        list(people.map { ($0.0, $0.1, nil) }, showsEveryID: false)
    }

    /// Suggestions for `people` (each with the picture the search found) in order, every user ID shown when
    /// `showsEveryID`, otherwise those whose name another suggestion shares.
    package static func list(_ people: [(UserId, String?, MxcUri?)], showsEveryID: Bool) -> [PersonSuggestion] {
        var counts: [String: Int] = [:]
        for (_, name, _) in people {
            if let name {
                counts[name.lowercased(), default: 0] += 1
            }
        }
        return people.map { user, name, photo in
            PersonSuggestion(
                user: user, name: name, showsUserID: showsEveryID || name == nil || (counts[name?.lowercased() ?? ""] ?? 0) > 1, photo: photo)
        }
    }

    /// What VoiceOver reads: the name and the user ID, or the user ID alone.
    package var spoken: String {
        guard let name, name != user.rawValue else {
            return user.rawValue
        }
        return L10n.peopleSuggestionSpoken(name: UserText(name), userID: user.rawValue)
    }
}

/// Where suggestion rows get people's pictures: the picture a search named, or the one the account's stored member
/// events give the person (a shared room's), decoded for the row's size.
@MainActor
package protocol SuggestionPhotos: AnyObject {
    /// Subscribes to `user`'s picture, `known` when the search named one, decoded for `pixels` pixels; each image is
    /// delivered; the token releases it, nil when there is nothing to subscribe to.
    func subscribe(_ user: UserId, known: MxcUri?, pixels: Int, deliver: @escaping (CGImage) -> Void) -> SuggestionPhotoToken
    /// Releases the subscription of `token`.
    func release(_ token: SuggestionPhotoToken)
}

/// One subscription of `SuggestionPhotos`.
nonisolated package struct SuggestionPhotoToken: Sendable, Hashable {
    /// Its number.
    package let value: Int

    package init(_ value: Int) {
        self.value = value
    }
}

/// A chip of the people token field, as Slack's (`channel-management/016`, measured at its 1.85x): 32 pt tall, radius 4,
/// `mentionOtherFill`, the person's 32 pt avatar flush at its leading edge, 8 pt, the name in 18 pt `bodyText`, 8 pt, a
/// 12 pt `xmark` in `bodyText` that removes the chip, 8 pt; a chip that finds no one has no fill, a 1 pt `controlEdge`,
/// no avatar, its text in `metaText` and the help "No one with this ID". A click elsewhere opens the chip's menu
/// (Co-creator, Copy User ID, Remove).
package final class PersonChipView: RecipientTokenView {
    package let token: PersonToken
    private let label: ConversationTitle
    private(set) var preferredWidth: CGFloat = 0
    private var fixedWidth: CGFloat = 0
    /// The chip's height, which its avatar's side matches.
    package static let height = PeopleTokenLayout.height
    /// The person's avatar; none on an address or unmatched chip.
    package let avatar: AvatarView?
    /// The name's font in a header chip, bold as Slack's.
    private static let compactFont = FabricFont.font(size: FormKit.bodyFont.pointSize, weight: .bold, design: .standard, slant: .upright)

    /// Supplies the Matrix identity, palette and glyphs to the kit's recipient token.
    init(_ token: PersonToken, compact: Bool = false, distinguishBy identity: RoomListItem.AddressLabel? = nil) {
        self.token = token
        label = ConversationTitle(name: token.title, address: identity)
        let ink: ColourRole = token.isUnknown ? .destructive : .bodyText
        let leading: NSView?
        if let user = token.user {
            let side: CGFloat = compact ? PeopleTokenLayout.compactHeight - 2 * ComposerFieldMetrics.edge : Self.height
            let avatar = AvatarView(side: side, surface: .card)
            avatar.show(.defaultAvatar(userID: user))
            avatar.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([avatar.widthAnchor.constraint(equalToConstant: side), avatar.heightAnchor.constraint(equalToConstant: side)])
            self.avatar = avatar
            leading = avatar
        } else {
            avatar = nil
            let symbol = token.isUnknown ? SymbolName.exclamationmarkCircle : .envelope
            leading = FormKit.symbol(symbol, size: Self.glyphSize, weight: .regular, ink: ink)
            leading?.hideFromVoiceOver()
        }
        let spokenName = token.isCoCreator ? FormsCopy.coCreatorAccessibility(token.name) : token.name
        let spoken = identity.flatMap { _ in token.user.map { "\(spokenName), \($0.rawValue)" } } ?? spokenName
        super.init(
            title: label.visible, spokenName: spoken,
            help: token.isUnknown ? FormsCopy.noOneWithThisID : token.user?.rawValue, font: compact ? Self.compactFont : FormKit.inputFont, ink: FabricColor.color(ink),
            leading: leading, flushLeading: token.user != nil && !compact,
            removeImage: FabricSymbol.image(SymbolUse(.xmark, Self.glyphSize, .medium)), removeLabel: L10n.recipientRemove(name: UserText(spoken)),
            maximumTitleWidth: compact ? 260 : nil,
            height: compact ? PeopleTokenLayout.compactHeight : Self.height,
            // Slack's header chip sets its picture inside its edge and its Remove close to its trailing side.
            insets: compact ? (token.user == nil ? 8 : ComposerFieldMetrics.edge, 4) : nil
        ) {
            (token.isUnknown ? nil : FabricColor.color(.mentionOtherFill), token.isUnknown ? FabricColor.color(.destructive) : nil)
        }
        preferredWidth = fittingSize.width
        fixedWidth = preferredWidth - titleField.fittingSize.width
        titleField.hideFromVoiceOver()
        if token.name == token.user?.rawValue || token.email != nil { titleField.lineBreakMode = .byTruncatingMiddle }
    }

    /// Keep the original measure for wrapping. Reusing a shortened label's
    /// width would prevent the name from returning when the window grows.
    func fitTitle(to width: CGFloat) {
        guard let address = label.address, let font = titleField.font else { return }
        let available = width - fixedWidth - 4
        let fitted = label.fitted { text in
            (text as NSString).size(withAttributes: [.font: font]).width <= available
        } ?? address.compact
        if titleField.stringValue != fitted { titleField.stringValue = fitted }
    }

    /// Shows the person's picture in place of the default avatar.
    package func showPhoto(_ image: CGImage) {
        avatar?.show(.photo(image))
    }
}

/// The people token field (DESIGN.md 3.17.1, used by New Message, New Group or Room, Add People and Add
/// Conversations): Fabric's own view, because `NSTokenField` cannot draw an avatar in a token. It lays the chips in
/// wrapping lines, 4 pt apart and 2 pt between lines, and ends with the field for the text being typed. Backspace at
/// the start of the typed text selects the last chip and a second Backspace removes it; ↑ and ↓ move the suggestion
/// highlight and Return or Tab adds the highlighted person.
package final class PeopleTokenField: FlippedProgrammaticView, NSTextFieldDelegate {
    /// The chips, in order.
    package private(set) var tokens: [PersonToken] = []
    /// The text being typed: a field that takes a value set through Accessibility as an edit, into the field editor
    /// while the field has the keyboard (step 3 gives it the keyboard), so the editor never writes its old text back over
    /// it (`AccessibleTextField`). Its text and placeholder draw on the field editor's line (`PeopleTokenInput`).
    package let input = PeopleTokenInput(string: "")
    /// Called after the typed text changes.
    package var onTextChange: ((String) -> Void)?
    /// Called after a chip is added or removed.
    package var onTokensChange: (([PersonToken]) -> Void)?
    /// Called on ↑ (-1) and ↓ (+1) while suggestions show; answers whether it handled the key.
    package var onMoveHighlight: ((Int) -> Bool)?
    /// Called on Return or Tab; answers whether a suggestion was added (otherwise the key goes on).
    package var onChoose: (() -> Bool)?
    /// Called on Return when no suggestion was added.
    package var onReturn: (() -> Void)?
    /// Called on Escape; answers whether it was used (otherwise the key goes on).
    package var onEscape: (() -> Bool)?
    /// Called when editing begins or ends.
    package var onEditing: ((Bool) -> Void)?
    /// Called in each constraint pass of the field (where a picker applies its search's state).
    package var onUpdateConstraints: (() -> Void)?
    /// Whether a person chip's menu offers the checkable Co-creator (3.17.2: a room version with additional creators).
    package var offersCoCreator = false
    /// Where Copy User ID writes.
    package var pasteboard = NSPasteboard.general
    /// Where chips get people's pictures; none: every chip shows the default avatar.
    package weak var photos: (any SuggestionPhotos)?
    /// The chips' picture subscriptions.
    private var photoTokens: [SuggestionPhotoToken] = []
    package private(set) var chips: [PersonChipView] = []
    /// Whether the last chip is selected by a first Backspace.
    private var lastSelected = false {
        didSet {
            if lastSelected != oldValue { chips.last?.selectionInk = lastSelected ? FabricColor.color(.link) : nil }
        }
    }
    /// The placeholder before a recipient is chosen and the optional prompt after it.
    private let placeholder: String
    /// The prompt in the remaining input after a chip is chosen.
    private let additionalRecipientPrompt: String
    /// Uses the denser token and editor treatment in a window header.
    private let compact: Bool
    /// The height shared by the chip and the editor's line.
    private var rowHeight: CGFloat { compact ? PeopleTokenLayout.compactHeight : PeopleTokenLayout.height }

    package init(placeholder: String, compact: Bool = false, additionalRecipientPrompt: String = "") {
        self.placeholder = placeholder
        self.compact = compact
        self.additionalRecipientPrompt = additionalRecipientPrompt
        super.init(frame: CGRect(x: 0, y: 0, width: PeopleTokenLayout.initialWidth, height: compact ? PeopleTokenLayout.compactHeight : PeopleTokenLayout.height))
        input.isBordered = false
        input.drawsBackground = false
        input.focusRingType = .none
        input.font = compact ? FormKit.bodyFont : FormKit.inputFont
        input.textColor = FabricColor.color(.bodyText)
        input.cell?.isScrollable = true
        input.cell?.usesSingleLineMode = true
        input.delegate = self
        input.setVoiceOverLabel(placeholder)
        addSubview(input)
        applyPlaceholder()
    }

    /// Lets the picker apply its search's state first.
    override package func updateConstraints() {
        onUpdateConstraints?()
        super.updateConstraints()
    }

    /// Replaces the chips with `tokens`.
    package func setTokens(_ tokens: [PersonToken]) {
        self.tokens = tokens
        rebuildChips()
    }

    /// Adds a chip for `token` and clears the typed text.
    package func add(_ token: PersonToken) {
        add([token])
    }

    /// Adds a chip for each of `newTokens` in order, a person already chosen once (or text already a grey chip) only
    /// once, and clears the typed text.
    package func add(_ newTokens: [PersonToken]) {
        for token in newTokens where !tokens.contains(where: { $0.user == token.user && (token.user != nil || $0.name == token.name) }) {
            tokens.append(token)
        }
        input.stringValue = ""
        rebuildChips()
        onTokensChange?(tokens)
        onTextChange?("")
    }

    /// Removes the chip at `index`.
    package func remove(at index: Int) {
        guard tokens.indices.contains(index) else {
            return
        }
        // Replacing the draft can hand focus back to the editor. Keep a
        // person reviewing earlier names in place for the next removal.
        let reviewed = !visibleRect.intersects(input.frame) ? visibleRect : .zero
        tokens.remove(at: index)
        rebuildChips()
        onTokensChange?(tokens)
        if !reviewed.isEmpty { scrollToVisible(reviewed.intersection(bounds)) }
    }

    /// The typed text.
    package var text: String {
        get { input.stringValue }
        set {
            input.stringValue = newValue
            needsLayout = true
        }
    }

    /// The menu of the chip at `index` (3.17.1): Remove, Copy User ID for a person, and the checkable Co-creator where
    /// the version offers it.
    package func menu(forChipAt index: Int) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        guard tokens.indices.contains(index) else {
            return menu
        }
        let token = tokens[index]
        let remove = NSMenuItem(title: FormsCopy.removeChip, action: #selector(removeChosen(_:)), keyEquivalent: "")
        remove.target = self
        remove.tag = index
        menu.addItem(remove)
        guard token.user != nil else {
            return menu
        }
        let copy = NSMenuItem(title: FormsCopy.copyUserID, action: #selector(copyChosenID(_:)), keyEquivalent: "")
        copy.target = self
        copy.tag = index
        menu.addItem(copy)
        if offersCoCreator {
            menu.addItem(.separator())
            let coCreator = NSMenuItem(title: FormsCopy.coCreator, action: #selector(toggleCoCreator(_:)), keyEquivalent: "")
            coCreator.target = self
            coCreator.tag = index
            coCreator.state = token.isCoCreator ? .on : .off
            menu.addItem(coCreator)
        }
        return menu
    }

    /// Remove in a chip's menu.
    @objc private func removeChosen(_ sender: NSMenuItem) {
        remove(at: sender.tag)
    }

    /// Copy User ID in a chip's menu.
    @objc private func copyChosenID(_ sender: NSMenuItem) {
        guard tokens.indices.contains(sender.tag), let user = tokens[sender.tag].user else {
            return
        }
        pasteboard.clearContents()
        pasteboard.setString(user.rawValue, forType: .string)
    }

    /// Co-creator in a chip's menu ticks or unticks the person.
    @objc private func toggleCoCreator(_ sender: NSMenuItem) {
        guard tokens.indices.contains(sender.tag), tokens[sender.tag].user != nil else {
            return
        }
        tokens[sender.tag].isCoCreator.toggle()
        rebuildChips()
        onTokensChange?(tokens)
    }

    private func rebuildChips() {
        chips.forEach { $0.removeFromSuperview() }
        releasePhotos()
        let names = Dictionary(grouping: tokens.filter { $0.user != nil }, by: { DisplayNames.key($0.name) })
        var addresses: [UserId: String] = [:]
        for peers in names.values where peers.count > 1 {
            for user in peers.compactMap(\.user) { addresses[user] = user.rawValue }
        }
        let handles = RoomListItem.addressLabels(addresses)
        chips = tokens.map { token in
            guard let user = token.user, let peers = names[DisplayNames.key(token.name)], token.distinguishesPerson || peers.count > 1 else {
                return PersonChipView(token, compact: compact)
            }
            let serverDistinguishes = !token.distinguishesPerson && peers.filter { $0.user?.server == user.server }.count == 1
            let address = serverDistinguishes ? user.server.rawValue : user.rawValue
            let shorter = serverDistinguishes ? address : (handles[user]?.compact ?? token.distinguishingAddress)
            let identity = RoomListItem.AddressLabel(full: user.rawValue, text: address, compact: shorter)
            return PersonChipView(token, compact: compact, distinguishBy: identity)
        }
        if let photos {
            let scale = FormKit.window(of: self)?.backingScaleFactor ?? 2
            for (token, chip) in zip(tokens, chips) {
                guard let user = token.user, let avatar = chip.avatar else {
                    continue
                }
                let pixels = Int((avatar.side * scale).rounded(.up))
                photoTokens.append(photos.subscribe(user, known: token.photo, pixels: pixels) { [weak chip] image in chip?.showPhoto(image) })
            }
        }
        for (index, chip) in chips.enumerated() {
            // The field positions chips by hand. Give the autoresizing mask a real
            // height before an accessibility read can force the first layout.
            chip.setFrameSize(chip.fittingSize)
            chip.translatesAutoresizingMaskIntoConstraints = true
            chip.onClick = { [weak self, weak chip] in
                guard let self, let chip else {
                    return
                }
                self.menu(forChipAt: index).popUp(positioning: nil, at: CGPoint(x: 0, y: chip.bounds.height + 2), in: chip)
            }
            chip.onRemove = { [weak self] in self?.remove(at: index) }
            addSubview(chip)
        }
        lastSelected = false
        applyPlaceholder()
        needsLayout = true
        invalidateIntrinsicContentSize()
    }

    /// Lets go of the chips' pictures.
    package func releasePhotos() {
        for token in photoTokens {
            photos?.release(token)
        }
        photoTokens = []
    }

    /// The prompt follows the remaining input after the chips.
    private func applyPlaceholder() {
        input.placeholder = ComposerAccessoryText.plain(
            tokens.isEmpty ? placeholder : additionalRecipientPrompt, font: input.font ?? FormKit.inputFont, ink: FabricColor.color(.placeholder))
    }

    /// The frames of the chips and the input for `width`, and the height they take.
    private func arrangement(for width: CGFloat) -> (frames: [CGRect], input: CGRect, height: CGFloat) {
        let placement = PeopleTokenLayout.arrange(
            chipWidths: chips.map(\.preferredWidth), editorTextWidth: max(input.attributedStringValue.size().width, input.placeholder.size().width),
            editorHeight: editorHeight, in: width, rowHeight: rowHeight)
        return (placement.chips, placement.field, placement.height)
    }

    /// The input's native single-line height for its font, so typing, the caret and the placeholder share one line.
    private var editorHeight: CGFloat {
        let unbounded = CGRect(x: 0, y: 0, width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        return ceil(input.cell?.cellSize(forBounds: unbounded).height ?? rowHeight)
    }

    /// The height of the chips' lines at the current width.
    override package var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: arrangement(for: max(bounds.width, 1)).height)
    }

    /// Labels align to the first recipient line even when tokens wrap the editor to a later line.
    override package var firstBaselineOffsetFromTop: CGFloat {
        /// The editor's frame on the first line, before any chip.
        let frame = PeopleTokenLayout.arrange(chipWidths: [], editorTextWidth: 0, editorHeight: editorHeight, in: bounds.width, rowHeight: rowHeight).field
        return input.alignmentRect(forFrame: frame).minY + input.firstBaselineOffsetFromTop
    }

    /// The number of chip lines at the current width.
    package var lineCount: Int {
        PeopleTokenLayout.lines(for: arrangement(for: max(bounds.width, 1)).height, rowHeight: rowHeight)
    }

    /// Lays the chips and the input out in wrapping lines.
    override package func layout() {
        super.layout()
        let placed = arrangement(for: bounds.width)
        for (chip, frame) in zip(chips, placed.frames) {
            chip.fitTitle(to: frame.width)
            chip.frame = frame
        }
        let movedDown = placed.input.minY > input.frame.minY
        input.frame = placed.input
        if movedDown, enclosingScrollView != nil, input.currentEditor() != nil {
            // The native clip still has the old document height while chips
            // rewrap. Finish the reveal once the new frames are installed.
            DispatchQueue.main.async { [weak self] in
                guard let self, input.currentEditor() != nil else { return }
                revealInput()
            }
        }
    }

    /// Show the entire editing line, including the room around its caret.
    func revealInput() {
        guard enclosingScrollView != nil, !input.frame.isEmpty else { return }
        scrollToVisible(CGRect(x: 0, y: input.frame.midY - rowHeight / 2, width: bounds.width, height: rowHeight))
    }

    /// The width changed: the lines may wrap differently.
    override package func setFrameSize(_ newSize: NSSize) {
        let changed = abs(newSize.width - frame.width) > 0.5
        super.setFrameSize(newSize)
        if changed {
            invalidateIntrinsicContentSize()
        }
    }

    /// Reports the typed text.
    package func controlTextDidChange(_ notification: Notification) {
        lastSelected = false
        needsLayout = true
        input.needsDisplay = true
        revealInput()
        onTextChange?(input.stringValue)
    }

    /// Editing began.
    package func controlTextDidBeginEditing(_ notification: Notification) {
        onEditing?(true)
    }

    /// Editing ended.
    package func controlTextDidEndEditing(_ notification: Notification) {
        lastSelected = false
        onEditing?(false)
    }

    /// The keys of 3.17.7: ↑ and ↓ move the highlight, Return or Tab adds it, Backspace at the start selects then
    /// removes the last chip.
    package func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector != #selector(NSResponder.deleteBackward(_:)) { lastSelected = false }
        switch selector {
        case #selector(NSResponder.moveUp(_:)):
            return onMoveHighlight?(-1) ?? false
        case #selector(NSResponder.moveDown(_:)):
            return onMoveHighlight?(1) ?? false
        case #selector(NSResponder.insertNewline(_:)):
            if onChoose?() == true {
                return true
            }
            onReturn?()
            return onReturn != nil
        case #selector(NSResponder.insertTab(_:)):
            return onChoose?() ?? false
        case #selector(NSResponder.cancelOperation(_:)):
            return onEscape?() ?? false
        case #selector(NSResponder.deleteBackward(_:)):
            guard textView.selectedRange().location == 0, textView.selectedRange().length == 0, let last = chips.last else {
                lastSelected = false
                return false
            }
            if lastSelected && (enclosingScrollView == nil || visibleRect.contains(last.frame)) {
                remove(at: tokens.count - 1)
            } else {
                lastSelected = true
                revealInput()
            }
            return true
        default:
            return false
        }
    }
}

/// The people token field inside its bordered box (3.17.2 step 3, 3.17.3): radius 8, a 1 pt `controlEdge` and Slack's
/// focus look while editing (`SlackFocus`: a 1 pt `link` edge in a 4 pt halo), at least 44 pt tall (Slack's dialog
/// input) and growing a line at a time.
package final class PeopleFieldBox: RecipientFieldChrome {
    /// The field.
    package let tokens: PeopleTokenField
    /// Whether the field is being edited.
    package private(set) var isEditing = false
    /// Whether the suggestions panel is open under the box: Slack's field keeps its plain grey edge, with no halo, under
    /// its autocomplete (`channel-management/015`).
    package var suggestionsShown = false {
        didSet {
            if suggestionsShown != oldValue {
                applyLook()
            }
        }
    }

    /// A box around a field with `placeholder`.
    package init(placeholder: String, additionalRecipientPrompt: String = "") {
        tokens = PeopleTokenField(placeholder: placeholder, additionalRecipientPrompt: additionalRecipientPrompt)
        let viewport = RecipientFieldChrome.viewport(for: tokens)
        let threeLines = 3 * PeopleTokenLayout.height + 2 * PeopleTokenLayout.lineGap
        viewport.heightAnchor.constraint(lessThanOrEqualToConstant: threeLines).isActive = true
        super.init(
            input: viewport, minimumHeight: FormTextBox.sheetHeight,
            palette: { focused in (FabricColor.color(.cardBackground), FabricColor.color(focused ? .link : .controlEdge)) },
            haloInk: { FabricColor.color(.link).withAlphaComponent(SlackFocus.haloOpacity) })
        tokens.input.keyboardChanged = { [weak self] focused in self?.showEditingLook(focused) }
        tokens.input.onFocus = { [weak tokens] in tokens?.revealInput() }
    }

    /// Draws the box as being edited (the `link` edge in its halo) while no suggestions show under it.
    package func showEditingLook(_ editing: Bool) {
        isEditing = editing
        applyLook()
    }

    /// Whether the box draws Slack's focus look: being edited, with no suggestions panel open under it.
    package var drawsFocusLook: Bool {
        isEditing && !suggestionsShown
    }

    /// The current edge role, including the panel-open override.
    package var edge: ColourRole { drawsFocusLook ? .link : .controlEdge }

    /// The `link` edge in its halo while `drawsFocusLook`, the plain `controlEdge` otherwise.
    private func applyLook() {
        showsHalo = drawsFocusLook
    }
}

/// The suggestions panel under a people token field, as Slack's autocomplete (`channel-management/015`): attached to the
/// field's bottom edge and 12 pt wider than it at each side, an opaque card with a 4 pt radius, a 1 pt `hairline` and a
/// soft shadow, 12 pt above the first row and under the last; 32 pt rows as wide as the panel, square, a 20 pt avatar
/// at the field's text inset, the name in 14 pt Bold and, only where two share a name, the user ID in 13 pt
/// `metaText`; the highlighted row takes Slack's selection blue (`prefsNavSelected`) with `onPrimary` text, whatever
/// the system accent. While the server's user directory is read, a 28 pt row ends the list: Slack's 16 pt arc spinner
/// (`SlackSpinnerView`) and "Searching example.org…".
package final class PeopleSuggestionsView: RecipientSuggestionsSurface {
    package private(set) var suggestions: [PersonSuggestion] = []
    /// Conversation rows are available in New Message only, and only before adding a person.
    private var rooms: [ForwardRecipient] = []
    var onRoom: ((RoomId) -> Void)?
    private let newMessage: Bool
    private let hover = HoverTracker<Int>()
    private let cursor = PointerCursor()
    package private(set) var highlighted = 0
    /// The default follows the first match. A deliberate choice follows the person.
    var userNavigated = false
    /// The server whose directory is being read, nil when none is.
    package private(set) var searching: String?
    /// The searching row's spinner, while that row shows.
    package private(set) var searchSpinner: SlackSpinnerView?
    /// Runs only while a failed directory lookup can be repeated.
    private var retry: (() -> Void)?
    /// The line that ends the list when no one matches or the directory cannot be read.
    package private(set) var notice: String?
    /// Called when a row is clicked or pressed.
    package var onChoose: ((PersonSuggestion) -> Void)?
    /// Where rows get pictures; none: every row shows the default avatar.
    package weak var photos: (any SuggestionPhotos)?
    package private(set) var rows: [NSView] = []
    /// The rows' picture subscriptions.
    private var photoTokens: [SuggestionPhotoToken] = []
    package static let rowHeight = CompactListRowVariant.recipient.height
    /// Notices wrap at the same measure as the results in this host.
    package var noticeWrapWidth = RecipientSuggestionsSurface.noticeWidth

    /// An empty panel using the card's roles and current shadow.
    package init(newMessage: Bool = false) {
        self.newMessage = newMessage
        super.init(scrolls: true, palette: { (FabricColor.color(.cardBackground), FabricColor.color(.hairline)) }) { appearance in
            CardShadow.shadows(in: DesignAppearance(appearance)).last.map { ($0.colour.color, $0.blur, $0.offsetY) }
        }
        hover.element = { [weak self] point in
            guard let self, !isHiddenOrHasHiddenAncestor else { return nil }
            return rows.firstIndex { $0.bounds.intersection($0.visibleRect).contains($0.convert(point, from: nil)) }
        }
        hover.changed = { [weak self] _, row in
            if row == nil { self?.cursor.leave() } else { self?.cursor.follow(.pointingHand) }
        }
        // Stationary pointers must not undo an arrow key or choose a result as the directory fills.
        hover.pointerMoved = { [weak self] row in
            if let row {
                self?.userNavigated = true
                self?.highlight(row)
            }
        }
    }

    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        hover.install(on: self)
    }

    /// Called when the panel opens or closes.
    package var onShownChange: ((Bool) -> Void)?
    /// A host laying out the panel by hand can measure the revised results.
    package var onContentChange: (() -> Void)?

    /// Reports the panel opening or closing.
    override package var isHidden: Bool {
        didSet {
            if isHidden != oldValue {
                if isHidden {
                    hover.forget()
                    cursor.leave()
                }
                onShownChange?(!isHidden)
                onContentChange?()
            }
        }
    }

    /// Shows `suggestions` with `highlighted` highlighted, the searching row for `searching` when given, and `notice`
    /// at the end when given.
    package func show(
        _ suggestions: [PersonSuggestion], rooms: [ForwardRecipient] = [], selected: [PersonToken] = [], highlighted: Int = 0, searching: String? = nil,
        notice: String? = nil, retry: (() -> Void)? = nil
    ) {
        let people = Array(suggestions.prefix(8))
        let rooms = Array(rooms.prefix(8 - people.count))
        let line = notice ?? (suggestions.count > 8 ? L10n.peopleSearchFirstEight() : nil)
        let index = min(max(highlighted, 0), max(people.count + rooms.count - 1, 0))
        if people == self.suggestions, rooms == self.rooms, searching == self.searching, line == self.notice,
            (retry == nil) == (self.retry == nil), !isHidden {
            self.retry = retry
            highlight(index)
            return
        }
        self.suggestions = people
        self.rooms = rooms
        self.highlighted = index
        self.searching = searching
        self.notice = line
        self.retry = retry
        rebuild(among: selected)
    }

    /// Lets go of the rows' pictures.
    package func releasePhotos() {
        for token in photoTokens {
            photos?.release(token)
        }
        photoTokens = []
    }

    /// Moves the highlight by `step`; answers whether there was a row to move to.
    package func moveHighlight(_ step: Int) -> Bool {
        guard !rows.isEmpty else { return false }
        userNavigated = true
        highlight((highlighted + step % rows.count + rows.count) % rows.count)
        revealChoice()
        return true
    }

    override package func layout() {
        let scroll = column.enclosingScrollView
        let height = scroll?.bounds.height
        if !newMessage, let form = enclosingScrollView as? AppKitFormViewport, let document = form.documentView {
            let start = convert(bounds, to: document).minY
            _ = fit(in: form.contentSize.height - start - Self.attachGap, rowHeight: Self.rowHeight)
        }
        super.layout()
        // A shorter viewport can hide the row Return will choose. Leave a manual
        // scroll alone as long as the viewport itself hasn't shrunk.
        if let scroll, let height, scroll.bounds.height < height { revealChoice() }
    }

    private func revealChoice() {
        guard rows.indices.contains(highlighted) else { return }
        let row = rows[highlighted]
        row.scrollToVisible(row.bounds)
    }

    private func highlight(_ next: Int) {
        guard rows.indices.contains(next), next != highlighted else { return }
        (rows[highlighted] as? SuggestionRowView)?.setHighlighted(false)
        highlighted = next
        (rows[next] as? SuggestionRowView)?.setHighlighted(true)
    }

    var currentRoom: RoomId? {
        let index = highlighted - suggestions.count
        return rooms.indices.contains(index) ? rooms[index].room : nil
    }

    /// The highlighted suggestion.
    package var current: PersonSuggestion? {
        suggestions.indices.contains(highlighted) ? suggestions[highlighted] : nil
    }

    private func rebuild(among selected: [PersonToken]) {
        // Reopening recents resets the selection to the first choice. The clip view can
        // still be scrolled to the last recipient from before the editor took focus.
        if highlighted == 0 {
            column.enclosingScrollView?.contentView.scroll(to: .zero)
        }
        column.arrangedSubviews.forEach { $0.removeFromSuperview() }
        releasePhotos()
        rows = []
        var handles: [UserId: String] = [:]
        let chosen = Set(selected.map { DisplayNames.key($0.name) })
        for token in selected {
            if let user = token.user { handles[user] = user.rawValue }
        }
        for person in suggestions {
            guard let name = person.name, person.showsUserID || chosen.contains(DisplayNames.key(name)) else { continue }
            handles[person.user] = person.user.rawValue
        }
        let labels = RoomListItem.addressLabels(handles)
        for (index, suggestion) in suggestions.enumerated() {
            let row = SuggestionRowView(suggestion, detail: labels[suggestion.user], isHighlighted: index == highlighted, newMessage: newMessage)
            row.onClick = { [weak self, weak row] in
                guard let self, let row, rows.contains(where: { $0 === row }) else { return }
                onChoose?(suggestion)
            }
            if let photos {
                let pixels = Int((SuggestionRowView.avatarSide * (FormKit.window(of: self)?.backingScaleFactor ?? 2)).rounded(.up))
                photoTokens.append(photos.subscribe(suggestion.user, known: suggestion.photo, pixels: pixels) { [weak row] image in row?.showPhoto(image) })
            }
            column.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
            rows.append(row)
        }
        for room in rooms {
            let row = SuggestionRowView(room: room, isHighlighted: rows.count == highlighted)
            row.onClick = { [weak self, weak row] in
                guard let self, let row, rows.contains(where: { $0 === row }) else { return }
                onRoom?(room.room)
            }
            column.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
            rows.append(row)
        }
        searchSpinner = nil
        if let searching {
            // Slack's arc spinner while the server's user directory is asked, never the system's.
            let side = Self.progressSide
            let spinner = SlackSpinnerView(side: side)
            spinner.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([spinner.widthAnchor.constraint(equalToConstant: side), spinner.heightAnchor.constraint(equalToConstant: side)])
            searchSpinner = spinner
            let caption = FormKit.label(FormsCopy.searchingServer(searching), font: FormKit.metaFont, ink: .metaText)
            appendStatus([spinner, caption], loading: true)
        }
        if let notice {
            let line = FormKit.label(notice, font: FormKit.metaFont, ink: .metaText, lines: 2)
            // A wrapping label needs the width it wraps at, or each layout pass changes its height and asks for another.
            line.preferredMaxLayoutWidth = noticeWrapWidth
            var parts: [NSView] = [line]
            if retry != nil {
                let button = ContentLinkButton(title: L10n.designTryAgain(), font: FormKit.metaFont)
                button.target = self
                button.action = #selector(retryPressed(_:))
                parts.append(button)
            }
            appendStatus(parts, loading: false)
        }
        onContentChange?()
    }

    /// Repeats the available directory request, preserving the native recipient field.
    @objc private func retryPressed(_ sender: NSButton) {
        retry?()
    }
}

/// One 32 pt suggestion row: a button VoiceOver reads as the person's name and user ID, chosen by a click or an
/// Accessibility press.
package final class SuggestionRowView: ProgrammaticView {
    static let avatarSide = CompactListRowVariant.pictureSide
    /// Called on a click or a press.
    var onClick: (() -> Void)?
    private let avatar: AvatarView?
    private let keycap: EnterKeycapView?
    /// The native click follows the usual release-inside rule.
    private let click = RowClickTarget()
    /// The component keeps the pressed face separate from its keyboard selection.
    private let body: CompactListRowView
    private let detail: RoomListItem.AddressLabel?
    private let expandedWidth: CGFloat
    /// Whether the current press is held inside the row.
    private(set) var showingPress = false {
        didSet { body.pressedFill = showingPress ? FabricColor.color(.suggestionPressed) : nil }
    }

    /// A row for `suggestion`, highlighted or not.
    convenience init(_ suggestion: PersonSuggestion, detail: RoomListItem.AddressLabel?, isHighlighted: Bool, newMessage: Bool = false) {
        let avatar = AvatarView(side: Self.avatarSide, surface: .card)
        avatar.show(.defaultAvatar(userID: suggestion.user))
        self.init(
            name: suggestion.name ?? suggestion.user.rawValue, detail: detail, spoken: suggestion.spoken,
            leading: avatar, isHighlighted: isHighlighted, newMessage: newMessage)
    }

    convenience init(room: ForwardRecipient, isHighlighted: Bool) {
        let face = ForwardRecipientRow.face(of: room, side: Self.avatarSide, glyph: 18, avatars: nil)
        face.translatesAutoresizingMaskIntoConstraints = true
        let spoken = AppKitPromptChoice(title: room.name, identity: room.identity?.full).menuTitle
        self.init(name: room.name, detail: room.identity, spoken: spoken, leading: face, isHighlighted: isHighlighted, newMessage: true)
    }

    private init(name: String, detail: RoomListItem.AddressLabel?, spoken: String, leading: NSView, isHighlighted: Bool, newMessage: Bool) {
        avatar = leading as? AvatarView
        body = CompactListRowView(variant: .recipient, leading: leading)
        keycap = newMessage ? EnterKeycapView(
            title: L10n.composerSuggestionKeycap(), font: FabricFont.font(size: EnterKeycapView.standardSize, weight: .regular, design: .standard)) : nil
        self.detail = detail
        body.title.stringValue = name
        body.title.font = FabricFont.font(size: CompactListRowVariant.recipientTitleSize, weight: .bold, design: .standard)
        body.detail.stringValue = detail?.text ?? ""
        body.detail.font = FormKit.metaFont
        body.detail.isHidden = detail == nil
        expandedWidth = body.recipientFittingWidth
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        if detail != nil { toolTip = spoken }
        body.frame = bounds
        body.autoresizingMask = [.width, .height]
        addSubview(body)
        if let keycap {
            keycap.colours = (FabricColor.color(.threadsField), FabricColor.color(.bodyText), nil)
            addSubview(keycap)
        }
        heightAnchor.constraint(equalToConstant: PeopleSuggestionsView.rowHeight).isActive = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(spoken)
        setHighlighted(isHighlighted)
    }

    /// A keyboard move repaints the two affected rows while preserving their picture subscriptions.
    func setHighlighted(_ highlighted: Bool) {
        let primary = keycap == nil && highlighted
        body.title.textColor = FabricColor.color(primary ? .onPrimary : .nameText)
        body.detail.textColor = FabricColor.color(primary ? .onPrimary : .metaText)
        body.selection = highlighted ? FabricColor.color(keycap == nil ? .prefsNavSelected : .cardHighlight) : nil
        setAccessibilitySelected(highlighted)
        needsLayout = true
    }

    override package func layout() {
        super.layout()
        if let detail, detail.text != detail.compact {
            let text = bounds.width < expandedWidth ? detail.compact : detail.text
            if body.detail.stringValue != text {
                body.detail.stringValue = text
                body.needsLayout = true
            }
        }
        guard let keycap else { return }
        keycap.isHidden = body.selection == nil || bounds.width < fittingWidth + keycap.width + 40
        guard !keycap.isHidden else { return }
        let x = userInterfaceLayoutDirection == .rightToLeft ? 24 : bounds.width - keycap.width - 24
        keycap.frame = NSRect(x: x, y: ((bounds.height - keycap.height) / 2).rounded(), width: keycap.width, height: keycap.height)
    }

    override package func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    /// Shows the person's picture in place of the default avatar.
    func showPhoto(_ image: CGImage) {
        avatar?.show(.photo(image))
    }

    /// The width the row needs to show the name and the user ID whole.
    var fittingWidth: CGFloat {
        body.recipientFittingWidth
    }

    /// Keeps a pressed row reachable until the pointer releases or leaves it.
    override package func mouseDown(with event: NSEvent) {
        click.press(event, in: self)
        showingPress = click.pressed
    }

    /// A dragged pointer drops the held treatment if it leaves this row.
    override package func mouseDragged(with event: NSEvent) {
        showingPress = click.pressed && bounds.contains(convert(event.locationInWindow, from: nil))
    }

    /// Chooses the result on release on the same row.
    override package func mouseUp(with event: NSEvent) {
        showingPress = false
        click.release(event, in: self) { onClick?() }
    }

    /// An Accessibility press (VoiceOver, Voice Control, Switch Control) chooses the row as a click does.
    override package func accessibilityPerformPress() -> Bool {
        onClick?()
        return onClick != nil
    }
}

/// The To field's input: its prompt and resting text drawn on the field editor's line by the kit's cell
/// (`EditorLineFieldCell`), so the 18 pt prompt never hangs above the caret, the typed text or the To label (A114).
package final class PeopleTokenInput: AccessibleTextField {
    var onFocus: (() -> Void)?

    override package func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { onFocus?() }
        return became
    }

    /// The prompt shown while the field holds nothing, also while it has the keyboard.
    package var placeholder: NSAttributedString {
        get { (cell as? EditorLineFieldCell)?.prompt ?? EditorLineFieldCell.noPrompt }
        set {
            (cell as? EditorLineFieldCell)?.prompt = newValue
            needsDisplay = true
        }
    }

    /// The cell that draws on the field editor's line.
    override package class var cellClass: AnyClass? {
        get { EditorLineFieldCell.self }
        set {}
    }

    /// VoiceOver and other assistive clients still read the prompt the field shows.
    override package func accessibilityPlaceholderValue() -> String? {
        placeholder.length > 0 ? placeholder.string : nil
    }
}
