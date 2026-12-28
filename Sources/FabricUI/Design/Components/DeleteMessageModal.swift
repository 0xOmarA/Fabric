package import AppKit
package import FabricComponents
package import FabricCore
package import FabricPresentation
internal import FabricStrings
internal import FabricTextLayout

/// The sender and excerpt of a message shown in a report or delete confirmation (C68).
nonisolated package struct MessagePreview: Sendable, Equatable {
    package let sender: String
    /// The sender's user ID, which picks their default avatar.
    package let senderID: String
    package let time: String
    /// The time with its day in Slack's card words ("Today at 3:05 PM"), as the confirmation card shows it.
    package let dated: String
    /// The clock time today, else the day alone ("Yesterday", "Dec 4th"), as Forward…'s card shows it.
    package let stamp: String
    /// The message's text as one line of the row would read it.
    package let text: String

    /// A preview from its parts; without `dated` or `stamp`, the cards show `time` alone.
    package init(sender: String, senderID: String, time: String, dated: String? = nil, stamp: String? = nil, text: String) {
        self.sender = sender
        self.senderID = senderID
        self.time = time
        self.dated = dated ?? time
        self.stamp = stamp ?? time
        self.text = text
    }

    /// Confirm the same sender and message whether the user acted in Pins or in the transcript.
    init?(_ item: TimelineItem, context: TimelineRowContext) {
        guard let header = TimelineRowHeader.header(of: item.content) else { return nil }
        let sender = AppKitPromptChoice(title: TimelineText.senderName(header.senderLabel), identity: header.senderAside?.text)
        self.init(
            sender: sender.menuTitle, senderID: header.sender.rawValue, time: header.time,
            dated: CardTimeLabel.text(time: header.time, day: header.day, today: context.today, locale: context.locale),
            stamp: CardTimeLabel.stamp(time: header.time, day: header.day, today: context.today, locale: context.locale),
            text: TimelineText.summary(of: item.content, context: context))
    }
}

/// Where a forwarded message was sent, as Forward…'s card names it under the sender.
nonisolated package enum ForwardSource: Sendable, Equatable {
    /// Not known: no line.
    case unknown
    /// A person's conversation: "Direct Message".
    case direct
    /// A room: "Posted in", the sidebar's # or lock, then its name.
    case room(name: String, access: RoomAccessGlyph)
}

/// A message a sheet is about, with where its sender's picture comes from: Forward…'s message (B-80).
@MainActor
package struct ForwardSubject {
    /// The message's sender, time and words.
    package let preview: MessagePreview
    /// Only this account's own server can be implicit in a compact destination.
    package let own: UserId?
    /// The message's conversation, for its sender's picture.
    package let room: RoomId?
    /// The account's picture source.
    package let avatars: (any RoomAvatarImages)?
    /// The message's body as the transcript draws it; nil shows its words.
    package let body: ForwardPreviewBody?
    /// Where it was sent, as Slack's card names it.
    package let source: ForwardSource
    /// Whether it comes from a direct or invite-only conversation, which Slack's heading calls private.
    package let isPrivate: Bool
    /// Copies a link to the message; nil offers no Copy Link.
    package let copyLink: (() -> Void)?
    /// The composer the comment is written in, with the app's formatting choice; nil offers no comment.
    package let comment: (composer: ComposerController, formatting: ComposerFormattingPreference)?

    /// The subject `preview` of `room`, its sender's picture read from `avatars`, its `body` drawn as the transcript
    /// draws it, sent in `source`.
    package init(
        preview: MessagePreview, room: RoomId?, avatars: (any RoomAvatarImages)?, body: ForwardPreviewBody? = nil, source: ForwardSource = .unknown,
        isPrivate: Bool = false, own: UserId? = nil, copyLink: (() -> Void)? = nil,
        comment: (composer: ComposerController, formatting: ComposerFormattingPreference)? = nil
    ) {
        self.preview = preview
        self.own = own
        self.room = room
        self.avatars = avatars
        self.body = body
        self.source = source
        self.isPrivate = isPrivate
        self.copyLink = copyLink
        self.comment = comment
    }
}

