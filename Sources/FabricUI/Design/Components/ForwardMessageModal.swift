package import AppKit
package import FabricComponents
package import FabricCore
package import FabricPresentation
internal import FabricStrings
package import FabricSync
package import FabricTextLayout
package import FabricAPI

/// What Forward…'s modal answers.
nonisolated package enum ForwardModalAnswer: Sendable, Equatable {
    /// Forward to this conversation, after the comment written, formatted as a send is (none when empty).
    case forward(RoomId, comment: FirstMessage?)
    /// The user forwarded nothing.
    case cancelled
}

/// Slack's "Forward this message" modal, drawn in the window over a `modalScrim` as Slack draws it: the heading with ✕,
/// a search field for the conversation with its results under it, a comment box, the message's card (its sender, time,
/// where it was sent and its body as the transcript draws it), then Copy Link and Forward.
///
/// The search field starts with focus and the available conversations. ↑ and ↓ move the highlight and
/// Return or a click chooses it, which shows it as a chip in the field. Backspace in the empty field removes the chip.
/// Forward waits for a conversation; Return in the field or the comment box forwards once there is one (Shift-Return
/// starts a new line in the comment). Escape closes the results, then the modal; ✕ and a click on the scrim cancel.
///
/// ```swift
/// ForwardMessageModal.show(recipients, subject: subject, in: window) { answer in … }
/// ```
@MainActor
package final class ForwardMessageModal {
    /// The modal showing in each window.
    private static var shown: [ObjectIdentifier: ForwardMessageModal] = [:]

    /// The dimmed window behind the card.
    package let scrim: ModalScrimView
    package let card: ForwardMessageCardView
    private weak var window: NSWindow?
    /// The keyboard monitor.
    private var monitor: Any?
    /// Hears the answer, once.
    private var answer: ((ForwardModalAnswer) -> Void)?
    /// The responder that had the keyboard before the modal took it, given back when it closes.
    private weak var previousResponder: NSResponder?
    /// Whether the modal still shows.
    package private(set) var isShown = false

    private init(recipients: [ForwardRecipient], subject: ForwardSubject, window: NSWindow, answer: @escaping (ForwardModalAnswer) -> Void) {
        scrim = ModalScrimView()
        card = ForwardMessageCardView(recipients: recipients, subject: subject)
        self.window = window
        self.answer = answer
    }

    /// The modal showing in `window`, if one shows.
    package static func showing(in window: NSWindow?) -> ForwardMessageModal? {
        window.flatMap { shown[ObjectIdentifier($0)] }
    }

    /// Shows the modal offering `recipients` for `subject` centred over `window`'s content. Nil without a content view.
    @discardableResult
    package static func show(
        _ recipients: [ForwardRecipient], subject: ForwardSubject, in window: NSWindow, answer: @escaping (ForwardModalAnswer) -> Void
    ) -> ForwardMessageModal? {
        guard let content = window.contentView else {
            return nil
        }
        showing(in: window)?.close(.cancelled)
        let modal = ForwardMessageModal(recipients: recipients, subject: subject, window: window, answer: answer)
        modal.scrim.frame = content.bounds
        modal.scrim.autoresizingMask = [.width, .height]
        content.addSubview(modal.scrim, positioned: .above, relativeTo: nil)
        modal.isShown = true
        modal.scrim.addSubview(modal.card)
        modal.scrim.onResize = { [weak modal] in modal?.place() }
        modal.card.onAnswer = { [weak modal] answer in modal?.close(answer) }
        modal.card.onHeightChange = { [weak modal] in modal?.place(keepingTop: true) }
        modal.scrim.onClick = { [weak modal] in modal?.close(.cancelled) }
        modal.place()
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
        modal.card.comment?.composer.window = window
        modal.previousResponder = Self.owner(of: window.firstResponder)
        window.makeFirstResponder(modal.card.search)
        modal.card.openList()
        AccessibilityNotificationIsland.post(.created, for: modal.card)
        return modal
    }

    /// Centre on open and resize. While composing, let the preview change below
    /// the comment without shifting the text or the selected recipient.
    private func place(keepingTop: Bool = false) {
        let bounds = scrim.bounds
        let width = scrim.fittedWidth(ForwardModalLayout.width)
        let margin = ForwardModalLayout.windowMargin
        // Keep the title bar clear. A short window can give the preview half the usual bottom margin.
        let available = bounds.height - margin / 2 - (keepingTop ? card.frame.minY : margin)
        let height = card.fittedHeight(within: available, width: width)
        let top = keepingTop ? card.frame.minY : max(margin, ((bounds.height - height) / 2).rounded())
        card.frame = NSRect(
            x: ((bounds.width - width) / 2).rounded(), y: top, width: width, height: height)
        card.layoutSubtreeIfNeeded()
        scrim.ringAround = card.frame
    }

    /// The responder to give the keyboard back to for `responder`: a text field's, not the field editor it edits through.
    private static func owner(of responder: NSResponder?) -> NSResponder? {
        if let editor = responder as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSResponder {
            return field
        }
        return responder
    }

    /// Takes the modal down, answering `answer`.
    package func close(_ result: ForwardModalAnswer) {
        guard isShown else {
            return
        }
        isShown = false
        card.comment?.composer.dismissSuggestions()
        scrim.removeFromSuperview()
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
        if let window {
            if Self.shown[ObjectIdentifier(window)] === self {
                Self.shown[ObjectIdentifier(window)] = nil
            }
            let gone = (previousResponder as? NSView).map { view in window.contentView.map { !view.isDescendant(of: $0) } ?? true } ?? false
            window.makeFirstResponder(gone ? nil : previousResponder)
        }
        let listener = answer
        answer = nil
        listener?(result)
    }
}

/// The modal's measures, from Slack's dialog.
nonisolated enum ForwardModalLayout {
    static let width = AppKitConfirmationLayout.width
    /// The side inset of every part.
    static let inset: CGFloat = 28
    /// The tallest the card grows.
    static let tallest: CGFloat = 640
    /// The least room kept between the card and the window's edges.
    static let windowMargin: CGFloat = 32
    /// Position of the short explanation below the heading.
    static let noticeTop: CGFloat = 52
    /// The heading's top.
    static let titleTop: CGFloat = 21
    /// The ✕ keeps its trailing margin when the window narrows.
    static func close(in width: CGFloat) -> NSRect {
        NSRect(x: width - 56, y: 20, width: 36, height: 36)
    }
    /// The buttons' band.
    static let footer: CGFloat = 84
    /// The buttons' top in their band.
    static let footerTop: CGFloat = 24
    /// The recipient stays visible when scrolling the comment and preview.
    static let fieldTop: CGFloat = 8
    /// The search field's height.
    static let fieldHeight: CGFloat = 36
    /// The gap between the parts of the scrolling part.
    static let gap: CGFloat = 16
    /// Padding around the scrolling document.
    static let documentInset: CGFloat = 8
    /// The fixed recipient area meets the document in the middle of the field-to-comment gap.
    static var recipientHeight: CGFloat { fieldTop + fieldHeight + gap - documentInset }
    static func contentWidth(in width: CGFloat) -> CGFloat { max(width - 2 * inset, 1) }
}

