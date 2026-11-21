package import AppKit
internal import FabricComponents
package import FabricCore
internal import FabricStrings

/// One chip of the people token field (DESIGN.md 3.17.1): a person found by Matrix ID, or text that finds no one.
nonisolated package struct PersonToken: Sendable, Equatable {
    /// The person, nil for text that finds no one.
    package let user: UserId?
    /// The email address a chip invites by (DESIGN 3.17.4), nil for a person or unknown text.
    package let email: String?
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
    /// The person.
    package let user: UserId
    /// The display name, when known.
    package let name: String?
    /// Whether the user ID shows after the name.
    package let showsUserID: Bool
    /// The person's picture as the search found it, nil when it named none.
    package let photo: MxcUri?

    /// A suggestion of its parts.
    package init(user: UserId, name: String?, showsUserID: Bool, photo: MxcUri? = nil) {
        self.user = user
        self.name = name
        self.showsUserID = showsUserID
        self.photo = photo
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

    /// A token of `value`.
    package init(_ value: Int) {
        self.value = value
    }
}

/// A chip of the people token field, as Slack's (`channel-management/016`, measured at its 1.85x): 32 pt tall, radius 4,
/// `mentionOtherFill`, the person's 32 pt avatar flush at its leading edge, 8 pt, the name in 18 pt `bodyText`, 8 pt, a
/// 12 pt `xmark` in `bodyText` that removes the chip, 8 pt; a chip that finds no one has no fill, a 1 pt `controlEdge`,
/// no avatar, its text in `metaText` and the help "No one with this ID". A click elsewhere opens the chip's menu
/// (Co-creator, Copy User ID, Remove).
package final class PersonChipView: FormSurfaceView {
    /// The chip's person.
    package let token: PersonToken
    /// The chip's height, which its avatar's side matches.
    package static let height: CGFloat = 32
    /// Called on a click (the field opens the chip's menu).
    package var onClick: (() -> Void)?
    /// Called when the chip's `xmark` is pressed (the field removes the chip).
    package var onRemove: (() -> Void)?
    /// The chip's remove button.
    package let removeButton: NSButton
    /// The person's avatar; none on a chip of an address or of text that finds no one.
    package private(set) var avatar: AvatarView?

    /// A chip for `token`.
    package init(_ token: PersonToken) {
        self.token = token
        removeButton = NSButton(image: FabricSymbol.image(SymbolUse(.xmark, 12, .medium)) ?? NSImage(), target: nil, action: nil)
        super.init(fill: token.isUnknown ? nil : .mentionOtherFill, edge: token.isUnknown ? .controlEdge : nil, radius: 4)
        let ink: ColourRole = token.isUnknown ? .metaText : .bodyText
        let name = FormKit.label(token.title, font: FormKit.inputFont, ink: ink)
        removeButton.isBordered = false
        removeButton.contentTintColor = FabricColor.color(ink)
        removeButton.setVoiceOverLabel(FormsCopy.removeChip)
        removeButton.toolTip = FormsCopy.removeChip
        var views: [NSView] = []
        if let user = token.user {
            let avatar = AvatarView(side: Self.height, surface: .card)
            avatar.show(.defaultAvatar(userID: user))
            avatar.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([avatar.widthAnchor.constraint(equalToConstant: Self.height), avatar.heightAnchor.constraint(equalToConstant: Self.height)])
            views.append(avatar)
            self.avatar = avatar
        } else if token.email != nil {
            views.append(FormKit.symbol(.envelope, size: 12, weight: .regular, ink: ink))
        }
        views += [name, removeButton]
        let row = FormKit.row(views, spacing: 8)
        addSubview(row)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: token.user == nil ? 8 : 0),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        removeButton.target = self
        removeButton.action = #selector(removePressed)
        setAccessibilityElement(true)
        setAccessibilityRole(.popUpButton)
        setAccessibilityLabel(token.isCoCreator ? FormsCopy.coCreatorAccessibility(token.name) : token.name)
        if token.isUnknown {
            toolTip = FormsCopy.noOneWithThisID
            setAccessibilityHelp(FormsCopy.noOneWithThisID)
        }
    }

    /// Chips are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Shows the person's picture in place of the default avatar.
    package func showPhoto(_ image: CGImage) {
        avatar?.show(.photo(image))
    }

    /// A click opens the chip's menu.
    override package func mouseDown(with event: NSEvent) {
        onClick?()
    }

    /// The `xmark` removes the chip.
    @objc private func removePressed() {
        onRemove?()
    }

    /// VoiceOver's press opens the chip's menu.
    override package func accessibilityPerformPress() -> Bool {
        onClick?()
        return onClick != nil
    }
}