/// Binds the C68 preview to the app's portrait, type and colour roles.
@MainActor
package enum MessagePreviewCard {
    /// An account-bound decorative picture, or the sender's stable fallback.
    static func portrait() -> AvatarView {
        let avatar = AvatarView(side: MessageTargetPreviewView.portraitSide, surface: .card)
        avatar.hideFromVoiceOver()
        return avatar
    }

    /// The same visible words are used by both reports and delete confirmations.
    static func content(_ preview: MessagePreview, dated: Bool = false) -> MessageTargetPreviewContent {
        MessageTargetPreviewContent(sender: preview.sender, time: dated ? preview.dated : preview.time, text: preview.text)
    }

    /// The fitted preview of `subject`, its sender pictured as the conversation shows them (Forward…, B-80).
    package static func make(_ subject: ForwardSubject) -> MessageTargetPreviewView {
        let portrait = portrait()
        if let user = try? UserId(subject.preview.senderID) {
            portrait.show(person: user, in: subject.room, from: subject.avatars)
        }
        return make(subject.preview, portrait: portrait)
    }

    /// Creates the fitted preview from the message and a portrait supplied by the calling account, its time `dated`
    /// with the day or alone.
    static func make(_ preview: MessagePreview, portrait: AvatarView, dated: Bool = false) -> MessageTargetPreviewView {
        let size = MessageTargetPreviewView.bodySize
        return MessageTargetPreviewView(
            content(preview, dated: dated), portrait: portrait,
            fonts: (
                FabricFont.font(size: size, weight: .bold, design: .standard),
                FabricFont.font(size: MessageTargetPreviewView.timeSize, weight: .regular, design: .standard),
                FabricFont.font(size: size, weight: .regular, design: .standard)
            ),
            colours: { (FabricColor.color(.bodyText), FabricColor.color(.metaText), FabricColor.color(.hairline)) }
        )
    }
}

/// The words, style and initial focus of a message confirmation.
nonisolated package struct MessageConfirmationWords: Sendable, Equatable {
    /// The heading.
    package let title: String
    /// The question under it.
    package let question: String
    /// The confirming button's title.
    package let confirm: String
    /// The confirming button's look.
    package let confirmStyle: SlackModalButton.Style
    package var defaultButton: PromptDefaultButton = .confirm

    /// Undo in an empty field affects a message that has already left the Mac.
    package static var undoSend: Self {
        Self(title: L10n.undoSendModalTitle(), question: L10n.undoSendModalSentence(),
             confirm: L10n.undoSendModalConfirm(), confirmStyle: .destructive, defaultButton: .cancel)
    }

    /// Slack's "Delete message", confirmed by its red Delete.
    package static var delete: Self {
        Self(title: L10n.deleteModalTitle(), question: L10n.deleteModalSentence(), confirm: L10n.deleteModalConfirm(), confirmStyle: .destructive)
    }

    /// Slack's "Remove pinned item", confirmed by its green Remove Pinned Item.
    package static var unpin: Self {
        Self(title: L10n.unpinModalTitle(), question: L10n.unpinModalSentence(), confirm: L10n.unpinModalConfirm(), confirmStyle: .primary)
    }
}