/// The modal's card: the heading, the scrolling search field, comment box and message, and the buttons.
@MainActor
package final class ForwardMessageCardView: FlippedProgrammaticView, NSTextFieldDelegate {
    /// The conversations offered.
    package private(set) var recipients: [ForwardRecipient]
    /// A Return before any names were shown may choose one unambiguous
    /// match. It never forwards and editing the query cancels it.
    private var chooseWhenReady = false
    /// The message forwarded.
    package private(set) var subject: ForwardSubject
    /// The conversation chosen.
    package private(set) var chosen: ForwardRecipient?
    /// The search field's box.
    package let box: ForwardRecipientBox
    /// The results under the search field.
    package let list: ForwardRecipientList
    /// The comment box; none without a composer to write in.
    package let comment: ForwardCommentBox?
    /// What the comment's composer asks of the card.
    private let commentHost = ForwardCommentHost()
    package private(set) var preview: ForwardPreviewCard
    private var needsReview = false
    package let copyLinkButton: SlackModalButton
    package let forwardButton: SlackModalButton
    /// ✕.
    package let closeButton = IconButton(
        symbol: SymbolUse(.xmark, AppKitConfirmationLayout.closeGlyphSize), tint: .quietIconGlyph, label: L10n.forwardModalClose(),
        shape: .header, hover: .pointer(.activeInActiveApp), keyLoop: .always)
    /// The preview identifies the source, but the copy is sent as a message from the forwarding user.
    private let notice = FormKit.label(
        L10n.forwardModalCopyNotice(), font: FabricFont.font(size: 13, weight: .regular, design: .standard), ink: .metaText, lines: 3)
    /// The scrolling part.
    private let scroll = NSScrollView()
    /// The scrolling part's content.
    private let content = FlippedContainerView()
    private let rule = FlippedContainerView()
    /// Hears the answer.
    var onAnswer: (ForwardModalAnswer) -> Void = { _ in }
    /// Hears the content's height change.
    var onHeightChange: () -> Void = {}

    package var search: NSTextField { box.input.field }

    /// A card offering `recipients` for `subject`.
    package init(recipients: [ForwardRecipient], subject: ForwardSubject) {
        self.recipients = recipients
        self.subject = subject
        box = ForwardRecipientBox()
        list = ForwardRecipientList(avatars: subject.avatars)
        comment = subject.comment.map { ForwardCommentBox(composer: $0.composer, formatting: $0.formatting) }
        preview = ForwardPreviewCard(subject: subject)
        preview.isHidden = recipients.isEmpty && subject.body == nil
        copyLinkButton = SlackModalButton(title: L10n.forwardModalCopyLink(), style: .outlined)
        forwardButton = SlackModalButton(title: L10n.forwardModalConfirm(), style: .primary)
        super.init(frame: NSRect(x: 0, y: 0, width: ForwardModalLayout.width, height: ForwardModalLayout.tallest))
        identifier = NSUserInterfaceItemIdentifier("fabric.forward-modal")
        wantsLayer = true
        layer?.cornerRadius = AppKitConfirmationLayout.radius
        layer?.masksToBounds = true
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.borderType = .noBorder
        scroll.documentView = content
        rule.wantsLayer = true
        if let comment { content.addSubview(comment) }
        content.addSubview(preview)
        for view in [notice, box, scroll, list, rule, copyLinkButton, forwardButton, closeButton] as [NSView] {
            addSubview(view)
        }
        list.isHidden = true
        search.delegate = self
        if let comment {
            comment.onFocus = { [weak self] focused in
                self?.box.showsHalo = !focused
                if focused { self?.closeList() }
            }
            comment.onHeightChange = { [weak self] in
                self?.needsLayout = true
                self?.onHeightChange()
            }
            commentHost.onEscape = { [weak self] in self?.escape() }
            commentHost.onMove = { [weak self] direction in
                let window = self.flatMap { FormKit.window(of: $0) }
                switch direction {
                case .forward: window?.selectNextKeyView(nil)
                case .backward: window?.selectPreviousKeyView(nil)
                }
            }
            comment.composer.host = commentHost
            comment.composer.sendsInstead = { [weak self] in self?.forward(nil) }
        }
        box.showsHalo = true
        box.input.onClick = { [weak self] in self?.openList() }
        box.input.onRemove = { [weak self] in self?.choose(nil) }
        list.onChoose = { [weak self] recipient in self?.choose(recipient) }
        observeHeight()
        forwardButton.setColours { native, state, enabled in
            let appearance = DesignAppearance(native)
            guard enabled else {
                return ContentButtonColours(
                    fill: FabricColor.resolved(.primaryDisabledFill, in: appearance).color,
                    ink: FabricColor.resolved(.primaryDisabledText, in: appearance).color)
            }
            return ContentButtonColours(
                fill: ContentButtonLook.fill(of: .green, in: ContentButtonState(state), appearance: appearance),
                ink: FabricColor.resolved(.onPrimary, in: appearance).color)
        }
        forwardButton.isEnabled = false
        forwardButton.target = self
        forwardButton.action = #selector(forward(_:))
        copyLinkButton.target = self
        copyLinkButton.action = #selector(copyLink(_:))
        copyLinkButton.isHidden = subject.copyLink == nil
        closeButton.target = self
        closeButton.action = #selector(cancel(_:))
        linkControls()
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilitySubrole(.dialog)
        setAccessibilityLabel(title)
        setAccessibilityModal(true)
    }

    private func linkControls() {
        let loop: [NSView] = [search, comment?.composer.textView, copyLinkButton, forwardButton, closeButton].compactMap(\.self).filter { !$0.isHidden }
        for (index, view) in loop.enumerated() {
            KeyViewLinkIsland.link(view, to: loop[(index + 1) % loop.count])
        }
    }

    /// The heading: Slack's private wording for a direct or invite-only conversation.
    package var title: String {
        subject.isPrivate ? L10n.forwardModalPrivateTitle() : L10n.forwardModalTitle()
    }

    /// The heading's font.
    private static var titleFont: NSFont { FabricFont.font(size: AppKitConfirmationLayout.headingSize, weight: .black, design: .standard) }

    private func observeHeight() {
        preview.body?.onHeightChange = { [weak self] in
            self?.needsLayout = true
            self?.onHeightChange()
        }
    }

    /// Populate the original field in place. Never replace the editor or
    /// re-focus it when the user has already moved on to the comment.
    package func offer(_ choices: [ForwardRecipient], message: ForwardSubject) {
        guard recipients.isEmpty, !choices.isEmpty else { return }
        recipients = choices
        if let before = subject.body, let after = message.body, !before.showsSameCopy(as: after) {
            refreshMessage(message)
        } else {
            replacePreview(message)
        }
        setAccessibilityLabel(title)
        needsDisplay = true
        if chooseWhenReady {
            let matches = ForwardRecipientSearch.matching(search.stringValue, in: choices)
            if matches.count == 1 { choose(matches[0]) }
            else if search.currentEditor() != nil { openList() }
        } else if search.currentEditor() != nil { openList() }
        chooseWhenReady = false
        needsLayout = true
        onHeightChange()
    }

    private func replacePreview(_ updated: ForwardSubject?) {
        preview.removeFromSuperview()
        if let updated {
            subject = updated
            preview = ForwardPreviewCard(subject: updated)
            content.addSubview(preview)
            observeHeight()
        } else {
            preview.isHidden = true
        }
        copyLinkButton.isHidden = updated?.copyLink == nil
        linkControls()
        updateAction()
    }

    /// Replace only the message. A correction never takes the recipient, the
    /// comment or its selection away, and a press already underway cannot send it.
    package func refreshMessage(_ updated: ForwardSubject?) {
        replacePreview(updated)
        needsReview = updated != nil
        let text = needsReview ? L10n.forwardModalChanged() : L10n.forwardModalUnavailable()
        notice.stringValue = text
        notice.textColor = FabricColor.color(.bodyText)
        forwardButton.title = needsReview ? L10n.forwardModalReview() : L10n.forwardModalConfirm()
        needsLayout = true
        onHeightChange()
        SystemAccessibilityPoster().announce(text, priority: .medium, from: notice)
    }

    private func updateAction() {
        forwardButton.isEnabled = !preview.isHidden && chosen != nil && search.stringValue.isEmpty
    }

    /// The comment box and message scroll together between the fixed recipient and actions.
    private func contentHeight(for width: CGFloat) -> CGFloat {
        2 * ForwardModalLayout.documentInset + commentSpace + (preview.isHidden ? 0 : preview.height(for: width))
    }

    /// The comment box's height and the gap under it; nothing without one.
    private var commentSpace: CGFloat {
        comment.map { $0.height + ForwardModalLayout.gap } ?? 0
    }

    /// The card's height within `room`: its content's, no taller than Slack's.
    package func fittedHeight(within room: CGFloat, width: CGFloat) -> CGFloat {
        if recipients.isEmpty, preview.isHidden { return min(ForwardModalLayout.tallest, room) }
        let inner = ForwardModalLayout.contentWidth(in: width)
        let bands = headerHeight(for: inner) + ForwardModalLayout.recipientHeight + ForwardModalLayout.footer
        let natural = bands + contentHeight(for: inner)
        return max(min(natural, ForwardModalLayout.tallest, room), bands + ForwardModalLayout.fieldHeight)
    }

    /// Include the copy notice in both the measured height and the scrolling region's top.
    private func headerHeight(for width: CGFloat) -> CGFloat {
        let height = ceil(notice.sizeThatFits(NSSize(width: width, height: .greatestFiniteMagnitude)).height)
        return ForwardModalLayout.noticeTop + height + 8
    }

    /// Places the parts.
    package override func layout() {
        super.layout()
        let inset = ForwardModalLayout.inset
        let width = ForwardModalLayout.contentWidth(in: bounds.width)
        closeButton.frame = ForwardModalLayout.close(in: bounds.width)
        let header = headerHeight(for: width)
        let top = ForwardModalLayout.noticeTop
        notice.frame = NSRect(x: inset, y: top, width: width, height: header - top - 8)
        // Prioritize the text being sent. Reduce the button padding, then the space in the comment
        // box, then the gaps around the fields before scrolling the preview under the footer.
        let previewHeight = preview.isHidden ? 0 : preview.height(for: width)
        let room = bounds.height - header - ForwardModalLayout.recipientHeight - ForwardModalLayout.footer
        let wanted = 2 * ForwardModalLayout.documentInset + commentSpace + min(previewHeight, ForwardPreviewCard.twoLines)
        let shortage = max(0, wanted - room)
        let trim = min(shortage, ForwardModalLayout.footerTop)
        let reduce = min(shortage - trim, comment?.spareHeight ?? 0)
        let tighten = min((shortage - trim - reduce) / 2, ForwardModalLayout.fieldTop)
        let documentTop = header + ForwardModalLayout.recipientHeight - tighten
        let footerTop = bounds.height - ForwardModalLayout.footer + trim
        scroll.frame = NSRect(x: 0, y: documentTop, width: bounds.width, height: max(footerTop - documentTop, 0))
        rule.frame = NSRect(x: 0, y: footerTop, width: bounds.width, height: 1)
        rule.layer?.backgroundColor = FabricColor.resolved(.threadsCardEdge, in: DesignAppearance(effectiveAppearance)).color.cgColor
        let buttons = footerTop + ForwardModalLayout.footerTop - floor(trim / 2)
        let copy = copyLinkButton.intrinsicContentSize
        copyLinkButton.frame = NSRect(x: inset, y: buttons, width: copy.width, height: copy.height)
        let send = forwardButton.intrinsicContentSize
        forwardButton.frame = NSRect(x: inset + width - send.width, y: buttons, width: send.width, height: send.height)
        let halo = ComposerFieldMetrics.halo
        let face = NSRect(x: inset, y: header + ForwardModalLayout.fieldTop - tighten, width: width, height: ForwardModalLayout.fieldHeight)
        box.frame = face.insetBy(dx: -halo, dy: -halo)
        let commentTop = ForwardModalLayout.documentInset
        comment?.frame = NSRect(x: inset, y: commentTop, width: width, height: (comment?.height ?? 0) - reduce)
        let previewTop = commentTop + commentSpace - reduce - (comment == nil ? 0 : tighten)
        preview.frame = NSRect(x: inset, y: previewTop, width: width, height: previewHeight)
        content.frame = NSRect(x: 0, y: 0, width: bounds.width, height: preview.frame.maxY + ForwardModalLayout.documentInset)
        // Keep both the focus ring and the source visible while choosing.
        // The comment and the suggestions share the space between them.
        let end = comment == nil ? footerTop - 4 : min(footerTop - 4, documentTop + previewTop - 3)
        list.frame = list.frame(under: face, endingBy: end)
    }

    /// Draws the card and its heading.
    package override func draw(_ dirtyRect: NSRect) {
        FabricColor.color(.cardBackground).setFill()
        bounds.fill()
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.titleFont, .foregroundColor: FabricColor.color(.nameText)]
        (title as NSString).draw(at: NSPoint(x: ForwardModalLayout.inset, y: ForwardModalLayout.titleTop), withAttributes: attributes)
    }

    /// The card takes its own clicks, so a click on it never reaches the scrim.
    package override func mouseDown(with event: NSEvent) { closeList() }

    /// The modal's own keys, before the responder: Escape closes the results, then the modal; Return presses a button
    /// that has the keyboard. Every other key goes to the part with the keyboard.
    package func key(_ event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command) {
            return false
        }
        switch event.keyCode {
        case 53:
            if let composer = comment?.composer, composer.popupVisibility == .visible || composer.emojiPicker != nil || composer.textView.hasMarkedText() {
                return false
            }
            escape()
            return true
        case 36, 76:
            let responder = FormKit.window(of: self)?.firstResponder
            let focused: NSButton? = [copyLinkButton, forwardButton, closeButton].first { $0 === responder }
            guard let focused else { return false }
            focused.performClick(nil)
            return true
        default:
            return false
        }
    }

    /// Escape: closes the results, or the modal when none show.
    func escape() {
        if !list.isHidden {
            search.stringValue = ""
            updateAction()
            closeList()
        } else {
            onAnswer(.cancelled)
        }
    }

    /// Reopening the picker starts on the chosen conversation. A new query starts at its first match.
    fileprivate func openList() {
        guard !recipients.isEmpty else { return }
        let found = ForwardRecipientSearch.matching(search.stringValue, in: recipients)
        let selection = search.stringValue.isEmpty ? chosen?.room : nil
        list.show(found, keeping: selection)
        list.isHidden = false
        updateAction()
        scroll.contentView.scroll(to: .zero)
        needsLayout = true
        if selection != nil {
            layoutSubtreeIfNeeded()
            list.moveHighlight(0)
        }
    }

    /// Hides the results.
    private func closeList() {
        list.isHidden = true
    }

    /// Shows `recipient` as the field's chip (none: removes it), and lets Forward act once there is one.
    private func choose(_ recipient: ForwardRecipient?) {
        chosen = recipient
        box.input.show(recipient, avatars: subject.avatars)
        search.stringValue = ""
        if recipient == nil { openList() } else { closeList() }
        updateAction()
        if recipient != nil, let comment {
            FormKit.window(of: self)?.makeFirstResponder(comment.composer.textView)
        } else {
            FormKit.window(of: self)?.makeFirstResponder(search)
        }
    }

    /// The search text changed: the results follow it.
    package func controlTextDidChange(_ obj: Notification) {
        chooseWhenReady = false
        openList()
    }

    /// The search field's keys: ↑ and ↓ move the highlight, Return chooses it (or forwards with no results open),
    /// Escape closes the results then the modal, Backspace in the empty field removes the chip.
    package func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)):
            if list.isHidden { openList() } else { list.moveHighlight(1) }
            return true
        case #selector(NSResponder.moveUp(_:)):
            if !list.isHidden { list.moveHighlight(-1) }
            return true
        case #selector(NSResponder.insertNewline(_:)):
            if recipients.isEmpty {
                chooseWhenReady = !search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !textView.hasMarkedText()
                if chooseWhenReady, let comment { FormKit.window(of: self)?.makeFirstResponder(comment.composer.textView) }
            } else if !list.isHidden {
                if let current = list.current { choose(current) }
            } else if !search.stringValue.isEmpty {
                openList()
            } else if chosen != nil {
                forward(nil)
            }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            escape()
            return true
        case #selector(NSResponder.deleteBackward(_:)):
            guard textView.string.isEmpty, chosen != nil else { return false }
            choose(nil)
            return true
        default:
            return false
        }
    }

    /// Forward was pressed.
    @objc func forward(_ sender: Any?) {
        guard !recipients.isEmpty, !preview.isHidden else { return }
        // A partial recipient search cannot silently send to the previously selected room.
        guard let chosen, search.stringValue.isEmpty else {
            FormKit.window(of: self)?.makeFirstResponder(search)
            openList()
            return
        }
        if needsReview {
            needsReview = false
            closeList()
            forwardButton.title = L10n.forwardModalConfirm()
            notice.stringValue = L10n.forwardModalCopyNotice()
            notice.textColor = FabricColor.color(.metaText)
            needsLayout = true
            onHeightChange()
            content.scrollToVisible(NSRect(x: preview.frame.minX, y: preview.frame.minY, width: 1, height: min(scroll.contentSize.height, preview.frame.height)))
            SystemAccessibilityPoster().moveScreenReader(to: preview)
            return
        }
        onAnswer(.forward(chosen.room, comment: comment?.composer.writtenMessage()))
    }

    /// Copy Link was pressed: the link is copied and the modal stays.
    @objc private func copyLink(_ sender: Any?) {
        if !preview.isHidden { subject.copyLink?() }
    }

    /// ✕ was pressed.
    @objc private func cancel(_ sender: Any?) {
        onAnswer(.cancelled)
    }
}