/// The people token field (DESIGN.md 3.17.1, used by New Message, New Group or Room, Add People and Add
/// Conversations): Fabric's own view, because `NSTokenField` cannot draw an avatar in a token. It lays the chips in
/// wrapping lines, 4 pt apart and 2 pt between lines, and ends with the field for the text being typed. Backspace at
/// the start of the typed text selects the last chip and a second Backspace removes it; ↑ and ↓ move the suggestion
/// highlight and Return or Tab adds the highlighted person.
package final class PeopleTokenField: NSView, NSTextFieldDelegate {
    /// The chips, in order.
    package private(set) var tokens: [PersonToken] = []
    /// The text being typed: a field that takes a value set through Accessibility as an edit, into the field editor
    /// while the field has the keyboard (step 3 gives it the keyboard), so the editor never writes its old text back over
    /// it (`AccessibleTextField`).
    package let input = AccessibleTextField(string: "")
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
    /// The chip views.
    package private(set) var chips: [PersonChipView] = []
    /// Whether the last chip is selected by a first Backspace.
    private var lastSelected = false
    /// The placeholder, shown while there are no chips.
    private let placeholder: String

    /// A field with `placeholder`.
    package init(placeholder: String) {
        self.placeholder = placeholder
        super.init(frame: CGRect(x: 0, y: 0, width: 400, height: PersonChipView.height))
        input.isBordered = false
        input.drawsBackground = false
        input.focusRingType = .none
        input.font = FormKit.inputFont
        input.textColor = FabricColor.color(.bodyText)
        input.cell?.isScrollable = true
        input.cell?.usesSingleLineMode = true
        input.delegate = self
        input.setVoiceOverLabel(placeholder)
        addSubview(input)
        applyPlaceholder()
    }

    /// Fields are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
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
        tokens.remove(at: index)
        rebuildChips()
        onTokensChange?(tokens)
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

    /// Rebuilds the chip views.
    private func rebuildChips() {
        chips.forEach { $0.removeFromSuperview() }
        releasePhotos()
        chips = tokens.map(PersonChipView.init)
        if let photos {
            let pixels = Int((PersonChipView.height * (FormKit.window(of: self)?.backingScaleFactor ?? 2)).rounded(.up))
            for (token, chip) in zip(tokens, chips) {
                guard let user = token.user else {
                    continue
                }
                photoTokens.append(photos.subscribe(user, known: token.photo, pixels: pixels) { [weak chip] image in chip?.showPhoto(image) })
            }
        }
        for (index, chip) in chips.enumerated() {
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

    /// The placeholder shows only while there are no chips.
    private func applyPlaceholder() {
        input.placeholderAttributedString = NSAttributedString(
            string: tokens.isEmpty ? placeholder : "", attributes: [.font: FormKit.inputFont, .foregroundColor: FabricColor.color(.placeholder)])
    }

    /// The frames of the chips and the input for `width`, and the height they take.
    private func arrangement(for width: CGFloat) -> (frames: [CGRect], input: CGRect, height: CGFloat) {
        let height = PersonChipView.height
        var x: CGFloat = 0
        var y: CGFloat = 0
        var frames: [CGRect] = []
        for chip in chips {
            let size = chip.fittingSize.width
            if x > 0, x + size > width {
                x = 0
                y += height + 2
            }
            frames.append(CGRect(x: x, y: y, width: min(size, width), height: height))
            x += size + 4
        }
        let typed = input.attributedStringValue.size().width
        let wanted = max(tokens.isEmpty ? width : 80, typed + 12)
        if x > 0, x + wanted > width {
            x = 0
            y += height + 2
        }
        let field = CGRect(x: x, y: y + (height - 20) / 2, width: max(width - x, 20), height: 20)
        return (frames, field, y + height)
    }

    /// The height of the chips' lines at the current width.
    override package var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: arrangement(for: max(bounds.width, 1)).height)
    }

    /// The number of chip lines at the current width.
    package var lineCount: Int {
        Int(((arrangement(for: max(bounds.width, 1)).height + 2) / (PersonChipView.height + 2)).rounded())
    }

    /// Lays the chips and the input out in wrapping lines.
    override package func layout() {
        super.layout()
        let placed = arrangement(for: bounds.width)
        for (chip, frame) in zip(chips, placed.frames) {
            chip.frame = frame
        }
        input.frame = placed.input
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
        onTextChange?(input.stringValue)
    }

    /// Editing began.
    package func controlTextDidBeginEditing(_ notification: Notification) {
        onEditing?(true)
    }

    /// Editing ended.
    package func controlTextDidEndEditing(_ notification: Notification) {
        onEditing?(false)
    }

    /// The keys of 3.17.7: ↑ and ↓ move the highlight, Return or Tab adds it, Backspace at the start selects then
    /// removes the last chip.
    package func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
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
            guard textView.selectedRange().location == 0, textView.selectedRange().length == 0, !tokens.isEmpty else {
                return false
            }
            if lastSelected {
                remove(at: tokens.count - 1)
            } else {
                lastSelected = true
                chips.last?.edge = .link
                chips.last?.edgeWidth = 2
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
package final class PeopleFieldBox: FormSurfaceView {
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
    package init(placeholder: String) {
        tokens = PeopleTokenField(placeholder: placeholder)
        super.init(fill: .cardBackground, edge: .controlEdge, radius: 8)
        reserveHaloRoom()
        tokens.translatesAutoresizingMaskIntoConstraints = false
        addSubview(tokens)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: FormTextBox.sheetHeight),
            tokens.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            tokens.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            tokens.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            tokens.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
        ])
        tokens.onEditing = { [weak self] editing in self?.showEditingLook(editing) }
    }

    /// Boxes are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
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

    /// The `link` edge in its halo while `drawsFocusLook`, the plain `controlEdge` otherwise.
    private func applyLook() {
        let focused = drawsFocusLook
        edge = focused ? .link : .controlEdge
        showsHalo = focused
    }
}