/// Slack's "Delete message" modal (DESIGN.md C68, `states/046`, `message-actions/036`, `038`), drawn in the window over
/// a `modalScrim` as Slack draws it, not a system alert: a 520 pt `cardBackground` card with 8 pt corners; "Delete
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
///
/// Unpin from Room asks the same way with `MessageConfirmationWords.unpin`: Slack's "Remove pinned item" and its green
/// Remove Pinned Item, which has the keyboard at first as Delete does.
@MainActor
package final class DeleteMessageModal {
    /// The modal showing in each window.
    private static var shown: [ObjectIdentifier: DeleteMessageModal] = [:]

    /// The dimmed window behind the card.
    package let scrim: ModalScrimView
    package let card: DeleteMessageCardView
    private weak var window: NSWindow?
    /// The keyboard monitor.
    private var monitor: Any?
    /// Hears the answer, once.
    private var answer: ((Bool) -> Void)?
    /// The responder that had the keyboard before the modal took it, given back when it closes.
    private weak var previousResponder: NSResponder?

    private init(preview: MessagePreview, words: MessageConfirmationWords, window: NSWindow, answer: @escaping (Bool) -> Void) {
        scrim = ModalScrimView()
        card = DeleteMessageCardView(preview: preview, words: words)
        self.window = window
        self.answer = answer
    }

    /// The modal showing in `window`, if one shows.
    package static func showing(in window: NSWindow?) -> DeleteMessageModal? {
        window.flatMap { shown[ObjectIdentifier($0)] }
    }

    /// Shows the modal asking `words` about `preview` centred over `window`'s content; `answer` hears true for the
    /// confirming button. Nil without a content view.
    @discardableResult
    package static func show(
        _ preview: MessagePreview, words: MessageConfirmationWords = .delete, in window: NSWindow, answer: @escaping (Bool) -> Void
    ) -> DeleteMessageModal? {
        guard let content = window.contentView else {
            return nil
        }
        showing(in: window)?.close(confirmed: false)
        let modal = DeleteMessageModal(preview: preview, words: words, window: window, answer: answer)
        modal.scrim.frame = content.bounds
        modal.scrim.autoresizingMask = [.width, .height]
        content.addSubview(modal.scrim, positioned: .above, relativeTo: nil)
        modal.scrim.fadeIn()
        modal.isShown = true
        modal.scrim.addSubview(modal.card)
        modal.scrim.onResize = { [weak modal] in modal?.place() }
        modal.place()
        modal.card.onAnswer = { [weak modal] confirmed in modal?.close(confirmed: confirmed) }
        modal.scrim.onClick = { [weak modal] in modal?.close(confirmed: false) }
        // ShellWindow routes these keys itself. Only other hosts need an application monitor.
        if !(window is ShellWindow) {
            modal.monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak modal] event in
                guard let modal, event.windowNumber == window.windowNumber else {
                    return event
                }
                return modal.card.key(event) ? nil : event
            }
        }
        shown[ObjectIdentifier(window)] = modal
        modal.previousResponder = Self.owner(of: window.firstResponder)
        window.makeFirstResponder(modal.card.initialButton)
        AccessibilityNotificationIsland.post(.created, for: modal.card)
        return modal
    }

    /// Refit the sentence and preview when the available width changes.
    private func place() {
        let bounds = scrim.bounds
        let width = scrim.fittedWidth(DeleteMessageCardView.width)
        let height = card.parts(forWidth: width).height
        card.frame = NSRect(x: ((bounds.width - width) / 2).rounded(), y: ((bounds.height - height) / 2).rounded(), width: width, height: height)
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
        scrim.fadeOut()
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
package final class ModalScrimView: AppKitFormSurface {
    /// A manually fitted modal follows its own scrim through live window resizes.
    var onResize: () -> Void = {}

    /// Keep at least 16 points at either edge of the window, even at the shell's minimum width.
    func fittedWidth(_ preferred: CGFloat) -> CGFloat {
        min(preferred, max(bounds.width - 32, 1))
    }

    package override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        if bounds.size != oldSize { onResize() }
    }

    /// Hears a click on the scrim itself.
    var onClick: () -> Void = {}
    /// The modal the ring is drawn just outside, in the scrim's coordinates; nil for no ring.
    package var ringAround: NSRect? {
        didSet { if ringAround != oldValue { placeRing() } }
    }
    /// Slack's `modalRing`, outside the modal so the modal keeps its own edge.
    private let ringLayer = CAShapeLayer()
    /// Slack's modal shadow, drawn as an image around the modal so every capture of the window has it.
    private let shadowLayer = CALayer()
    /// The modal size and scale the shadow image was drawn for.
    private var shadowDrawn: (size: CGSize, scale: CGFloat)?
    /// Whether the scrim is fading out on its way off the window: it takes no clicks and no longer stands for a modal.
    package private(set) var leaving = false
    /// Slack's standard overlay fade. Preferences uses a longer easing curve.
    package static let standardFade: (duration: TimeInterval, timing: CAMediaTimingFunctionName) = (0.08, .linear)
    package var fade = ModalScrimView.standardFade
    private let role: ColourRole

    /// A clear scrim still catches clicks while the dialog is open.
    var dimsBackground: Bool {
        didSet {
            guard dimsBackground != oldValue, !leaving else { return }
            let previous = layer?.presentation()?.backgroundColor ?? layer?.backgroundColor
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            colours = Self.palette(role, dimmed: dimsBackground)
            CATransaction.commit()
            if let previous, let colour = layer?.backgroundColor {
                let change = backgroundFade(from: previous, to: colour)
                ReachableHover.holdFirstFrame(change)
                layer?.add(change, forKey: Self.fadeKey)
            }
        }
    }

    /// Dims the background in `role` or starts out clear.
    package init(clear: Bool = false, role: ColourRole = .modalScrim) {
        self.role = role
        dimsBackground = !clear
        super.init(radius: 0, colours: Self.palette(role, dimmed: !clear))
        translatesAutoresizingMaskIntoConstraints = true
        ringLayer.fillColor = nil
        ringLayer.lineWidth = 1
        ringLayer.actions = ["path": NSNull(), "strokeColor": NSNull(), "bounds": NSNull(), "position": NSNull()]
        shadowLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(shadowLayer)
        layer?.addSublayer(ringLayer)
    }

    private static func palette(_ role: ColourRole, dimmed: Bool) -> (NSAppearance) -> (fill: NSColor?, edge: NSColor?, focus: NSColor?) {
        { appearance in
            let colour = FabricColor.resolved(role, in: DesignAppearance(appearance)).color
            return (dimmed ? colour : colour.withAlphaComponent(0), nil, nil)
        }
    }

    /// Paints the dim and the ring.
    override package func updateLayer() {
        super.updateLayer()
        placeRing()
    }

    /// Strokes the ring half a point outside `ringAround`.
    private func placeRing() {
        ringLayer.frame = bounds
        guard let modal = ringAround else {
            ringLayer.path = nil
            shadowLayer.contents = nil
            shadowDrawn = nil
            return
        }
        let radius = AppKitConfirmationLayout.radius + 0.5
        ringLayer.path = ComponentShapes.roundedRect(modal.insetBy(dx: -0.5, dy: -0.5), radius: radius)
        ringLayer.strokeColor = FabricColor.resolved(.modalRing, in: DesignAppearance(effectiveAppearance)).color.cgColor
        let margin = AppKitFormLayout.Modal.shadowBlur + AppKitFormLayout.Modal.shadowDrop
        shadowLayer.frame = modal.insetBy(dx: -margin, dy: -margin)
        let scale = layer?.contentsScale ?? 2
        if shadowDrawn?.size != modal.size || shadowDrawn?.scale != scale {
            shadowLayer.contents = Self.shadowImage(around: modal.size, margin: margin, scale: scale)
            shadowLayer.contentsScale = scale
            shadowDrawn = (modal.size, scale)
        }
    }

    /// Slack's modal shadow around a modal of `size`, `margin` from the image's edges, clear under the modal.
    private static func shadowImage(around size: CGSize, margin: CGFloat, scale: CGFloat) -> CGImage? {
        let width = Int(((size.width + 2 * margin) * scale).rounded(.up))
        let height = Int(((size.height + 2 * margin) * scale).rounded(.up))
        guard let rep = FabricComponents.Bitmap.transparent(pixelsWide: width, pixelsHigh: height),
              let context = NSGraphicsContext(bitmapImageRep: rep)?.cgContext
        else { return nil }
        let modal = ComponentShapes.roundedRect(
            CGRect(x: margin * scale, y: margin * scale, width: size.width * scale, height: size.height * scale),
            radius: AppKitConfirmationLayout.radius * scale)
        context.setShadow(
            offset: CGSize(width: 0, height: -AppKitFormLayout.Modal.shadowDrop * scale), blur: AppKitFormLayout.Modal.shadowBlur * scale,
            color: CGColor(gray: 0, alpha: AppKitFormLayout.Modal.shadowOpacity))
        context.addPath(modal)
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fillPath()
        context.setShadow(offset: .zero, blur: 0, color: nil)
        context.setBlendMode(.clear)
        context.addPath(modal)
        context.fillPath()
        return rep.cgImage
    }

    /// A click on the scrim cancels.
    package override func mouseDown(with event: NSEvent) {
        onClick()
    }

    /// A scrim fading out takes no clicks.
    package override func hitTest(_ point: NSPoint) -> NSView? {
        leaving ? nil : super.hitTest(point)
    }

    /// Fades the dim in from nothing; what stands on the scrim shows whole from the first frame, and so do its ring and
    /// shadow unless `edges`, for a modal in a window of its own that can land a frame later, which brings them in with the dim.
    package func fadeIn(edges: Bool = false) {
        guard let layer, let dim = layer.backgroundColor, dim.alpha > 0 else {
            return
        }
        let rise = backgroundFade(from: dim.copy(alpha: 0), to: dim)
        ReachableHover.holdFirstFrame(rise)
        layer.add(rise, forKey: Self.fadeKey)
        guard edges else {
            return
        }
        for edge in [ringLayer, shadowLayer] {
            let rise = CABasicAnimation(keyPath: "opacity")
            rise.fromValue = 0
            rise.toValue = 1
            rise.duration = fade.duration
            rise.timingFunction = CAMediaTimingFunction(name: fade.timing)
            ReachableHover.holdFirstFrame(rise)
            edge.add(rise, forKey: Self.fadeKey)
        }
    }

    /// Takes the scrim off its window: what stands on it, its ring and its shadow at once, then the dim fading out.
    package func fadeOut() {
        guard !leaving else {
            return
        }
        leaving = true
        subviews.forEach { $0.removeFromSuperview() }
        ringAround = nil
        guard unsafe window != nil, let layer, let from = layer.presentation()?.backgroundColor ?? layer.backgroundColor, from.alpha > 0 else {
            removeFromSuperview()
            return
        }
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated { self?.removeFromSuperview() }
        }
        let fall = backgroundFade(from: from, to: from.copy(alpha: 0))
        fall.fillMode = .forwards
        fall.isRemovedOnCompletion = false
        layer.add(fall, forKey: Self.fadeKey)
        CATransaction.commit()
    }

    private func backgroundFade(from: CGColor?, to: CGColor?) -> CABasicAnimation {
        let animation = CABasicAnimation(keyPath: "backgroundColor")
        animation.fromValue = from
        animation.toValue = to
        animation.duration = fade.duration
        animation.timingFunction = CAMediaTimingFunction(name: fade.timing)
        return animation
    }

    /// The key of the dim's fade.
    private static let fadeKey = "fabric.scrim.fade"
}