/// The search field's box: Slack's dialog field with its focus halo, holding the chosen conversation's chip and the
/// text being typed.
@MainActor
package final class ForwardRecipientBox: RecipientFieldChrome {
    /// The chip and text.
    package let input = ForwardRecipientInput()

    /// An empty box.
    init() {
        super.init(
            input: input, minimumHeight: ForwardModalLayout.fieldHeight + 2 * ComposerFieldMetrics.halo,
            palette: { focused in (FabricColor.color(.cardBackground), FabricColor.color(focused ? .link : .dialogFieldEdge)) },
            haloInk: { FabricColor.color(.link).withAlphaComponent(SlackFocus.haloOpacity) })
        translatesAutoresizingMaskIntoConstraints = true
    }
}

/// The inside of the search field's box: the chosen conversation's chip, then the text being typed.
@MainActor
package final class ForwardRecipientInput: FlippedProgrammaticView {
    /// The text being typed.
    package let field = NSTextField(string: "")
    /// The chosen conversation's chip.
    package private(set) var chip: ForwardRecipientChip?
    /// Hears a click in the box.
    var onClick: () -> Void = {}
    /// Hears the chip's Remove.
    var onRemove: () -> Void = {}

    /// An empty input.
    init() {
        super.init(frame: .zero)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = FabricFont.font(size: AppKitConfirmationLayout.bodySize, weight: .regular, design: .standard)
        field.textColor = FabricColor.color(.nameText)
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.setVoiceOverLabel(L10n.forwardModalSearch())
        showPlaceholder(true)
        addSubview(field)
    }

    /// Shows Slack's placeholder while no conversation is chosen.
    private func showPlaceholder(_ shown: Bool) {
        field.placeholderAttributedString = NSAttributedString(
            string: shown ? L10n.forwardModalSearch() : "",
            attributes: [.font: field.font as Any, .foregroundColor: FabricColor.color(.directoryPlaceholder)])
    }

    /// Shows `recipient`'s chip, or none.
    func show(_ recipient: ForwardRecipient?, avatars: (any RoomAvatarImages)?) {
        chip?.removeFromSuperview()
        chip = recipient.map { ForwardRecipientChip($0, avatars: avatars) }
        if let chip {
            chip.onRemove = { [weak self] in self?.onRemove() }
            chip.onClick = { [weak self] in self?.openPicker() }
            addSubview(chip)
        }
        showPlaceholder(recipient == nil)
        needsLayout = true
    }

    /// The chip at the leading edge, the text after it.
    package override func layout() {
        super.layout()
        var x = ForwardRecipientInput.textInset
        if let chip {
            // Preserve room to see another search while a long recipient name is selected.
            let available = max(bounds.width - 2 * Self.chipInset - Self.textInset - 96, 0)
            let size = chip.size(fitting: available)
            chip.frame = NSRect(x: Self.chipInset, y: ((bounds.height - size.height) / 2).rounded(), width: min(size.width, available), height: size.height)
            x = chip.frame.maxX + ForwardRecipientInput.chipInset
        }
        let height = field.intrinsicContentSize.height
        field.frame = NSRect(x: x, y: ((bounds.height - height) / 2).rounded(), width: max(bounds.width - x - ForwardRecipientInput.textInset, 0), height: height)
    }

    /// The text's inset from the box's edge.
    private static let textInset: CGFloat = 11
    /// The chip's inset from the box's edge.
    private static let chipInset: CGFloat = 8

    /// The empty field's editor fills most of the box. A click there should reopen
    /// the picker just like a click on the padding, without taking clicks from a chip.
    package override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if field.stringValue.isEmpty, hit === field || hit.isDescendant(of: field) { return self }
        return hit
    }

    /// A click in the box opens the results and gives the field the keyboard.
    package override func mouseDown(with event: NSEvent) { openPicker() }

    private func openPicker() {
        FormKit.window(of: self)?.makeFirstResponder(field)
        onClick()
    }
}