/// The suggestions panel under a people token field, as Slack's autocomplete (`channel-management/015`): attached to the
/// field's bottom edge and 12 pt wider than it at each side, an opaque card with a 4 pt radius, a 1 pt `hairline` and a
/// soft shadow, 12 pt above the first row and under the last; 32 pt rows as wide as the panel, square, a 20 pt avatar
/// at the field's text inset, the name in 15 pt Bold and, only where two share a name, the user ID in 13 pt
/// `metaText`; the highlighted row takes Slack's selection blue (`prefsNavSelected`) with `onPrimary` text, whatever
/// the system accent. While the server's user directory is read, a 28 pt row ends the list: Slack's 16 pt arc spinner
/// (`SlackSpinnerView`) and "Searching example.org…".
package final class PeopleSuggestionsView: FormSurfaceView {
    /// The suggestions shown.
    package private(set) var suggestions: [PersonSuggestion] = []
    /// The highlighted row.
    package private(set) var highlighted = 0
    /// The server whose directory is being read, nil when none is.
    package private(set) var searching: String?
    /// The searching row's spinner, while that row shows.
    package private(set) var searchSpinner: SlackSpinnerView?
    /// The line that ends the list instead of people: nobody matched, or the server's directory could not be read.
    package private(set) var notice: String?
    /// Called when a row is clicked or pressed.
    package var onChoose: ((PersonSuggestion) -> Void)?
    /// Where rows get pictures; none: every row shows the default avatar.
    package weak var photos: (any SuggestionPhotos)?
    /// The rows shown.
    package private(set) var rows: [NSView] = []
    /// The rows' picture subscriptions.
    private var photoTokens: [SuggestionPhotoToken] = []
    /// The rows' column.
    private let column = FormKit.column([], spacing: 0)
    /// The row height.
    package static let rowHeight = CompactListRowVariant.recipient.height
    /// How far the panel reaches past the field at each side.
    package static let overhang: CGFloat = 12
    /// The gap the form's column leaves between the field and the panel, which the panel spans to meet the field.
    package static let attachGap: CGFloat = 8
    /// The space above the first row and under the last.
    package static let verticalInset: CGFloat = 12
    /// The panel's radius.
    package static let radius: CGFloat = 4
    /// The width the notice line wraps at: New Message's 360 pt panel less the rows' insets.
    package static let noticeWidth: CGFloat = 360 - 2 * rowInset
    /// A row's leading inset: the overhang and the field's 12 pt text inset, so the avatar lines up with the typed text.
    package static var rowInset: CGFloat { overhang + 12 }

    /// An empty panel.
    package init() {
        super.init(fill: .cardBackground, edge: .hairline, radius: Self.radius)
        shadow = NSShadow()
        layer?.shadowOpacity = 1
        layer?.masksToBounds = false
        addSubview(column)
        /* The anchors follow the alignment rectangle, which the overhang and the gap inset from the frame: the rows
           span the frame's whole width and start the vertical inset under its top. */
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: -Self.overhang),
            column.trailingAnchor.constraint(equalTo: trailingAnchor, constant: Self.overhang),
            column.topAnchor.constraint(equalTo: topAnchor, constant: Self.verticalInset - Self.attachGap),
            column.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.verticalInset),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.list)
    }

    /// Panels are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Called when the panel opens or closes.
    package var onShownChange: ((Bool) -> Void)?

    /// Reports the panel opening or closing.
    override package var isHidden: Bool {
        didSet {
            if isHidden != oldValue {
                onShownChange?(!isHidden)
            }
        }
    }

    /// The panel lines up with the field's column, while its frame reaches up across the column's gap to the field's
    /// bottom edge and out past the field at both sides.
    override package var alignmentRectInsets: NSEdgeInsets {
        NSEdgeInsets(top: Self.attachGap, left: Self.overhang, bottom: 0, right: Self.overhang)
    }

    /// Shows `suggestions` with `highlighted` highlighted, the searching row for `searching` when given, and `notice`
    /// at the end when given.
    package func show(_ suggestions: [PersonSuggestion], highlighted: Int = 0, searching: String? = nil, notice: String? = nil) {
        self.suggestions = Array(suggestions.prefix(8))
        self.highlighted = min(max(highlighted, 0), max(self.suggestions.count - 1, 0))
        self.searching = searching
        self.notice = notice
        rebuild()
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
        guard !suggestions.isEmpty else {
            return false
        }
        highlighted = (highlighted + step + suggestions.count) % suggestions.count
        rebuild()
        return true
    }

    /// The highlighted suggestion.
    package var current: PersonSuggestion? {
        suggestions.indices.contains(highlighted) ? suggestions[highlighted] : nil
    }

    /// Paints the card shadow's soft layer (`cardShadow`, 2.6.6) with the surface; none under Increase Contrast.
    override package func updateLayer() {
        super.updateLayer()
        guard let soft = CardShadow.shadows(in: designAppearance).last else {
            layer?.shadowOpacity = 0
            return
        }
        layer?.shadowOpacity = 1
        layer?.shadowColor = soft.colour.color.cgColor
        layer?.shadowRadius = soft.blur / 2
        layer?.shadowOffset = CGSize(width: 0, height: -soft.offsetY / 2)
    }

    /// Rebuilds the rows.
    private func rebuild() {
        column.arrangedSubviews.forEach { $0.removeFromSuperview() }
        releasePhotos()
        rows = []
        for (index, suggestion) in suggestions.enumerated() {
            let row = SuggestionRowView(suggestion, isHighlighted: index == highlighted)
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
        searchSpinner = nil
        if let searching {
            // Slack's arc spinner while the server's user directory is asked, never the system's.
            let spinner = SlackSpinnerView(side: 16)
            spinner.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([spinner.widthAnchor.constraint(equalToConstant: 16), spinner.heightAnchor.constraint(equalToConstant: 16)])
            searchSpinner = spinner
            let row = FormKit.row([spinner, FormKit.label(FormsCopy.searchingServer(searching), font: FormKit.metaFont, ink: .metaText)], spacing: 8)
            row.edgeInsets = NSEdgeInsets(top: 0, left: Self.rowInset, bottom: 0, right: Self.rowInset)
            row.heightAnchor.constraint(equalToConstant: 28).isActive = true
            column.addArrangedSubview(row)
        }
        if let notice {
            let line = FormKit.label(notice, font: FormKit.metaFont, ink: .metaText, lines: 2)
            // A wrapping label needs the width it wraps at, or each layout pass changes its height and asks for another.
            line.preferredMaxLayoutWidth = Self.noticeWidth
            let row = FormKit.row([line], spacing: 0)
            row.edgeInsets = NSEdgeInsets(top: 6, left: Self.rowInset, bottom: 6, right: Self.rowInset)
            column.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }
    }
}