/// The modal's card.
@MainActor
package final class DeleteMessageCardView: FlippedProgrammaticView {
    package static let width = AppKitConfirmationLayout.width

    package let preview: MessagePreview
    /// The heading, question and confirming button.
    package let words: MessageConfirmationWords
    /// Delete, or the words' confirming button.
    package let deleteButton: SlackModalButton
    package let cancelButton: SlackModalButton
    /// ✕.
    package let closeButton = IconButton(
        symbol: SymbolUse(.xmark, AppKitConfirmationLayout.closeGlyphSize), tint: .quietIconGlyph, label: L10n.deleteModalClose(),
        shape: .header, hover: .pointer(.activeInActiveApp), keyLoop: .always)
    /// The sender's avatar in the preview.
    private let avatar: AvatarView
    /// The preview draws and speaks the message's visible content.
    private let previewCard: MessageTargetPreviewView
    /// Hears the answer.
    var onAnswer: (Bool) -> Void = { _ in }
    /// The question, as VoiceOver reads it.
    package private(set) var sentenceElement: NSAccessibilityElement?

    /// A card asking `words` about `preview`.
    package init(preview: MessagePreview, words: MessageConfirmationWords = .delete) {
        self.preview = preview
        self.words = words
        let portrait = MessagePreviewCard.portrait()
        avatar = portrait
        previewCard = MessagePreviewCard.make(preview, portrait: portrait, dated: true)
        deleteButton = SlackModalButton(title: words.confirm, style: words.confirmStyle)
        cancelButton = SlackModalButton(title: L10n.deleteModalCancel(), style: .outlined)
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 0))
        identifier = NSUserInterfaceItemIdentifier("fabric.delete-modal")
        wantsLayer = true
        shadow = AppKitConfirmationLayout.cardShadow()
        deleteButton.target = self
        deleteButton.action = #selector(confirm(_:))
        cancelButton.target = self
        cancelButton.action = #selector(cancel(_:))
        closeButton.target = self
        closeButton.action = #selector(cancel(_:))
        showSender(in: nil, from: nil)
        for view in [deleteButton, cancelButton, closeButton, previewCard] as [NSView] {
            addSubview(view)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilitySubrole(.dialog)
        setAccessibilityLabel(words.title)
        setAccessibilityModal(true)
        sentenceElement = CardTextElement(text: words.question, card: self) { $0.parts.sentence }
        setFrameSize(fittingSize)
    }

    /// Uses the message's account and room to show the sender's stored picture.
    package func showSender(in room: RoomId?, from avatars: (any RoomAvatarImages)?) {
        if let user = try? UserId(preview.senderID) {
            avatar.show(person: user, in: room, from: avatars)
        }
    }

    /// Slack's fonts.
    static var titleFont: NSFont { FabricFont.font(size: AppKitConfirmationLayout.headingSize, weight: .black, design: .standard) }
    static var bodyFont: NSFont { FabricFont.font(size: AppKitConfirmationLayout.bodySize, weight: .regular, design: .standard) }
    /// The measured geometry used by drawing, controls and VoiceOver.
    package var parts: AppKitConfirmationLayout {
        parts(forWidth: bounds.width)
    }

    /// The width used for measurement must match the preview, hit targets and accessibility frames.
    fileprivate func parts(forWidth width: CGFloat) -> AppKitConfirmationLayout {
        AppKitConfirmationLayout(
            titleFont: Self.titleFont, question: words.question, questionFont: Self.bodyFont,
            previewHeight: previewCard.measuredHeight(for: max(width - 2 * AppKitConfirmationLayout.inset, 1)),
            cancellation: cancelButton.intrinsicContentSize, confirmation: deleteButton.intrinsicContentSize, width: width
        )
    }

    package override var fittingSize: NSSize {
        NSSize(width: Self.width, height: parts(forWidth: Self.width).height)
    }

    /// The scrim rings the card wherever it moves, as Slack's modal edge.
    package override func setFrameOrigin(_ newOrigin: NSPoint) {
        super.setFrameOrigin(newOrigin)
        (unsafe superview as? ModalScrimView)?.ringAround = frame
    }

    /// The ring follows the card's size.
    package override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        (unsafe superview as? ModalScrimView)?.ringAround = frame
    }

    /// The ring is drawn once the card is on the scrim.
    package override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        (unsafe superview as? ModalScrimView)?.ringAround = frame
    }

    /// Places the buttons and the avatar.
    package override func layout() {
        super.layout()
        let parts = self.parts
        deleteButton.frame = parts.delete
        cancelButton.frame = parts.cancel
        closeButton.frame = parts.close
        previewCard.frame = parts.preview
    }

    /// Draws the card, title and question.
    package override func draw(_ dirtyRect: NSRect) {
        parts.draw(
            in: bounds, heading: words.title, question: words.question,
            fonts: (Self.titleFont, Self.bodyFont), fill: FabricColor.color(.cardBackground), ink: FabricColor.color(.bodyText))
    }

    /// The card takes its own clicks, so a click on it never reaches the scrim.
    package override func mouseDown(with event: NSEvent) {}

    /// The card holds the keyboard while no button has it, so the window behind never does.
    package override var acceptsFirstResponder: Bool { true }

    /// Return after an accidental Command-Z should never remove a posted message.
    fileprivate var initialButton: NSButton {
        words.defaultButton == .cancel ? cancelButton : deleteButton
    }

    /// The buttons that take the keyboard, in Tab's order.
    var focusOrder: [NSButton] {
        [closeButton, cancelButton, deleteButton]
    }

    /// The modal's keys, which never reach the window behind: Return and Space press the button with the keyboard (Return
    /// presses the initial button when none has it), Escape cancels, Tab and Shift-Tab move the keyboard round the buttons; every
    /// other key is taken, apart from menu shortcuts (Command keys), which go on to the menus.
    package func key(_ event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command) {
            return false
        }
        let window = FormKit.window(of: self)
        let focused = focusOrder.first { $0 === window?.firstResponder }
        switch event.keyCode {
        case 36, 76:
            (focused ?? initialButton).performClick(nil)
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

    /// Delete, or the confirming button, was pressed.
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
        [closeButton] + [sentenceElement].compactMap(\.self) + [previewCard, cancelButton, deleteButton]
    }
}

