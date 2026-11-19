package import AppKit
package import FabricCore
internal import FabricStrings

/// What a delete confirmation shows of the message it deletes: Slack's bordered preview card (`message-actions/036`).
nonisolated package struct MessagePreview: Sendable, Equatable {
    /// The sender's name as the row shows it.
    package let sender: String
    /// The sender's user ID, which picks their default avatar.
    package let senderID: String
    /// The time the row shows.
    package let time: String
    /// The message's text as one line of the row would read it.
    package let text: String

    /// A preview from its parts.
    package init(sender: String, senderID: String, time: String, text: String) {
        self.sender = sender
        self.senderID = senderID
        self.time = time
        self.text = text
    }
}

/// Slack's "Delete message" modal (DESIGN.md C68, `states/046`, `message-actions/036`, `038`), drawn in the window over
/// a `modalScrim` as Slack draws it, not a system alert: a 520 pt `menuCardFill` card with 8 pt corners; "Delete
/// message" in Lato Black 22 with Slack's ✕ at the trailing edge; "Are you sure you want to delete this message? This
/// cannot be undone." in Lato 15; the message's bordered preview (its sender's avatar, name in Lato Bold 15, time, and
/// text); then Cancel, outlined, and Delete, Slack's red `destructiveButton` with white Lato Bold 15, 36 pt tall, at
/// the trailing edge. Return deletes, as Slack's focused Delete does; Escape, ✕, Cancel and a click on the scrim cancel.
/// The modal holds the keyboard while it shows, as a sheet would: Delete has it first, Tab and Shift-Tab move it between
/// ✕, Cancel and Delete and never to the window behind, Return and Space press the button that has it, and no other key
/// reaches the window behind (menu shortcuts still do). Closing gives the keyboard back to the view that had it.
///
/// VoiceOver reads the card as the dialog "Delete message", then its question and the message it is about (sender,
/// time and text), then ✕, Cancel and Delete. While the modal shows over the main window's field, the field lists only
/// the dim layer and its card to assistive applications (`FieldView.accessibilityChildren()`), so VoiceOver cannot
/// wander into the conversation behind it and press something there; once the scrim leaves, the field lists its own
/// children again.
///
/// ```swift
/// DeleteMessageModal.show(preview, in: window) { confirmed in if confirmed { redact() } }
/// ```
@MainActor
package final class DeleteMessageModal {
    /// The modal showing in each window.
    private static var shown: [ObjectIdentifier: DeleteMessageModal] = [:]

    /// The dimmed window behind the card.
    package let scrim: ModalScrimView
    /// The card.
    package let card: DeleteMessageCardView
    /// The window it shows in.
    private weak var window: NSWindow?
    /// The keyboard monitor.
    private var monitor: Any?
    /// Hears the answer, once.
    private var answer: ((Bool) -> Void)?
    /// The responder that had the keyboard before the modal took it, given back when it closes.
    private weak var previousResponder: NSResponder?

    /// A modal of `preview` in `window`.
    private init(preview: MessagePreview, window: NSWindow, answer: @escaping (Bool) -> Void) {
        scrim = ModalScrimView()
        card = DeleteMessageCardView(preview: preview)
        self.window = window
        self.answer = answer
    }

    /// The modal showing in `window`, if one shows.
    package static func showing(in window: NSWindow?) -> DeleteMessageModal? {
        window.flatMap { shown[ObjectIdentifier($0)] }
    }

    /// Shows the modal for `preview` centred over `window`'s content; `answer` hears true for Delete. Nil without a
    /// content view.
    @discardableResult
    package static func show(_ preview: MessagePreview, in window: NSWindow, answer: @escaping (Bool) -> Void) -> DeleteMessageModal? {
        guard let content = window.contentView else {
            return nil
        }
        showing(in: window)?.close(confirmed: false)
        let modal = DeleteMessageModal(preview: preview, window: window, answer: answer)
        modal.scrim.frame = content.bounds
        modal.scrim.autoresizingMask = [.width, .height]
        content.addSubview(modal.scrim, positioned: .above, relativeTo: nil)
        modal.isShown = true
        let size = modal.card.fittingSize
        modal.card.frame = NSRect(x: (content.bounds.width - size.width) / 2, y: (content.bounds.height - size.height) / 2, width: size.width, height: size.height)
        modal.card.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin]
        modal.scrim.addSubview(modal.card)
        modal.card.onAnswer = { [weak modal] confirmed in modal?.close(confirmed: confirmed) }
        modal.scrim.onClick = { [weak modal] in modal?.close(confirmed: false) }
        modal.monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak modal] event in
            guard let modal, event.windowNumber == window.windowNumber else {
                return event
            }
            return modal.card.key(event) ? nil : event
        }
        shown[ObjectIdentifier(window)] = modal
        modal.previousResponder = Self.owner(of: window.firstResponder)
        window.makeFirstResponder(modal.card.deleteButton)
        AccessibilityNotificationIsland.post(.created, for: modal.card)
        return modal
    }

    /// Whether the modal still shows.
    package private(set) var isShown = false

    /// The responder to give the keyboard back to for `responder`: a text field's, not the window's shared field editor
    /// it was editing through.
    private static func owner(of responder: NSResponder?) -> NSResponder? {
        if let editor = responder as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSResponder {
            return field
        }
        return responder
    }

    /// Takes the modal down, answering `confirmed`.
    package func close(confirmed: Bool) {
        guard isShown else {
            return
        }
        isShown = false
        scrim.removeFromSuperview()
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
        if let window {
            if Self.shown[ObjectIdentifier(window)] === self {
                Self.shown[ObjectIdentifier(window)] = nil
            }
            // A view that left the window's content since cannot take the keyboard back; the window keeps it then.
            let gone = (previousResponder as? NSView).map { view in window.contentView.map { !view.isDescendant(of: $0) } ?? true } ?? false
            window.makeFirstResponder(gone ? nil : previousResponder)
        }
        let listener = answer
        answer = nil
        listener?(confirmed)
    }
}

