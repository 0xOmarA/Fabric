package import AppKit
package import FabricComponents
package import FabricCore
internal import FabricStrings

/// What New Message's pane asks of the window.
nonisolated package enum NewMessageRequest: Sendable, Equatable {
    /// The people in "To:" changed: the window shows the conversation with exactly them under the pane (the existing one's
    /// history and composer), or a composer whose first send creates it; with nobody, or with a chip that finds no one,
    /// it keeps an unaddressed first message.
    case people([UserId], unknown: Bool)
    /// Return in the emptied To field: the cursor goes to the composer under the pane.
    case focusComposer
    /// A joined conversation chosen directly from recents or by #name.
    case room(RoomId)
    /// Restore the last interrupted first message in this account.
    case resumeDraft
    /// Escape: close the pane, change nothing.
    case cancel
}

/// New Message (DESIGN.md 3.17.1, Slack's "New message" with its "To:" field, `people/069`, `composer/049`): the card's
/// header becomes the title row "New Message" with the To row under it, the people token field with its suggestions
/// (the people the account shares rooms with first, then the server's user directory; a full Matrix ID matching no one
/// is offered as typed) and a chip with each chosen person's picture. Below the pane's header the card shows what the
/// window puts there for the chosen people: the history and composer of the conversation they already share, or a
/// composer whose first send creates it. Return in the emptied field moves the cursor to that composer; Escape, with the
/// suggestions closed, closes the pane and changes nothing.
///
/// The pane's view spans the card so the suggestions can lie over the conversation, but it draws and answers clicks
/// in its header, its suggestions and any unaddressed draft. The rest passes through to the conversation under it.
///
/// ```swift
/// let pane = NewMessagePaneController(people: suggestions, server: "example.org", photos: avatars)
/// pane.onRequest = { request in ... }
/// card.slots.fill(.overlay, with: pane)
/// ```
@MainActor
package final class NewMessagePaneController: ProgrammaticViewController {
    /// The people token field and its suggestions.
    package let picker: PeoplePicker
    /// Closes the draft and returns to the previous conversation.
    package let cancelButton = FormKit.button(FormsCopy.cancel, style: .outlined)
    package let resumeButton = FormKit.button(L10n.newMessageResumeDraft(), style: .outlined)
    private lazy var actions = NSStackView(views: [resumeButton, cancelButton])
    /// The line under the To row: why Return did not move on.
    package let notice = FormKit.label("", font: FormKit.metaFont, ink: .metaText, lines: 2)
    /// Called with what the pane asks.
    package var onRequest: ((NewMessageRequest) -> Void)?
    /// Called when the header's height changed (a line of chips more or less).
    package var onHeaderHeightChange: (() -> Void)?
    /// The conversation below owns its composer and the first-send explanation.
    package var conversationFooterHeight: (() -> CGFloat)?
    /// The title and recipient rows, plus any visible notice.
    private let header = FormSurfaceView(fill: .cardBackground, edge: nil, radius: 0)
    private let titleLabel = FormKit.label(L10n.newMessagePaneTitle(), font: FabricFont.font(.headerTitle), ink: .nameText)
    private let privacy = PrivacyBadgeStyle.make()
    /// The header's last height.
    private var lastHeight: CGFloat = 0
    /// A draft without a destination has its own field. The previous room stays covered and
    /// its text, selection and typing notifications remain entirely independent.
    private var draftSurface: ComposerSurfaceView?

    /// A pane suggesting people from `people`, naming `server` while its directory is read, its suggestions and chips
    /// pictured from `photos`.
    package init(people: PeopleSuggestionsModel?, server: String, photos: (any SuggestionPhotos)? = nil, recent: [ForwardRecipient] = []) {
        let field = PeopleTokenField(
            placeholder: L10n.newMessageToPlaceholder(), compact: true, additionalRecipientPrompt: L10n.newMessageAddRecipientPlaceholder())
        field.photos = photos
        picker = PeoplePicker(field: field, people: people, server: server, style: .newMessage, photos: photos)
        picker.recent = recent
        super.init()
    }

    package var field: PeopleTokenField {
        picker.field
    }

    /// The people chosen, in order.
    package var people: [UserId] {
        field.tokens.compactMap(\.user)
    }

    /// Identity follows the recipients of this draft, even while a lookup is finishing.
    package func draftSubject(for recipients: [UserId]) -> ComposerSubject {
        var labels: [UserId: ConversationTitle] = [:]
        for token in field.tokens {
            if let user = token.user { labels[user] = token.recipientTitle }
        }
        if recipients.count == 1, let user = recipients.first, let label = labels[user] {
            return ComposerSubject(recipientTitle: label)
        }
        let names = ListFormatter.localizedString(byJoining: recipients.map { labels[$0]?.spoken ?? $0.rawValue })
        let summary = recipients.count > 1 ? L10n.newMessagePeople(count: recipients.count) : nil
        return ComposerSubject(recipientTitle: ConversationTitle(name: names, address: nil, groupSummary: summary))
    }

    /// The laid-out header includes wrapped recipient chips and any visible notice.
    package var headerHeight: CGFloat {
        guard isViewLoaded else {
            return NewMessageHeader.minimumHeight
        }
        view.layoutSubtreeIfNeeded()
        return occupiedHeight
    }

    /// Reserve the first result with the header. More suggestions can use
    /// spare room down to the first-send notice or the draft.
    private var occupiedHeight: CGFloat {
        guard !picker.panel.isHidden else { return header.frame.height }
        let minimum = PeopleSuggestionsView.minimumHeight(rowHeight: PeopleSuggestionsView.rowHeight)
        return header.frame.height + minimum - NewMessageHeader.recipientInset
    }

    /// The pane: the header and the suggestions over the card.
    override package func loadView() {
        let pane = NewMessageOverlayView()
        // The card places its overlay by frame; the pane's own constraints lay out only what is inside it.
        pane.translatesAutoresizingMaskIntoConstraints = true
        pane.onCancel = { [weak self] in self?.escape() ?? false }
        pane.passesThrough = { [weak self] point in self?.passesThrough(point) ?? true }
        pane.onLayout = { [weak self] in self?.reportHeight() ?? false }
        let to = FormKit.label(L10n.newMessageTo(), font: FabricFont.font(.messageBody), ink: .metaText)
        to.hideFromVoiceOver()
        cancelButton.target = self
        cancelButton.action = #selector(cancelPressed)
        resumeButton.target = self
        resumeButton.action = #selector(resumePressed)
        resumeButton.isHidden = true
        actions.orientation = .horizontal
        actions.spacing = 8
        let titleRule = FormSurfaceView(fill: .newMessageRule, edge: nil, radius: 0)
        noticeHeight = NewMessageHeader.attach(
            header: header, to: pane, title: titleLabel, titleRule: titleRule, cancel: actions, recipientLabel: to, recipients: field, notice: notice, suggestions: picker.panel,
            suggestionsGap: PeopleSuggestionsView.attachGap, suggestionsOverhang: PeopleSuggestionsView.overhang)
        privacy.isHidden = true
        header.addSubview(privacy)
        picker.panel.onRoom = { [weak self] room in
            self?.picker.hideSuggestions()
            self?.onRequest?(.room(room))
        }
        picker.panel.onContentChange = { [weak self] in self?.viewIfLoaded?.needsLayout = true }
        field.input.setVoiceOverLabel(L10n.newMessageToLabel())
        field.input.onFocus = { [weak self] in
            self?.field.revealInput()
            self?.picker.resumeSuggestions()
        }
        field.onEditing = { [weak self] editing in
            if !editing { self?.picker.pauseSuggestions() }
        }
        field.onReturn = { [weak self] in self?.returnInEmptyField() }
        field.onEscape = { [weak self] in self?.escape() ?? false }
        picker.onTokensChange = { [weak self] _ in self?.peopleChanged() }
        notice.isHidden = true
        noticeHeight?.isActive = true
        pane.setAccessibilityElement(true)
        pane.setAccessibilityRole(.group)
        pane.setAccessibilityLabel(L10n.newMessagePaneTitle())
        view = pane
    }

    /// Ends the header below the recipients while the notice is hidden.
    private var noticeHeight: NSLayoutConstraint?

    /// This header replaces the conversation's own privacy badge while addressing a message.
    package func showNotEncrypted(_ shown: Bool, contrast: ContrastSetting) {
        if shown { privacy.material = PrivacyBadgeStyle.palette(contrast: contrast) }
        guard privacy.isHidden == shown else { return }
        privacy.isHidden = !shown
        view.needsLayout = true
    }

    /// The line that stays under the To row while the account cannot start conversations (a suspended account), shown
    /// whenever no other notice is; nil for none.
    package var restriction: String? {
        didSet {
            guard restriction != oldValue, isViewLoaded else {
                return
            }
            say(notice.isHidden || notice.stringValue == oldValue ? "" : notice.stringValue)
        }
    }

    /// Puts the cursor in the To field.
    package func focus(suggesting: Bool = true) {
        FormKit.window(of: view)?.makeFirstResponder(field.input)
        field.revealInput()
        if suggesting {
            picker.resumeSuggestions()
        } else {
            picker.hideSuggestions()
        }
    }

    /// Installs the roomless editor under the recipient suggestions.
    package func showDraft(_ surface: ComposerSurfaceView?) {
        stopOfferingResume()
        draftSurface?.removeFromSuperview()
        draftSurface = surface
        view.needsLayout = true
        guard let surface else { return }
        surface.heightChanged = { [weak self] in self?.view.needsLayout = true }
        view.addSubview(surface, positioned: .below, relativeTo: header)
    }

    /// New Message always starts empty. The previous recipients and files
    /// come back together, and only on an explicit request in a blank editor.
    package func offerResume() {
        guard let draftSurface else { return }
        resumeButton.isHidden = !field.text.isEmpty
        picker.onQueryChange = { [weak self] query in self?.resumeButton.isHidden = !query.isEmpty }
        draftSurface.onFirstInput = { [weak self] in self?.stopOfferingResume() }
    }

    private func stopOfferingResume() {
        picker.onQueryChange = nil
        draftSurface?.onFirstInput = nil
        resumeButton.isHidden = true
    }

    @objc package func resumePressed() {
        guard !resumeButton.isHidden, field.tokens.isEmpty, field.text.isEmpty else { return }
        stopOfferingResume()
        picker.hideSuggestions()
        onRequest?(.resumeDraft)
    }

    /// Cancel a proposed change without firing another recipient lookup from the token field.
    package func restoreRecipients(_ tokens: [PersonToken]) {
        field.setTokens(tokens)
        updateTitle()
        field.text = ""
        say("")
        focus(suggesting: false)
    }

    /// An unchanged private draft stays in the conversation in which it was written.
    package func notePrivateDraft() {
        say(L10n.newMessageKeptOriginal())
    }

    /// Updates the recipient notice and conversation as soon as the field commits or removes a chip.
    private func peopleChanged() {
        stopOfferingResume()
        updateTitle()
        let tokens = field.tokens
        let hasUnknown = tokens.contains { $0.user == nil }
        say(hasUnknown ? L10n.newMessageUnknownChosen() : "")
        onRequest?(.people(tokens.compactMap(\.user), unknown: hasUnknown))
    }

    /// Keep the audience visible while some of the names scroll out of view.
    private func updateTitle() {
        let count = people.count
        let group = count > 1 && count == field.tokens.count
        titleLabel.stringValue = group ? L10n.newMessagePaneTitle() + " · " + L10n.newMessagePeople(count: count) : L10n.newMessagePaneTitle()
    }

    /// Return in the emptied To field: on to the composer when everyone chosen was found; otherwise the notice says why
    /// not.
    package func returnInEmptyField() {
        let tokens = field.tokens
        guard !tokens.isEmpty else {
            say(L10n.newMessageNobodyChosen())
            return
        }
        guard !tokens.contains(where: { $0.user == nil }) else {
            say(L10n.newMessageUnknownChosen())
            return
        }
        onRequest?(.focusComposer)
    }

    /// Cancel closes the draft even while the suggestions are open.
    @objc private func cancelPressed() {
        picker.hideSuggestions()
        onRequest?(.cancel)
    }

    /// Escape: the open suggestions close first; otherwise the pane asks to close. Answers whether Escape was used.
    private func escape() -> Bool {
        if !picker.panel.isHidden, !field.text.isEmpty {
            picker.hideSuggestions()
            return true
        }
        onRequest?(.cancel)
        return true
    }

    /// Shows `text` under the To row, the header growing to hold it.
    private func say(_ text: String) {
        let text = text.isEmpty ? restriction ?? "" : text
        notice.stringValue = text
        notice.isHidden = text.isEmpty
        noticeHeight?.isActive = text.isEmpty
        view.needsLayout = true
    }

    /// Whether a click at `point` (the pane's coordinates) goes to the conversation under the pane: anywhere outside the
    /// header and the open suggestions.
    private func passesThrough(_ point: CGPoint) -> Bool {
        if header.frame.contains(point) {
            return false
        }
        if let draftSurface, draftSurface.frame.contains(point) { return false }
        return picker.panel.isHidden || !picker.panel.frame.contains(point)
    }

    /// Tells the window when the header's height changed and reports a changed list height.
    private func reportHeight() -> Bool {
        if !privacy.isHidden {
            let x = titleLabel.frame.maxX + FabricMetric.headerBadgeGap
            let width = privacy.width(fitting: actions.frame.minX - x - FabricMetric.headerBadgeGap)
            let height = HeaderPrivacyBadge.compactWidth
            privacy.frame = CGRect(x: x, y: titleLabel.frame.midY - height / 2, width: width, height: height)
        }
        if let draftSurface {
            let available = max(view.bounds.height - occupiedHeight, 0)
            if draftSurface.frame.width != view.bounds.width {
                draftSurface.frame.size.width = view.bounds.width
            }
            let height = min(available, draftSurface.accessoryHeight(cardHeight: available))
            draftSurface.frame = CGRect(x: 0, y: view.bounds.maxY - height, width: view.bounds.width, height: height)
        }
        let height = occupiedHeight
        if height < lastHeight, field.input.currentEditor() != nil {
            field.revealInput()
        }
        // Keep clear of the editor's top edge, including at the point a whole extra row fits.
        let reserved = draftSurface?.frame.height ?? conversationFooterHeight?() ?? 0
        let bottom = view.bounds.maxY - reserved - (reserved > 0 ? PeopleSuggestionsView.attachGap : 0)
        let space = bottom - header.frame.maxY + NewMessageHeader.recipientInset
        let resized = picker.panel.fit(in: space, rowHeight: PeopleSuggestionsView.rowHeight)
        if abs(height - lastHeight) > 0.5 {
            lastHeight = height
            onHeaderHeightChange?()
        }
        return resized
    }
}