/// Keep the distinguishing address visible before spending the last few points on a shared name.
/// Only visible rows and the selected chip measure text, never the whole directory.
@MainActor
private struct ForwardRecipientTitle {
    let full: NSAttributedString
    private let alternatives: [NSAttributedString]

    init(_ recipient: ForwardRecipient, chip: Bool) {
        let font = FabricFont.font(size: AppKitConfirmationLayout.bodySize, weight: .bold, design: .standard)
        let regular = FabricFont.font(size: AppKitConfirmationLayout.bodySize, weight: .regular, design: .standard)
        let name = recipient.own && !chip ? L10n.composerMentionOwnName(name: UserText(recipient.name)) : recipient.name
        func title(_ identity: String?, includeName: Bool = true) -> NSAttributedString {
            let result = NSMutableAttributedString(
                string: includeName ? name : "", attributes: [.font: font, .foregroundColor: FabricColor.color(.nameText)])
            if let identity {
                let separator = includeName ? (chip ? " · " : "  ") : ""
                result.append(NSAttributedString(
                    string: separator + identity,
                    attributes: [.font: chip ? font : regular, .foregroundColor: FabricColor.color(chip ? .nameText : .headerSecondary)]))
            }
            if !chip, let presence = recipient.presence { result.append(PresenceDot.text(presence, after: font)) }
            return result
        }
        full = title(recipient.identity?.full)
        if let identity = recipient.identity {
            var forms = [identity.full]
            if identity.text != identity.full { forms.append(identity.text) }
            if identity.compact != identity.text { forms.append(identity.compact) }
            alternatives = forms.dropFirst().map { title($0) } + forms.map { title($0, includeName: false) }
        } else {
            alternatives = []
        }
    }

    var spoken: String { full.string.replacingOccurrences(of: "\u{FFFC}", with: "") }

    func fitting(_ width: CGFloat) -> NSAttributedString {
        // NSTextField reserves two points of padding at each edge.
        guard !alternatives.isEmpty, ceil(full.size().width) + 4 > width else { return full }
        return alternatives.first { ceil($0.size().width) + 4 <= width } ?? alternatives.last ?? full
    }
}

/// The chosen conversation's chip, as Slack's: its avatar or glyph, its name in bold and ✕.
@MainActor
package final class ForwardRecipientChip: RecipientTokenView {
    static let height: CGFloat = 28
    private let title: ForwardRecipientTitle
    private static let maximumTitleWidth: CGFloat = 320

    /// The chip of `recipient`, its person's picture read from `avatars`.
    init(_ recipient: ForwardRecipient, avatars: (any RoomAvatarImages)?) {
        let leading = ForwardRecipientRow.face(of: recipient, side: Self.height - 2, glyph: 16, avatars: avatars)
        let person: Bool = if case .person = recipient.face { true } else { false }
        title = ForwardRecipientTitle(recipient, chip: true)
        let font = FabricFont.font(size: AppKitConfirmationLayout.bodySize, weight: .bold, design: .standard)
        super.init(
            title: title.spoken, spokenName: title.spoken, help: recipient.identity == nil ? nil : title.spoken,
            font: font, ink: FabricColor.color(.nameText),
            leading: leading, flushLeading: person,
            removeImage: FabricSymbol.image(SymbolUse(.xmark, 15, .regular)), removeLabel: L10n.recipientRemove(name: UserText(title.spoken)),
            maximumTitleWidth: Self.maximumTitleWidth, height: Self.height
        ) {
            (FabricColor.color(.mentionOtherFill), nil)
        }
        titleField.hideFromVoiceOver()
        translatesAutoresizingMaskIntoConstraints = true
    }

    func size(fitting width: CGFloat) -> NSSize {
        let fixed = fittingSize.width - titleField.fittingSize.width
        let visible = title.fitting(min(Self.maximumTitleWidth, width - fixed)).string
        if titleField.stringValue != visible { titleField.stringValue = visible }
        return fittingSize
    }
}