/// The dimmed window behind a modal: `modalScrim` over everything, taking every click (a click on it cancels).
@MainActor
package final class ModalScrimView: NSView {
    /// Hears a click on the scrim itself.
    var onClick: () -> Void = {}

    /// Draws the scrim.
    package override func draw(_ dirtyRect: NSRect) {
        FabricColor.color(.modalScrim).setFill()
        dirtyRect.fill()
    }

    /// A click on the scrim cancels.
    package override func mouseDown(with event: NSEvent) {
        onClick()
    }
}

/// The modal's card.
@MainActor
package final class DeleteMessageCardView: NSView {
    /// The card's width.
    package static let width: CGFloat = 520
    /// The side padding.
    static let inset: CGFloat = 28

    /// The preview shown.
    package let preview: MessagePreview
    /// Delete.
    package let deleteButton: SlackModalButton
    /// Cancel.
    package let cancelButton: SlackModalButton
    /// ✕.
    package let closeButton = ModalCloseButton()
    /// The sender's avatar in the preview.
    private let avatar = AvatarView(side: 20, surface: .card)
    /// Hears the answer.
    var onAnswer: (Bool) -> Void = { _ in }
    /// The question, as VoiceOver reads it.
    package private(set) var sentenceElement: NSAccessibilityElement?
    /// The message the question is about, as VoiceOver reads it: its sender, time and text.
    package private(set) var previewElement: NSAccessibilityElement?

    /// A card for `preview`.
    package init(preview: MessagePreview) {
        self.preview = preview
        deleteButton = SlackModalButton(title: L10n.deleteModalConfirm(), style: .destructive)
        cancelButton = SlackModalButton(title: L10n.deleteModalCancel(), style: .outlined)
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 0))
        identifier = NSUserInterfaceItemIdentifier("fabric.delete-modal")
        wantsLayer = true
        shadow = {
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
            shadow.shadowOffset = NSSize(width: 0, height: -6)
            shadow.shadowBlurRadius = 20
            return shadow
        }()
        deleteButton.target = self
        deleteButton.action = #selector(confirm(_:))
        cancelButton.target = self
        cancelButton.action = #selector(cancel(_:))
        closeButton.isBordered = false
        closeButton.image = FabricSymbol.image(SymbolUse(.xmark, 17))
        closeButton.contentTintColor = FabricColor.color(.metaText)
        closeButton.imagePosition = .imageOnly
        closeButton.target = self
        closeButton.action = #selector(cancel(_:))
        closeButton.setVoiceOverLabel(L10n.deleteModalClose())
        closeButton.toolTip = L10n.deleteModalClose()
        showSender(in: nil, from: nil)
        for view in [deleteButton, cancelButton, closeButton, avatar] as [NSView] {
            addSubview(view)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilitySubrole(.dialog)
        setAccessibilityLabel(L10n.deleteModalTitle())
        setAccessibilityModal(true)
        sentenceElement = CardTextElement(text: L10n.deleteModalSentence(), card: self) { $0.parts.sentence }
        previewElement = CardTextElement(text: [preview.sender, preview.time, preview.text].joined(separator: ", "), card: self) { $0.parts.preview }
        setFrameSize(fittingSize)
    }

    /// Uses the message's account and room to show the sender's stored picture.
    package func showSender(in room: RoomId?, from avatars: (any RoomAvatarImages)?) {
        if let user = try? UserId(preview.senderID) {
            avatar.show(person: user, in: room, from: avatars)
        }
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Drawn from the top.
    package override var isFlipped: Bool {
        true
    }

    /// Slack's fonts.
    static var titleFont: NSFont { FabricFont.font(size: 22, weight: .black, design: .standard) }
    /// The body's font.
    static var bodyFont: NSFont { FabricFont.font(size: 15, weight: .regular, design: .standard) }
    /// The preview's name font.
    static var nameFont: NSFont { FabricFont.font(size: 15, weight: .bold, design: .standard) }
    /// The preview's time font.
    static var timeFont: NSFont { FabricFont.font(size: 12, weight: .regular, design: .standard) }

    /// The parts' frames, from the card's top.
    package struct Layout: Equatable {
        /// The title's frame.
        package let title: NSRect
        /// The sentence's frame.
        package let sentence: NSRect
        /// The preview card's frame.
        package let preview: NSRect
        /// Cancel's frame.
        package let cancel: NSRect
        /// Delete's frame.
        package let delete: NSRect
        /// The card's height.
        package let height: CGFloat
    }

    /// The layout: the title 20 pt down, the sentence 12 pt under it, the preview 16 pt under that, the buttons 24 pt
    /// under the preview and 24 pt above the card's bottom.
    package var parts: Layout {
        let width = Self.width - 2 * Self.inset
        let titleHeight = ceil(Self.titleFont.ascender - Self.titleFont.descender) + 2
        let title = NSRect(x: Self.inset, y: 20, width: width - 36, height: titleHeight)
        let sentenceHeight = ceil(
            (L10n.deleteModalSentence() as NSString).boundingRect(
                with: NSSize(width: width, height: 1000), options: [.usesLineFragmentOrigin], attributes: [.font: Self.bodyFont]
            ).height)
        let sentence = NSRect(x: Self.inset, y: title.maxY + 12, width: width, height: sentenceHeight)
        let textHeight = min(
            ceil((preview.text as NSString).boundingRect(with: NSSize(width: width - 60, height: 1000), options: [.usesLineFragmentOrigin], attributes: [.font: Self.bodyFont]).height),
            66)
        let previewFrame = NSRect(x: Self.inset, y: sentence.maxY + 16, width: width, height: 12 + 22 + textHeight + 12)
        let buttonTop = previewFrame.maxY + 24
        let deleteWidth = deleteButton.intrinsicContentSize.width
        let cancelWidth = cancelButton.intrinsicContentSize.width
        let delete = NSRect(x: Self.width - Self.inset - deleteWidth, y: buttonTop, width: deleteWidth, height: 36)
        let cancel = NSRect(x: delete.minX - 12 - cancelWidth, y: buttonTop, width: cancelWidth, height: 36)
        return Layout(title: title, sentence: sentence, preview: previewFrame, cancel: cancel, delete: delete, height: delete.maxY + 24)
    }

    /// The card's size.
    package override var fittingSize: NSSize {
        NSSize(width: Self.width, height: parts.height)
    }

    /// Places the buttons and the avatar.
    package override func layout() {
        super.layout()
        let parts = self.parts
        deleteButton.frame = parts.delete
        cancelButton.frame = parts.cancel
        closeButton.frame = NSRect(x: Self.width - Self.inset - 28, y: parts.title.midY - 14, width: 28, height: 28)
        avatar.frame = NSRect(x: parts.preview.minX + 16, y: parts.preview.minY + 13, width: 20, height: 20)
    }

    /// Draws the card, the title, the sentence and the preview.
    package override func draw(_ dirtyRect: NSRect) {
        let parts = self.parts
        let card = NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8)
        FabricColor.color(.menuCardFill).setFill()
        card.fill()
        let body = FabricColor.color(.bodyText)
        NSAttributedString(string: L10n.deleteModalTitle(), attributes: [.font: Self.titleFont, .foregroundColor: body]).draw(in: parts.title)
        NSAttributedString(string: L10n.deleteModalSentence(), attributes: [.font: Self.bodyFont, .foregroundColor: body]).draw(
            with: parts.sentence, options: [.usesLineFragmentOrigin])
        let box = NSBezierPath(roundedRect: parts.preview.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        FabricColor.color(.hairline).setStroke()
        box.lineWidth = 1
        box.stroke()
        let textX = parts.preview.minX + 44
        let name = NSAttributedString(string: preview.sender, attributes: [.font: Self.nameFont, .foregroundColor: body])
        let nameSize = name.size()
        name.draw(at: NSPoint(x: textX, y: parts.preview.minY + 12))
        let time = NSAttributedString(string: preview.time, attributes: [.font: Self.timeFont, .foregroundColor: FabricColor.color(.metaText)])
        time.draw(at: NSPoint(x: textX + nameSize.width + 8, y: parts.preview.minY + 12 + (nameSize.height - time.size().height) - 2))
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        NSAttributedString(string: preview.text, attributes: [.font: Self.bodyFont, .foregroundColor: body, .paragraphStyle: paragraph]).draw(
            with: NSRect(x: textX, y: parts.preview.minY + 34, width: parts.preview.maxX - 16 - textX, height: parts.preview.height - 46),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    /// The card takes its own clicks, so a click on it never reaches the scrim.
    package override func mouseDown(with event: NSEvent) {}

    /// The buttons that take the keyboard, in Tab's order.
    var focusOrder: [NSButton] {
        [closeButton, cancelButton, deleteButton]
    }

    /// The modal's keys, which never reach the window behind: Return and Space press the button with the keyboard (Return
    /// presses Delete when none has it), Escape cancels, Tab and Shift-Tab move the keyboard round the buttons; every
    /// other key is taken, apart from menu shortcuts (Command keys), which go on to the menus.
    package func key(_ event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command) {
            return false
        }
        let window = FormKit.window(of: self)
        let focused = focusOrder.first { $0 === window?.firstResponder }
        switch event.keyCode {
        case 36, 76:
            (focused ?? deleteButton).performClick(nil)
        case 49:
            focused?.performClick(nil)
        case 53:
            onAnswer(false)
        case 48:
            let order = focusOrder
            let step = event.modifierFlags.contains(.shift) ? order.count - 1 : 1
            let next = order[((focused.flatMap { button in order.firstIndex { $0 === button } } ?? order.count - 1) + step) % order.count]
            window?.makeFirstResponder(next)
        default:
            break
        }
        return true
    }

    /// Delete was pressed.
    @objc private func confirm(_ sender: Any?) {
        onAnswer(true)
    }

    /// Cancel or ✕ was pressed.
    @objc private func cancel(_ sender: Any?) {
        onAnswer(false)
    }

    /// The card's texts and parts for VoiceOver, in the order they are drawn: ✕ beside the title, the question, the
    /// message it is about, Cancel and Delete.
    package override func accessibilityChildren() -> [Any]? {
        [closeButton] + [sentenceElement, previewElement].compactMap(\.self) + [cancelButton, deleteButton]
    }
}

/// A text the card draws, as static text VoiceOver reads: framed where the card draws it now (`ViewDrawnFrame`).
/// `NSAccessibilityElement` is not main-actor isolated, so neither is this subclass; assistive applications call it on
/// the main thread.
private nonisolated final class CardTextElement: NSAccessibilityElement {
    /// The card that draws the text.
    private weak var card: DeleteMessageCardView?
    /// Where in the card the text is drawn.
    private let place: @MainActor (DeleteMessageCardView) -> NSRect

    /// `text`, drawn by `card` at `place`.
    @MainActor
    init(text: String, card: DeleteMessageCardView, place: @escaping @MainActor (DeleteMessageCardView) -> NSRect) {
        self.card = card
        self.place = place
        super.init()
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityValue(text)
        setAccessibilityParent(card)
    }

    /// Where the card draws the text now.
    override func accessibilityFrame() -> NSRect {
        let card = card
        let place = place
        return MainActor.assumeIsolated {
            card.map { ViewDrawnFrame.onScreen(place($0), of: $0) } ?? .zero
        }
    }

    /// Enabled: an element of the app's own (no view) answers false by default, which VoiceOver reads as "dimmed".
    override func isAccessibilityEnabled() -> Bool {
        true
    }
}

/// The modal's ✕, which takes the keyboard as the modal's other buttons do: a quiet button (C67's plain), a `rowHover`
/// plate while the pointer is over it where a click reaches it and one step more while it is pressed
/// (`ContentButtonLook`), and the pointing hand.
@MainActor
package final class ModalCloseButton: NSButton, PointerHoverable {
    /// The hover: only where the pointer is over the button and a click there would reach it.
    private let pointerHover = PointerHover(activity: .activeInActiveApp)
    /// The pointing hand where a click on the button acts.
    package let pointerHand = PointerHand()
    /// Whether the pointer is over the button where a click would reach it.
    package private(set) var isHovered = false {
        didSet { if isHovered != oldValue { applyLook() } }
    }
    /// Whether the mouse is down on the button.
    package private(set) var isPressed = false {
        didSet { if isPressed != oldValue { applyLook() } }
    }

    /// A ✕ with no image yet.
    override package init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        pointerHover.install(on: self)
        pointerHand.install(on: self)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// It takes the keyboard whether or not the Mac's keyboard navigation is on.
    override package var acceptsFirstResponder: Bool {
        isEnabled
    }

    /// The state it draws: pressed over hovered over rest.
    package var lookState: ContentButtonState {
        isPressed ? .pressed : isHovered ? .hovered : .rest
    }

    /// Shows or drops the plate as the pointer hover changed; a disabled ✕ takes none.
    package func pointerHoverChanged(_ hovered: Bool) {
        isHovered = hovered && isEnabled
    }

    /// The cell's tracking highlights or unhighlights the button: the pressed plate follows.
    override package func highlight(_ flag: Bool) {
        super.highlight(flag)
        isPressed = flag
    }

    /// Re-resolves the plate.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyLook()
    }

    /// The plate of the state, radius 6.
    private func applyLook() {
        layer?.cornerRadius = 6
        layer?.backgroundColor = ContentButtonLook.fill(of: .plain, in: lookState, appearance: DesignAppearance(effectiveAppearance))?.cgColor
    }
}