/// One 32 pt suggestion row: a button VoiceOver reads as the person's name and user ID, chosen by a click or an
/// Accessibility press.
package final class SuggestionRowView: NSView {
    /// The avatar's side.
    static let avatarSide = CompactListRowVariant.pictureSide
    /// Called on a click or a press.
    var onClick: (() -> Void)?
    /// The avatar.
    private let avatar = AvatarView(side: SuggestionRowView.avatarSide, surface: .card)
    /// The native click follows the usual release-inside rule.
    private let click = RowClickTarget()
    /// The component keeps the pressed face separate from its keyboard selection.
    private lazy var body = CompactListRowView(variant: .recipient, leading: avatar)
    /// Whether the current press is held inside the row.
    private(set) var showingPress = false {
        didSet { body.pressedFill = showingPress ? FabricColor.color(.suggestionPressed) : nil }
    }

    /// A row for `suggestion`, highlighted or not.
    init(_ suggestion: PersonSuggestion, isHighlighted: Bool) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        avatar.show(.defaultAvatar(userID: suggestion.user))
        body.title.stringValue = suggestion.name ?? suggestion.user.rawValue
        body.title.font = FabricFont.font(size: CompactListRowVariant.recipientTitleSize, weight: .bold, design: .standard)
        body.title.textColor = FabricColor.color(isHighlighted ? .onPrimary : .bodyText)
        body.detail.stringValue = suggestion.user.rawValue
        body.detail.font = FormKit.metaFont
        body.detail.textColor = FabricColor.color(isHighlighted ? .onPrimary : .metaText)
        body.detail.isHidden = !suggestion.showsUserID || suggestion.name == nil
        body.selection = isHighlighted ? FabricColor.color(.prefsNavSelected) : nil
        body.frame = bounds
        body.autoresizingMask = [.width, .height]
        addSubview(body)
        heightAnchor.constraint(equalToConstant: PeopleSuggestionsView.rowHeight).isActive = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(suggestion.spoken)
        setAccessibilitySelected(isHighlighted)
    }

    /// Rows are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Shows the person's picture in place of the default avatar.
    func showPhoto(_ image: CGImage) {
        avatar.show(.photo(image))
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