/// The results under the search field, as Slack's: the conversations the text finds, 32 pt rows each with its avatar
/// or glyph and its name, the highlighted one with Slack's "Enter" keycap; about seven show, the rest scroll.
@MainActor
package final class ForwardRecipientList: RecipientSuggestionsSurface {
    /// The results shown.
    package private(set) var shown: [ForwardRecipient] = []
    /// The highlighted result.
    package private(set) var highlighted = 0
    /// Only the visible results and their immediate neighbours need views or avatar requests.
    package private(set) var rows: [Int: ForwardRecipientRow] = [:]
    private var scrollObservation: NotificationObservation?
    /// Hears a row chosen.
    var onChoose: (ForwardRecipient) -> Void = { _ in }
    /// Keep a failed recipient search distinct from a closed menu.
    private let empty = FormKit.label(L10n.searchNoResults(), font: FabricFont.font(.messageBody), ink: .metaText)
    /// Find a DM can still search the account's message history on a miss.
    var emptyAction: NSButton? {
        didSet {
            oldValue?.removeFromSuperview()
            if let emptyAction { addSubview(emptyAction) }
            needsLayout = true
        }
    }
    private let scroll = NSScrollView()
    private let rowColumn = FlippedContainerView()
    /// Where the people's pictures come from.
    private let avatars: (any RoomAvatarImages)?

    static let rowHeight: CGFloat = 32
    /// The space above the first row.
    private static let top: CGFloat = 12.5
    /// The space under the last visible row.
    private static let bottom: CGFloat = 12
    /// Clearance below the recipient field's focus ring.
    private static let fieldGap: CGFloat = 6

    /// An empty panel, with people's pictures read from `avatars`.
    init(avatars: (any RoomAvatarImages)?) {
        self.avatars = avatars
        super.init(palette: { (FabricColor.color(.cardBackground), FabricColor.color(.hairline)) }) { appearance in
            CardShadow.shadows(in: DesignAppearance(appearance)).last.map { ($0.colour.color, $0.blur, $0.offsetY) }
        }
        translatesAutoresizingMaskIntoConstraints = true
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = rowColumn
        addSubview(scroll)
        addSubview(empty)
        scroll.contentView.postsBoundsChangedNotifications = true
        scrollObservation = NotificationObservation(
            center: .default, names: [NSView.boundsDidChangeNotification], object: scroll.contentView, delivery: .duringPost
        ) { [weak self] in
            self?.displayRows()
        }
    }

    /// A live inbox update can move a conversation to the top while its picker is open.
    /// Keep existing targets in place, update their details and append fresh matches.
    func refresh(_ matches: [ForwardRecipient]) {
        guard matches != shown else { return }
        let positions = Dictionary(uniqueKeysWithValues: shown.enumerated().map { ($0.element.room, $0.offset) })
        let stable = matches.sorted { positions[$0.room, default: Int.max] < positions[$1.room, default: Int.max] }
        if stable != shown { show(stable, keeping: current?.room) }
    }

    /// Each new query starts at the first match. A refresh keeps the current conversation.
    func show(_ recipients: [ForwardRecipient], keeping selection: RoomId? = nil) {
        shown = recipients
        empty.isHidden = !recipients.isEmpty
        scroll.isHidden = recipients.isEmpty
        let keptIndex = selection.flatMap { room in recipients.firstIndex(where: { $0.room == room }) }
        highlighted = keptIndex ?? 0
        if keptIndex == nil { scroll.contentView.scroll(to: .zero) }
        needsLayout = true
    }

    /// The highlighted result.
    var current: ForwardRecipient? {
        shown.indices.contains(highlighted) ? shown[highlighted] : nil
    }

    /// Moves the highlight by `step`, wrapping, and scrolls it into view.
    func moveHighlight(_ step: Int) {
        guard !shown.isEmpty else { return }
        highlight((highlighted + step + shown.count) % shown.count, reveal: true)
    }

    /// Highlights row `index`, scrolled into view when `reveal`.
    private func highlight(_ index: Int, reveal: Bool) {
        guard shown.indices.contains(index), index != highlighted || reveal else { return }
        rows[highlighted]?.isHighlighted = false
        highlighted = index
        rows[index]?.isHighlighted = true
        if reveal {
            // Up can arrive in the same turn as the first letter, before the first layout.
            layoutSubtreeIfNeeded()
            rowColumn.scrollToVisible(rowFrame(index))
        }
    }

    private func rowFrame(_ index: Int) -> NSRect {
        NSRect(x: 0, y: CGFloat(index) * Self.rowHeight, width: bounds.width, height: Self.rowHeight)
    }

    private func displayRows() {
        let viewport = scroll.contentView.bounds
        let start = max(0, Int(floor(viewport.minY / Self.rowHeight)) - 1)
        let end = min(shown.count, Int(ceil(viewport.maxY / Self.rowHeight)) + 1)
        let visible = start..<max(start, end)
        for (index, row) in rows where !visible.contains(index) || row.recipient != shown[index] {
            row.removeFromSuperview()
            rows[index] = nil
        }
        for index in visible {
            if rows[index] == nil {
                let recipient = shown[index]
                let row = ForwardRecipientRow(recipient, avatars: avatars)
                row.pressed = { [weak self] in
                    guard let self, shown.indices.contains(index), shown[index] == recipient else { return }
                    onChoose(recipient)
                }
                row.onHover = { [weak self] in self?.highlight(index, reveal: false) }
                rows[index] = row
                rowColumn.addSubview(row)
            }
            rows[index]?.isHighlighted = index == highlighted
            rows[index]?.frame = rowFrame(index)
        }
    }

    /// The panel's frame for a field whose face is `face`, in the same coordinates.
    func frame(under face: NSRect, endingBy limit: CGFloat) -> NSRect {
        let overhang = RecipientSuggestionsSurface.overhang
        let top = face.maxY + Self.fieldGap
        return NSRect(x: face.minX - overhang, y: top, width: face.width + 2 * overhang, height: panelHeight(available: limit - top))
    }

    /// Fit up to seven whole rows, including after a resize. Neither edge should bisect a name.
    func panelHeight(available: CGFloat) -> CGFloat {
        let space = Self.top + Self.bottom
        let visible = min(7, max(1, CGFloat(shown.count)), max(1, floor((available - space) / Self.rowHeight)))
        return max(0, min(available, visible * Self.rowHeight + space))
    }

    /// Lays the rows out.
    package override func layout() {
        super.layout()
        let textHeight = empty.intrinsicContentSize.height
        var emptyWidth = max(bounds.width - 32, 0)
        if let action = emptyAction {
            action.isHidden = !shown.isEmpty
            let width = min(action.intrinsicContentSize.width, max(0, emptyWidth - empty.intrinsicContentSize.width - 8))
            action.frame = NSRect(x: bounds.width - 16 - width, y: ((bounds.height - 28) / 2).rounded(), width: width, height: 28)
            emptyWidth -= width + 8
        }
        empty.frame = NSRect(x: 16, y: ((bounds.height - textHeight) / 2).rounded(), width: max(0, emptyWidth), height: textHeight)
        scroll.frame = NSRect(x: 0, y: Self.top, width: bounds.width, height: max(bounds.height - Self.top - Self.bottom, 0))
        rowColumn.frame = NSRect(x: 0, y: 0, width: bounds.width, height: CGFloat(shown.count) * Self.rowHeight)
        displayRows()
    }
}

/// One result: the conversation's avatar or glyph and its name in bold; highlighted, Slack's lighter fill and the
/// "Enter" keycap at the trailing edge.
@MainActor
package final class ForwardRecipientRow: SearchSuggestionControl {
    /// The conversation.
    package let recipient: ForwardRecipient
    /// The avatar or glyph.
    private let face: NSView
    /// The name.
    private let name: NSTextField
    private let title: ForwardRecipientTitle
    package var isHighlighted = false {
        didSet {
            if isHighlighted != oldValue {
                keycap.isHidden = !isHighlighted
                needsDisplay = true
            }
        }
    }
    /// Slack's "Enter" keycap on the highlighted row.
    private let keycap = EnterKeycapView(
        title: L10n.forwardModalEnter(), font: FabricFont.font(size: AppKitConfirmationLayout.bodySize, weight: .regular, design: .standard), height: 22,
        padding: 6)
    /// Hears the pointer arrive.
    var onHover: () -> Void = {}

    /// The face's centre from the leading edge.
    private static let faceCentre: CGFloat = 33
    /// The name's leading edge.
    private static let nameLeading: CGFloat = 50.5
    /// The keycap's trailing inset.
    private static let keyTrailing: CGFloat = 39
    static let faceSide: CGFloat = 20

    /// The row of `recipient`, its person's picture read from `avatars`.
    init(_ recipient: ForwardRecipient, avatars: (any RoomAvatarImages)?) {
        self.recipient = recipient
        face = Self.face(of: recipient, side: Self.faceSide, glyph: 18, avatars: avatars)
        title = ForwardRecipientTitle(recipient, chip: false)
        name = NSTextField(labelWithAttributedString: title.full)
        name.maximumNumberOfLines = 1
        name.lineBreakMode = .byTruncatingTail
        name.setAccessibilityLabel(title.spoken)
        super.init(frame: .zero)
        face.translatesAutoresizingMaskIntoConstraints = true
        addSubview(face)
        addSubview(name)
        keycap.colours = (FabricColor.color(.threadsField), FabricColor.color(.bodyText), nil)
        keycap.isHidden = true
        addSubview(keycap)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title.spoken)
        if recipient.identity != nil { toolTip = title.spoken }
    }

    /// The avatar of `recipient`'s person, or its room's # or lock, `side` wide; the glyph `glyph` points.
    static func face(of recipient: ForwardRecipient, side: CGFloat, glyph: CGFloat, avatars: (any RoomAvatarImages)?) -> NSView {
        let view: NSView
        switch recipient.face {
        case .person(let user, let photo):
            let avatar = AvatarView(side: side, surface: .card)
            avatar.show(person: user, photo: photo, in: recipient.room, from: avatars)
            view = avatar
        case .room(let access):
            let image = NSImageView()
            image.image = FabricSymbol.image(SymbolUse(access.sidebarSymbol, glyph, .regular))
            image.contentTintColor = FabricColor.color(.nameText)
            image.imageScaling = .scaleNone
            view = image
        }
        view.hideFromVoiceOver()
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([view.widthAnchor.constraint(equalToConstant: side), view.heightAnchor.constraint(equalToConstant: side)])
        return view
    }

    /// The face, then the name, short of the keycap.
    package override func layout() {
        super.layout()
        let side = Self.faceSide
        face.frame = NSRect(x: Self.faceCentre - side / 2, y: (bounds.height - side) / 2, width: side, height: side)
        let keyWidth = keycap.width + Self.keyTrailing + 8
        let width = max(bounds.width - Self.nameLeading - keyWidth, 0)
        let visible = title.fitting(width)
        if name.stringValue != visible.string { name.attributedStringValue = visible }
        let height = name.intrinsicContentSize.height
        keycap.frame = NSRect(
            x: bounds.width - Self.keyTrailing - keycap.width, y: ((bounds.height - keycap.height) / 2).rounded(), width: keycap.width, height: keycap.height)
        name.frame = NSRect(x: Self.nameLeading, y: ((bounds.height - height) / 2).rounded(), width: width, height: height)
    }

    /// The picture, label and keycap form one continuous target.
    package override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    package override func draw(_ dirtyRect: NSRect) {
        guard held || isHighlighted else { return }
        FabricColor.color(held ? .suggestionPressed : .cardHighlight).setFill()
        bounds.fill()
    }

    /// The pointer moved in: the highlight follows it.
    package override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow], owner: self))
    }

    /// The highlight follows the pointer.
    package override func mouseEntered(with event: NSEvent) {
        guard bounds.intersection(visibleRect).contains(convert(event.locationInWindow, from: nil)) else { return }
        onHover()
    }

    /// A keyboard move may have changed the highlight while the pointer stayed inside this row.
    package override func mouseMoved(with event: NSEvent) { mouseEntered(with: event) }
}