/// A button of Slack's modal: 36 pt tall with 4 pt corners and Lato Bold 15, outlined (Cancel: `menuCardFill` with a
/// `controlEdge` edge and `bodyText`) or destructive (Delete: `destructiveButton` with white text). The button's own
/// font and attributed title are the same Lato run it draws, so nothing of it (its title as AppKit and the render's
/// sidecar read it) is left in the system font. Cancel takes `rowHover` over its fill while the pointer is over it where
/// a click reaches it and one step more while pressed; Delete darkens a step on hover and two while pressed
/// (`ContentButtonLook`); both show the pointing hand. Delete, which takes the keyboard when the modal opens, draws
/// Slack's focus ring (`SlackFocus`) in place of the system's while it holds the keyboard; Cancel keeps the system's.
@MainActor
package final class SlackModalButton: NSButton, PointerHoverable {
    /// The button's look.
    package enum Style: Sendable {
        /// Cancel.
        case outlined
        /// Delete.
        case destructive
    }

    /// The look.
    package let style: Style
    /// The hover: only where the pointer is over the button and a click there would reach it.
    private let pointerHover = PointerHover(activity: .activeInActiveApp)
    /// The pointing hand where a click on the button acts.
    package let pointerHand = PointerHand()
    /// Whether the pointer is over the button where a click would reach it.
    package private(set) var isHovered = false {
        didSet { if isHovered != oldValue { needsDisplay = true } }
    }
    /// Whether the mouse is down on the button.
    package private(set) var isPressed = false {
        didSet { if isPressed != oldValue { needsDisplay = true } }
    }
    /// Whether Slack's focus ring shows: Delete's, while it holds the keyboard.
    package private(set) var showsSlackFocus = false {
        didSet { if showsSlackFocus != oldValue { placeFocusRing() } }
    }
    /// The ring's 1 pt line.
    private let ringLayer = CAShapeLayer()
    /// The ring's halo.
    private let haloLayer = FocusHaloLayer()

    /// A button titled `title` in `style`.
    package init(title: String, style: Style) {
        self.style = style
        super.init(frame: .zero)
        font = Self.font
        attributedTitle = NSAttributedString(string: title, attributes: [.font: Self.font, .foregroundColor: ink])
        isBordered = false
        focusRingType = style == .destructive ? .none : .exterior
        setButtonType(.momentaryPushIn)
        setVoiceOverLabel(title)
        wantsLayer = true
        layer?.masksToBounds = false
        ringLayer.fillColor = nil
        ringLayer.lineWidth = SlackFocus.edge
        ringLayer.isHidden = true
        ringLayer.actions = ["path": NSNull(), "strokeColor": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
        layer?.addSublayer(haloLayer)
        layer?.addSublayer(ringLayer)
        pointerHover.install(on: self)
        pointerHand.install(on: self)
    }

    /// The state it draws: pressed over hovered over rest.
    package var lookState: ContentButtonState {
        isPressed ? .pressed : isHovered ? .hovered : .rest
    }

    /// Shows or drops the hover look as the pointer hover changed; a disabled button takes none.
    package func pointerHoverChanged(_ hovered: Bool) {
        isHovered = hovered && isEnabled
    }

    /// The cell's tracking highlights or unhighlights the button: the pressed look follows.
    override package func highlight(_ flag: Bool) {
        super.highlight(flag)
        isPressed = flag
    }

    /// Taking the keyboard shows Delete's ring.
    override package func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became {
            showsSlackFocus = style == .destructive
        }
        return became
    }

    /// Giving the keyboard up hides it.
    override package func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            showsSlackFocus = false
        }
        return resigned
    }

    /// The ring follows the bounds.
    override package func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        placeFocusRing()
    }

    /// The ring follows the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        placeFocusRing()
    }

    /// Slack's focus ring just outside the button's 4 pt corners, or none.
    private func placeFocusRing() {
        let link = FabricColor.resolved(.link, in: DesignAppearance(effectiveAppearance)).color.cgColor
        let line = SlackFocus.edge
        ringLayer.isHidden = !showsSlackFocus
        ringLayer.frame = bounds
        ringLayer.path = Shapes.continuousRoundedRect(bounds.insetBy(dx: -line / 2, dy: -line / 2), radius: 4 + line / 2)
        ringLayer.strokeColor = link
        haloLayer.place(around: bounds.insetBy(dx: -line, dy: -line), radius: 4 + line, link: link, shown: showsSlackFocus)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The title's font.
    static var font: NSFont { FabricFont.font(size: 15, weight: .bold, design: .standard) }

    /// The title's colour: `bodyText` on Cancel's card fill, `onPrimary` on Delete's red.
    private var ink: NSColor {
        switch style {
        case .outlined: FabricColor.color(.bodyText)
        case .destructive: FabricColor.color(.onPrimary)
        }
    }

    /// The title's width with 12 pt either side, at least 80 pt (Slack's).
    package override var intrinsicContentSize: NSSize {
        NSSize(width: max(ceil((title as NSString).size(withAttributes: [.font: Self.font]).width) + 24, 80), height: 36)
    }

    /// Draws the button.
    package override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)
        let appearance = DesignAppearance(effectiveAppearance)
        let state = isEnabled ? lookState : .rest
        switch style {
        case .outlined:
            FabricColor.color(.menuCardFill).setFill()
            shape.fill()
            if state != .rest, let plate = ContentButtonLook.fill(of: .outlined, in: state, appearance: appearance) {
                plate.setFill()
                shape.fill()
            }
            FabricColor.color(.controlEdge).setStroke()
            shape.lineWidth = 1
            shape.stroke()
        case .destructive:
            let base = FabricColor.resolved(.destructiveButton, in: appearance).color
            let steps: CGFloat = state == .pressed ? 2 : state == .hovered ? 1 : 0
            (base.blended(withFraction: ContentButtonLook.filledStep * steps, of: .black) ?? base).setFill()
            shape.fill()
        }
        let text = NSAttributedString(string: title, attributes: [.font: Self.font, .foregroundColor: ink])
        let size = text.size()
        text.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
    }

    /// Drawn from the top.
    package override var isFlipped: Bool {
        true
    }

    /// The modal's button takes the keyboard whether or not the Mac's keyboard navigation is on, so the modal always holds
    /// it (a borderless button otherwise refuses it without that setting).
    package override var acceptsFirstResponder: Bool {
        isEnabled
    }
}