/// A text the card draws, as static text VoiceOver reads: framed where the card draws it now (`ViewDrawnFrame`).
/// `NSAccessibilityElement` is not main-actor isolated, so neither is this subclass; assistive applications call it on
/// the main thread.
private nonisolated final class CardTextElement: NSAccessibilityElement {
    /// Both the weak reference and the current layout are read on the main actor.
    private let screenFrame: @MainActor () -> NSRect

    /// `text`, drawn by `card` at `place`.
    @MainActor
    init(text: String, card: DeleteMessageCardView, place: @escaping @MainActor (DeleteMessageCardView) -> NSRect) {
        screenFrame = { [weak card] in
            card.map { ViewDrawnFrame.onScreen(place($0), of: $0) } ?? .zero
        }
        super.init()
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityValue(text)
        setAccessibilityParent(card)
    }

    /// Where the card draws the text now.
    override func accessibilityFrame() -> NSRect {
        MainActor.assumeIsolated(screenFrame)
    }

    /// Enabled: an element of the app's own (no view) answers false by default, which VoiceOver reads as "dimmed".
    override func isAccessibilityEnabled() -> Bool {
        true
    }
}

/// The C68 confirmation actions use the shared native title face.
package final class SlackModalButton: AppKitConfirmationButton, PointerHoverable {
    /// The action's role in the dialog.
    nonisolated package enum Style: Sendable {
        /// Cancels the confirmation.
        case outlined
        /// Confirms deletion.
        case destructive
        /// Confirms an undoable change, in Slack's green.
        case primary
    }

    /// The action's role also controls its reach in an inactive window.
    package let style: Style
    /// Tracks the pointer only where the action can receive it.
    private let pointerHover = PointerHover(activity: .activeInActiveApp)
    /// Supplies the pointing hand for the button's native hit target.
    package let pointerHand = PointerHand()
    /// Creates a fitted cancellation, destructive or primary action.
    package init(title: String, style: Style) {
        self.style = style
        let font = FabricFont.font(size: AppKitConfirmationLayout.bodySize, weight: .bold, design: .standard)
        let outlined = style == .outlined
        super.init(title: title, font: font, outlined: outlined, focusInk: { native in
            FabricColor.resolved(.link, in: DesignAppearance(native)).color
        }) { native, state, _ in
            let appearance = DesignAppearance(native)
            let face = ContentButtonState(state)
            if outlined {
                // Slack's secondary button keeps its fill under the pointer; only a press darkens it.
                let base = FabricColor.resolved(.cardBackground, in: appearance).color
                let overlay = face == .pressed ? ContentButtonLook.fill(of: .outlined, in: face, appearance: appearance) : nil
                let fill = overlay.flatMap { base.blended(withFraction: $0.alphaComponent, of: $0.withAlphaComponent(1)) } ?? base
                return ContentButtonColours(
                    fill: fill, ink: FabricColor.resolved(.bodyText, in: appearance).color,
                    edge: FabricColor.resolved(.controlEdge, in: appearance).color)
            }
            return ContentButtonColours(
                fill: ContentButtonLook.fill(of: style == .primary ? .green : .destructive, in: face, appearance: appearance),
                ink: FabricColor.resolved(.onPrimary, in: appearance).color)
        }
        setVoiceOverLabel(title)
        pointerHover.install(on: self)
        pointerHand.install(on: self)
    }

    /// The actions belong to a live dialog.
    package required init?(coder: NSCoder) { nil }

    /// Whether the pointer can reach the button.
    package var isHovered: Bool { isHovering }

    /// Shares the native button's hover state.
    package func pointerHoverChanged(_ hovered: Bool) { setHovered(hovered) }
}