/// The comment box, Slack's: the message box's formatting bar along its top, the comment in the composer's own editor,
/// and Aa, Emoji and Mention along its bottom, in a filled box whose edge turns `link` while the comment has the keyboard.
@MainActor
package final class ForwardCommentBox: FlippedProgrammaticView {
    /// The composer the comment is written in.
    package let composer: ComposerController
    /// The app's formatting choice, which Aa shows or hides the bar of.
    package let formatting: ComposerFormattingPreference
    package private(set) lazy var formattingRow = ComposerFormattingRow(
        target: self, action: #selector(formatCell(_:)), paragraphAction: #selector(paragraphStyleChosen(_:)), style: Self.barStyle)
    /// Aa: shows or hides the bar, underlined while it shows.
    package let formattingButton = IconButton(
        image: IconOutline.formatting.image(), tint: .iconButtonGlyph, label: L10n.composerFormatting(), tooltip: L10n.composerHideFormatting(),
        shape: .composer)
    /// Emoji: opens the emoji picker from its cell.
    package let emojiButton = IconButton(image: IconOutline.emoji.image(), tint: .iconButtonGlyph, label: L10n.composerEmoji(), shape: .composer)
    /// Mention: starts an `@` at the caret.
    package let mentionButton = IconButton(
        image: IconOutline.mention.image(), tint: .iconButtonGlyph, label: L10n.composerMention(), shape: .composer)
    private let scroll = NSScrollView()
    /// "Add a message, if you'd like." while the comment is empty.
    private let placeholder = ComposerPlaceholderLabel.overlay()
    /// Hears the comment take or give up the keyboard.
    var onFocus: (Bool) -> Void = { _ in }
    /// Hears the box's height change, as Aa shows or hides the bar.
    var onHeightChange: () -> Void = {}
    /// Whether the comment has the keyboard.
    private(set) var focused = false

    /// The text area's height under the bar.
    private static let textHeight: CGFloat = 83.5
    /// The row of Aa, Emoji and Mention.
    private static let toolRowHeight = ComposerToolbarMetrics.height
    private static let toolTop: CGFloat = 6
    /// The bar on the box's own fill, as Slack's comment box draws it.
    private static let barStyle: ComposerFormattingRow.Style = {
        let bar = ComposerFormattingRow.Style.bar
        return ComposerFormattingRow.Style(
            formats: bar.formats, groupStarts: bar.groupStarts, leading: bar.leading, cell: bar.cell, gap: bar.gap, ruleGap: bar.ruleGap, band: nil,
            pressed: bar.pressed, glyphScale: bar.glyphScale, paragraphAt: bar.paragraphAt)
    }()

    /// A box writing in `composer`, its bar following `formatting`.
    init(composer: ComposerController, formatting: ComposerFormattingPreference) {
        self.composer = composer
        self.formatting = formatting
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.borderType = .noBorder
        let text = composer.textView
        text.drawsBackground = false
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.minSize = CGSize(width: 0, height: ComposerLayout.lineHeight)
        text.maxSize = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.insertionPointColor = FabricColor.color(.composerText)
        text.setAccessibilityLabel(L10n.forwardModalComment())
        text.spelling = formatting.spelling
        scroll.documentView = text
        let font = text.typography.font(for: .plain, in: nil)
        let line = text.typography.lineHeight(of: nil)
        placeholder.attributedStringValue = ComposerAccessoryText.placeholder(
            lead: L10n.forwardModalComment(), name: nil, suffix: nil, mark: .none, font: font, ink: FabricColor.color(.directoryPlaceholder),
            baseline: ComposerTypography.centring(font, inLine: line), lineHeight: line)
        addSubview(formattingRow)
        addSubview(scroll)
        addSubview(placeholder)
        for (button, action) in [
            (formattingButton, #selector(toggleFormatting(_:))), (emojiButton, #selector(openEmoji(_:))), (mentionButton, #selector(insertMention(_:))),
        ] {
            button.target = self
            button.action = action
            addSubview(button)
        }
        text.focusChanged = { [weak self] focused in
            self?.focused = focused
            self?.refresh()
            self?.onFocus(focused)
        }
        text.contentChanged = { [weak self] in self?.refresh() }
        text.formatsChanged = { [weak self] in self?.refresh() }
        formatting.observe(self) { [weak self] in
            self?.refresh()
            self?.onHeightChange()
        }
        refresh()
    }

    /// In short windows the formatting cells can share the existing bottom toolbar.
    private var minimumHeight: CGFloat {
        ComposerLayout.textTop + 2 * composer.textView.typography.lineHeight(of: nil) + Self.toolRowHeight + ComposerFieldMetrics.edge
    }

    /// The box's height: the bar while it shows, the text area and the tools.
    package var height: CGFloat {
        (formatting.shown ? ComposerLayout.formattingBarHeight : 0) + Self.textHeight + Self.toolRowHeight + ComposerFieldMetrics.edge
    }

    /// Preserve two complete lines of comment text, including at larger type sizes.
    fileprivate var spareHeight: CGFloat {
        max(0, height - minimumHeight)
    }

    /// Places the bar, the comment and the tools.
    package override func layout() {
        super.layout()
        let width = bounds.width
        formattingRow.isHidden = !formatting.shown
        let toolRow = bounds.height - ComposerFieldMetrics.edge - Self.toolRowHeight
        let shared = formatting.shown && bounds.height < minimumHeight + ComposerLayout.formattingBarHeight
        let textTop = formatting.shown && !shared ? ComposerLayout.formattingBarHeight + ComposerLayout.textUnderBand : ComposerLayout.textTop
        let inset = ComposerLayout.textInset
        let textFrame = NSRect(x: inset, y: textTop, width: max(width - 2 * inset, 0), height: max(toolRow - textTop, 0))
        let fieldWidth = max(1, textFrame.width + 2 * ComposerNativeEditor.caretInset)
        let document = TextScaling.roundedUpToHalf(composer.textView.lineBottoms(width: fieldWidth).last ?? 0)
        composer.textView.placeViewport(in: scroll, textFrame: textFrame, documentHeight: document)
        placeholder.place(over: textFrame, lineHeight: composer.textView.typography.lineHeight(of: nil))
        let cell = ComposerLayout.cell
        var x = ComposerToolbarMetrics.leading
        let rtl = userInterfaceLayoutDirection == .rightToLeft
        for button in [formattingButton, emojiButton, mentionButton] {
            button.frame = NSRect(x: rtl ? width - x - cell : x, y: toolRow + Self.toolTop, width: cell, height: cell)
            x += cell + ComposerLayout.cellGap
        }
        formattingRow.frame = shared
            ? NSRect(x: rtl ? 0 : x, y: toolRow + Self.toolTop, width: max(width - x, 0), height: cell)
            : NSRect(x: 0, y: ComposerFieldMetrics.edge, width: width, height: ComposerLayout.formattingBarHeight)
    }

    /// Redraws the edge, the bar, Aa and the placeholder for the focus, the selection and the text.
    package func refresh() {
        let text = composer.textView
        placeholder.show(isEmpty: text.string.isEmpty, startsWithBlock: false, isReplaced: false)
        formattingButton.isUnderlined = formatting.shown
        formattingButton.toolTip = formatting.shown ? L10n.composerHideFormatting() : L10n.composerShowFormatting()
        formattingButton.setVoiceOverLabel(formattingButton.toolTip)
        if formatting.shown {
            formattingRow.show(active: text.formatsCoveringSelection(), focused: focused, paragraph: text.paragraphStyleCoveringSelection())
        }
        needsLayout = true
        needsDisplay = true
    }

    /// Slack's fill and edge, the edge in `link` while the comment has the keyboard.
    package override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        FabricColor.color(.threadsField).setFill()
        shape.fill()
        FabricColor.color(focused ? .link : .dialogFieldEdge).setStroke()
        shape.lineWidth = ComposerFieldMetrics.edge
        shape.stroke()
    }

    /// A formatting cell does what its Format menu item does.
    @objc private func formatCell(_ sender: NSButton) {
        guard formattingRow.formats.indices.contains(sender.tag) else { return }
        composer.window?.makeFirstResponder(composer.textView)
        composer.textView.applyFormat(formattingRow.formats[sender.tag], sender: sender)
        refresh()
    }

    /// A Paragraph menu item gives the selected paragraphs its style.
    @objc private func paragraphStyleChosen(_ sender: NSMenuItem) {
        guard let style = ComposerParagraphStyle(rawValue: sender.tag) else { return }
        composer.window?.makeFirstResponder(composer.textView)
        composer.textView.setParagraphStyle(style)
        refresh()
    }

    /// Aa shows or hides the bar in every box.
    @objc private func toggleFormatting(_ sender: Any?) {
        formatting.shown.toggle()
    }

    /// Emoji opens the picker from its cell, inserting at the caret.
    @objc private func openEmoji(_ sender: Any?) {
        composer.openEmojiPicker(from: emojiButton, preferences: formatting)
    }

    /// Mention starts an `@` at the caret, which opens the `@` panel.
    @objc private func insertMention(_ sender: Any?) {
        composer.insertMentionTrigger()
    }
}

/// What the comment's composer asks of the modal: Escape and Tab go to the modal, and nothing is sent from here.
@MainActor
final class ForwardCommentHost: ComposerHost {
    /// Escape with nothing to cancel.
    var onEscape: () -> Void = {}
    /// Tab and Shift-Tab.
    var onMove: (FocusDirection) -> Void = { _ in }

    /// No own message to edit.
    func composerLastOwnMessage(_ composer: ComposerController) -> EditableMessageLookup { .none }
    /// A room command has no room here.
    func composer(_ composer: ComposerController, perform action: SlashAction) {}
    /// Escape with nothing to cancel closes the modal.
    func composerReturnFocus(_ composer: ComposerController) { onEscape() }
    /// Tab moves along the modal's loop.
    func composer(_ composer: ComposerController, moveFocus direction: FocusDirection) { onMove(direction) }
    /// A comment takes no file.
    func composer(_ composer: ComposerController, sendAsFile text: String) {}
    /// A comment takes no chips.
    func composerAttachmentsChanged(_ composer: ComposerController) {}
    /// A comment sends no chips.
    func composer(_ composer: ComposerController, sendAttachments attachments: [ComposerAttachment], placement: MessagePlacement) {}
    /// A comment never asks for a full account.
    func composer(_ composer: ComposerController, needsFullAccountFor action: AccountAction) {}
    /// A comment edits nothing.
    func composer(_ composer: ComposerController, editInPlace message: EditableMessage) {}
}

/// The message's card, as Slack's: an edged card with the sender's avatar, name and time, where it was sent, and the
/// body as the transcript draws it.
@MainActor
package final class ForwardPreviewCard: FlippedProgrammaticView {
    /// The body, as the transcript draws it; nil draws the message's words as one paragraph.
    package let body: ForwardPreviewBody?
    /// The words, when no body is given.
    private let words: NSTextField?
    /// The sender's avatar.
    private let avatar = AvatarView(side: ForwardPreviewCard.avatarSide, surface: .card)
    /// The sender's name.
    private let name: NSTextField
    private let time: NSTextField
    /// Where it was sent: "Posted in" or "Direct Message".
    private let source: NSTextField
    /// A room's # or lock after "Posted in".
    private let sourceGlyph: NSImageView?
    /// A room's name after its glyph.
    private let sourceName: NSTextField?

    /// The inset inside the edge.
    private static let padding: CGFloat = 13
    static let avatarSide: CGFloat = 36
    private static let bodyTop: CGFloat = 61
    fileprivate static var twoLines: CGFloat { bodyTop + 2 * ComposerLayout.lineHeight + padding }
    private static let nameTop: CGFloat = 9
    /// The source line's top.
    private static let sourceTop: CGFloat = 31
    /// The source line's text size.
    private static let sourceSize: CGFloat = 13
    /// The room glyph's side, the line's text size.
    private static let sourceGlyphSide: CGFloat = 13
    /// The room glyph to the room's name.
    private static let sourceGlyphGap: CGFloat = 2

    init(subject: ForwardSubject) {
        body = subject.body
        name = NSTextField(labelWithString: subject.preview.sender)
        name.font = FabricFont.font(size: AppKitConfirmationLayout.bodySize, weight: .black, design: .standard)
        name.textColor = FabricColor.color(.nameText)
        time = NSTextField(labelWithString: subject.preview.stamp)
        time.font = FabricFont.font(size: 12, weight: .regular, design: .standard)
        time.textColor = FabricColor.color(.searchSecondaryText)
        let sourceFont = FabricFont.font(size: Self.sourceSize, weight: .regular, design: .standard)
        let ink = FabricColor.color(.searchSecondaryText)
        switch subject.source {
        case .unknown, .direct:
            source = NSTextField(labelWithString: subject.source == .direct ? L10n.forwardModalDirectMessage() : "")
            sourceGlyph = nil
            sourceName = nil
        case .room(let roomName, let access):
            source = NSTextField(labelWithString: L10n.forwardModalPostedIn() + " ")
            let glyph = NSImageView()
            glyph.image = FabricSymbol.image(SymbolUse(access.sidebarSymbol, Self.sourceGlyphSide, .regular))
            glyph.contentTintColor = ink
            glyph.imageScaling = .scaleProportionallyDown
            glyph.hideFromVoiceOver()
            sourceGlyph = glyph
            let label = NSTextField(labelWithString: roomName)
            label.font = sourceFont
            label.textColor = ink
            label.lineBreakMode = .byTruncatingTail
            sourceName = label
        }
        source.font = sourceFont
        source.textColor = ink
        if subject.body == nil {
            let label = NSTextField(wrappingLabelWithString: subject.preview.text)
            label.font = FabricFont.font(size: AppKitConfirmationLayout.bodySize, weight: .regular, design: .standard)
            label.textColor = FabricColor.color(.bodyText)
            words = label
        } else {
            words = nil
        }
        super.init(frame: .zero)
        wantsLayer = true
        avatar.hideFromVoiceOver()
        if let user = try? UserId(subject.preview.senderID) {
            avatar.show(person: user, in: subject.room, from: subject.avatars)
        }
        for view in [avatar, name, time, source, sourceGlyph, sourceName, body, words].compactMap(\.self) as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = true
            addSubview(view)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel([subject.preview.sender, subject.preview.stamp, Self.spoken(subject.source), subject.preview.text].filter { !$0.isEmpty }.joined(separator: ", "))
    }

    /// What VoiceOver reads of `source`: "Posted in" and the room's name, or "Direct Message".
    private static func spoken(_ source: ForwardSource) -> String {
        switch source {
        case .unknown: ""
        case .direct: L10n.forwardModalDirectMessage()
        case .room(let name, _): L10n.forwardModalPostedIn() + " " + name
        }
    }

    /// The body's width in a card `width` wide.
    private static func bodyWidth(in width: CGFloat) -> CGFloat { width - 2 * padding }

    /// The card's height when `width` wide.
    func height(for width: CGFloat) -> CGFloat {
        let inner = Self.bodyWidth(in: width)
        let content = body?.height(for: inner) ?? words.map { $0.sizeThatFits(NSSize(width: inner, height: .greatestFiniteMagnitude)).height } ?? 0
        return Self.bodyTop + content.rounded(.up) + Self.padding
    }

    /// The avatar, the name, time and source beside it, the body under them.
    package override func layout() {
        super.layout()
        let padding = Self.padding
        avatar.frame = NSRect(x: padding, y: padding, width: Self.avatarSide, height: Self.avatarSide)
        let textLeading = padding + Self.avatarSide + 8
        let nameSize = name.intrinsicContentSize
        let nameWidth = min(nameSize.width.rounded(.up) + 2, bounds.width - textLeading - padding - 60)
        name.frame = NSRect(x: textLeading, y: Self.nameTop, width: nameWidth, height: nameSize.height)
        let timeSize = time.intrinsicContentSize
        let nameBaseline = name.frame.minY + name.firstBaselineOffsetFromTop
        time.frame = NSRect(x: name.frame.maxX + 8, y: nameBaseline - time.firstBaselineOffsetFromTop, width: timeSize.width.rounded(.up) + 2, height: timeSize.height)
        let sourceSize = source.intrinsicContentSize
        let lineEnd = bounds.width - padding
        source.frame = NSRect(x: textLeading, y: Self.sourceTop, width: min(sourceSize.width.rounded(.up) + 2, lineEnd - textLeading), height: sourceSize.height)
        if let sourceGlyph, let sourceName, let font = source.font {
            // A label draws its text two points in; its measure drops the trailing space the glyph follows.
            let inset: CGFloat = 2
            let words = (source.stringValue as NSString).size(withAttributes: [.font: font]).width
            let side = Self.sourceGlyphSide
            let baseline = source.frame.minY + source.firstBaselineOffsetFromTop
            sourceGlyph.frame = NSRect(x: (textLeading + inset + words).rounded(), y: (baseline - side + 1.5).rounded(), width: side, height: side)
            let nameX = sourceGlyph.frame.maxX + Self.sourceGlyphGap - inset
            let nameWidth = (sourceName.stringValue as NSString).size(withAttributes: [.font: font]).width.rounded(.up) + 2 * inset + 1
            let nameHeight = sourceName.intrinsicContentSize.height
            sourceName.frame = NSRect(x: nameX, y: Self.sourceTop, width: max(min(nameWidth, lineEnd - nameX), 0), height: nameHeight)
        }
        let inner = Self.bodyWidth(in: bounds.width)
        if let body {
            body.frame = NSRect(x: padding, y: Self.bodyTop, width: inner, height: body.height(for: inner))
        }
        if let words {
            let height = words.sizeThatFits(NSSize(width: inner, height: .greatestFiniteMagnitude)).height
            words.frame = NSRect(x: padding, y: Self.bodyTop, width: inner, height: height)
        }
    }

    /// The card's edge, as Slack's 12 pt rounded card.
    package override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 12, yRadius: 12)
        FabricColor.color(.cardBackground).setFill()
        shape.fill()
        FabricColor.color(.threadsCardEdge).setStroke()
        shape.lineWidth = 1
        shape.stroke()
    }
}

/// A message's body as the transcript draws it, for Forward…'s card: the message's row as a continuation (its body
/// only), its text column at the view's leading edge, measured and typeset with the transcript's own parts. It takes no
/// click, hover or menu.
@MainActor
package final class ForwardPreviewBody: FlippedProgrammaticView, TimelineRowHandling {
    /// The row drawn.
    private let row = TimelineRowView()
    /// The message, as a continuation.
    private let item: TimelineItem
    /// The transcript's parts.
    private let rows: PinsTabRows
    /// The width the row was last configured for.
    private var configuredWidth: CGFloat?
    /// The row's height at that width.
    private var rowHeight: CGFloat = 0
    private var layoutRunning = false
    /// The box a file's picture fits in, smaller than the transcript's, as Slack's card draws it.
    static let mediaBox: CGFloat = 204
    /// Hears the body's height change once its text is measured.
    var onHeightChange: (() -> Void)?

    /// A provisional preview may reuse an existing thumbnail but must not
    /// request a file before checking the original.
    private let cachedOnly: Bool

    fileprivate func showsSameCopy(as other: ForwardPreviewBody) -> Bool {
        switch (item.content, other.item.content) {
        case (.message(let left), .message(let right)):
            left.document == right.document && left.mentions == right.mentions && left.style == right.style
        case (.media(let left), .media(let right)):
            left.media == right.media && left.body == right.body && left.caption == right.caption
        default: item.content == other.item.content
        }
    }

    /// The body of `item`, drawn with `rows`.
    package init(item: TimelineItem, rows: PinsTabRows, cachedOnly: Bool = false) {
        self.cachedOnly = cachedOnly
        var continuation = item.withoutThreadMark
        continuation.placement.run = .continuation
        self.item = continuation
        self.rows = rows
        super.init(frame: .zero)
        clipsToBounds = true
        addSubview(row)
        row.hideFromVoiceOver()
        rows.media.onTile = { [weak self] _, tile in
            self?.tileArrived(tile)
        }
    }

    /// The file's picture arrived (or Load, or why not): the row shows it.
    private func tileArrived(_ tile: MediaTileState) {
        let preview: CGImage? = if case .media(let media) = item.content { rows.media.preview(for: item.id, of: media) } else { nil }
        row.showTile(MediaTileShown(tile, preview: preview))
    }

    /// The file's picture is asked for while the card shows, and let go when it closes.
    package override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if unsafe window == nil { rows.media.releaseAll() } else { needsLayout = true }
    }

    /// The body takes no click: the card is a picture of the message.
    package override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// The body's height when its text column is `width` wide.
    func height(for width: CGFloat) -> CGFloat {
        configure(width: width)
        return max(rowHeight - TimelineRowMetrics.continuationTop, 0)
    }

    /// Configures and measures the row for a text column `width` wide, and starts typesetting it.
    private func configure(width: CGFloat) {
        guard let layoutWidth = try? LayoutWidth(points: Double(width)) else { return }
        let layout = rows.textLayout
        let prepared = layout.preparedText(of: item, in: rows.timeline, width: layoutWidth)
        let text = prepared?.size.height ?? layout.textHeight(of: item, in: rows.timeline, width: layoutWidth) ?? 0
        if configuredWidth != width || prepared != nil {
            let context = TimelineRowContext(backward: .idle, freshness: .neverLoaded, names: layout.mentionNames, locale: rows.locale)
            row.configure(TimelineRowConfiguration(
                item: item, prepared: prepared, textHeight: text, image: rows.media.image(for: item.id), context: context, handler: self,
                photos: rows.people?.images ?? [:], tile: rows.media.shownTile(for: item), mediaBox: Self.mediaBox))
            let measurement = TimelineRowMetrics.measure(of: item, textHeight: text, textWidth: width, locale: rows.locale, mediaBox: Self.mediaBox)
            row.setMeasurement(measurement)
            rowHeight = measurement.height
            configuredWidth = width
        }
        startTextLayout(width: layoutWidth)
    }

    /// Measures and typesets the text off the main actor, then reports the new height.
    private func startTextLayout(width: LayoutWidth) {
        guard !layoutRunning else { return }
        let layout = rows.textLayout
        let key = rows.timeline
        let unmeasured = layout.unmeasured([item], in: key, width: width)
        let unprepared = layout.unprepared([item], in: key, width: width)
        guard !unmeasured.isEmpty || !unprepared.isEmpty else { return }
        layoutRunning = true
        Task { @MainActor [weak self] in
            await layout.measure(unmeasured, in: key)
            await layout.prepare(unprepared, in: key)
            guard let self else { return }
            self.layoutRunning = false
            self.configuredWidth = nil
            self.onHeightChange?()
        }
    }

    /// The row's text column at the leading edge.
    package override func layout() {
        super.layout()
        let width = bounds.width
        _ = height(for: width)
        row.frame = NSRect(
            x: -TimelineRowMetrics.textLeading, y: -TimelineRowMetrics.continuationTop,
            width: TimelineRowMetrics.textLeading + width + TimelineRowMetrics.trailingInset, height: rowHeight)
        if !cachedOnly, unsafe window != nil, case .media = item.content {
            rows.media.viewportChanged(frames: [RowFrame(item: item, rect: bounds)], viewport: bounds)
        }
    }

    /// Nothing is done from the picture of the message.
    package func perform(_ action: TimelineRowAction, on item: TimelineItem) {}
    /// Links are not followed from the picture.
    package func open(_ target: RegionTarget) {}
    /// Preview cards are not offered in the picture.
    package func openPreview(_ url: PreviewURL, on item: TimelineItem) {}
    /// Preview cards are not offered in the picture.
    package func hidePreview(_ url: PreviewURL, on item: TimelineItem) {}
    /// The card, not the row, is what VoiceOver reads.
    package func accessibilityFocusChanged(_ row: TimelineRowID, focus: RowFocus) {}
    /// The picture has no hover bar.
    package func pointerEntered(_ row: TimelineRowView, at point: CGPoint) {}
    /// The picture has no hover bar.
    package func pointerLeft(_ row: TimelineRowView, at point: CGPoint) {}
    /// The picture has no hover bar.
    package func pointerMoved(in row: TimelineRowView, to point: CGPoint) {}
}
