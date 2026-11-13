package import AppKit
package import FabricCore
internal import FabricStrings

/// What New Message's pane asks of the window.
nonisolated package enum NewMessageRequest: Sendable, Equatable {
    /// The people in "To:" changed: the window shows the conversation with exactly them under the pane (the existing one's
    /// history and composer), or a composer whose first send creates it; with nobody, or with a chip that finds no one,
    /// it shows no composer.
    case people([UserId], unknown: Bool)
    /// Return in the emptied To field: the cursor goes to the composer under the pane.
    case focusComposer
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
/// only in its header and its suggestions: the rest passes through to the conversation under it.
///
/// ```swift
/// let pane = NewMessagePaneController(people: suggestions, server: "example.org", photos: avatars)
/// pane.onRequest = { request in ... }
/// card.slots.fill(.overlay, with: pane)
/// ```
@MainActor
package final class NewMessagePaneController: NSViewController {
    /// The title row's height.
    package static let titleRowHeight: CGFloat = 44
    /// The To row's height with one line of chips.
    package static let toRowHeight: CGFloat = 34
    /// The suggestions panel's width (3.17.1: 360 pt).
    package static let suggestionsWidth: CGFloat = 360

    /// The people token field and its suggestions.
    package let picker: PeoplePicker
    /// The line under the To row: why Return did not move on.
    package let notice = FormKit.label("", font: FormKit.metaFont, ink: .metaText, lines: 2)
    /// Called with what the pane asks.
    package var onRequest: ((NewMessageRequest) -> Void)?
    /// Called when the header's height changed (a line of chips more or less).
    package var onHeaderHeightChange: (() -> Void)?
    /// The header: the title row, the To row and its hard edge, and the notice when it shows.
    private let header = FormSurfaceView(fill: .cardBackground, edge: nil, radius: 0)
    /// The header's last height.
    private var lastHeight: CGFloat = 0

    /// A pane suggesting people from `people`, naming `server` while its directory is read, its suggestions and chips
    /// pictured from `photos`.
    package init(people: PeopleSuggestionsModel?, server: String, photos: (any SuggestionPhotos)? = nil) {
        let field = PeopleTokenField(placeholder: L10n.newMessageToPlaceholder())
        field.photos = photos
        picker = PeoplePicker(field: field, people: people, server: server, style: .newMessage, photos: photos)
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The token field.
    package var field: PeopleTokenField {
        picker.field
    }

    /// The people chosen, in order.
    package var people: [UserId] {
        field.tokens.compactMap(\.user)
    }

    /// The height the pane's header covers at the top of the card: the title row, the To row as many lines as its chips
    /// take, the hard edge, and the notice when it shows.
    package var headerHeight: CGFloat {
        guard isViewLoaded else {
            return Self.titleRowHeight + Self.toRowHeight + 1
        }
        view.layoutSubtreeIfNeeded()
        return header.frame.height
    }

    /// The pane: the header and the suggestions over the card.
    override package func loadView() {
        let pane = NewMessagePaneView()
        // The card places its overlay by frame; the pane's own constraints lay out only what is inside it.
        pane.translatesAutoresizingMaskIntoConstraints = true
        pane.onCancel = { [weak self] in self?.escape() ?? false }
        pane.passesThrough = { [weak self] point in self?.passesThrough(point) ?? true }
        pane.onLayout = { [weak self] in self?.reportHeight() }
        let title = FormKit.label(L10n.newMessagePaneTitle(), font: FabricFont.font(.headerTitle), ink: .nameText)
        let to = FormKit.label(L10n.newMessageTo(), font: FormKit.metaFont, ink: .metaText)
        to.hideFromVoiceOver()
        let edge = FormSurfaceView(fill: .hairline, edge: nil, radius: 0)
        pane.addSubview(header)
        for view in [title, to, field, edge, notice] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(view)
        }
        picker.panel.translatesAutoresizingMaskIntoConstraints = false
        pane.addSubview(picker.panel)
        field.input.setVoiceOverLabel(L10n.newMessageToLabel())
        field.onReturn = { [weak self] in self?.returnInEmptyField() }
        field.onEscape = { [weak self] in self?.escape() ?? false }
        picker.onTokensChange = { [weak self] _ in self?.peopleChanged() }
        notice.isHidden = true
        let noticeBottom = notice.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -10)
        noticeBottom.priority = .defaultHigh
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: pane.topAnchor),
            header.leadingAnchor.constraint(equalTo: pane.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: pane.trailingAnchor),
            title.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 20),
            title.trailingAnchor.constraint(lessThanOrEqualTo: header.trailingAnchor, constant: -20),
            title.centerYAnchor.constraint(equalTo: header.topAnchor, constant: Self.titleRowHeight / 2),
            to.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 20),
            to.centerYAnchor.constraint(equalTo: header.topAnchor, constant: Self.titleRowHeight + Self.toRowHeight / 2),
            field.leadingAnchor.constraint(equalTo: to.trailingAnchor, constant: 8),
            field.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -20),
            field.topAnchor.constraint(equalTo: header.topAnchor, constant: Self.titleRowHeight + 1),
            edge.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 1),
            edge.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            edge.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            edge.heightAnchor.constraint(equalToConstant: 1),
            edge.bottomAnchor.constraint(lessThanOrEqualTo: header.bottomAnchor),
            notice.topAnchor.constraint(equalTo: edge.bottomAnchor, constant: 10),
            notice.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 20),
            notice.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -20),
            noticeBottom,
            picker.panel.leadingAnchor.constraint(equalTo: field.leadingAnchor),
            picker.panel.topAnchor.constraint(equalTo: edge.bottomAnchor, constant: PeopleSuggestionsView.attachGap),
            picker.panel.widthAnchor.constraint(equalToConstant: Self.suggestionsWidth - 2 * PeopleSuggestionsView.overhang),
        ])
        noticeHeight = header.bottomAnchor.constraint(equalTo: edge.bottomAnchor)
        noticeHeight?.isActive = true
        pane.setAccessibilityElement(true)
        pane.setAccessibilityRole(.group)
        pane.setAccessibilityLabel(L10n.newMessagePaneTitle())
        self.edge = edge
        view = pane
    }

    /// The hard edge under the To row.
    private var edge: NSView?
    /// Ends the header at the hard edge while no notice shows.
    private var noticeHeight: NSLayoutConstraint?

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
    package func focus() {
        FormKit.window(of: view)?.makeFirstResponder(field.input)
    }

    /// The chips changed: the notice goes, and the window hears who is chosen.
    private func peopleChanged() {
        say("")
        let tokens = field.tokens
        onRequest?(.people(tokens.compactMap(\.user), unknown: tokens.contains { $0.user == nil }))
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

    /// Escape: the open suggestions close first; otherwise the pane asks to close. Answers whether Escape was used.
    private func escape() -> Bool {
        if !picker.panel.isHidden {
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
        return picker.panel.isHidden || !picker.panel.frame.contains(point)
    }

    /// Tells the window when the header's height changed.
    private func reportHeight() {
        let height = header.frame.height
        guard abs(height - lastHeight) > 0.5 else {
            return
        }
        lastHeight = height
        onHeaderHeightChange?()
    }
}

/// The pane's view: flipped and clear, Escape reaching the pane from anywhere in it, and clicks outside the pane's own
/// parts passing through to the conversation under it.
private final class NewMessagePaneView: NSView {
    /// Called on Escape; answers whether it was used.
    var onCancel: (() -> Bool)?
    /// Whether a click at a point goes through to the view under the pane.
    var passesThrough: ((CGPoint) -> Bool)?
    /// Called after each layout.
    var onLayout: (() -> Void)?

    /// Top-left coordinates.
    override var isFlipped: Bool {
        true
    }

    /// No view of the pane takes a click outside its header and suggestions.
    override func hitTest(_ point: NSPoint) -> NSView? {
        // The card's container is flipped like the pane, so the point in the container's coordinates is the pane's moved
        // by the pane's origin.
        let local = CGPoint(x: point.x - frame.minX, y: point.y - frame.minY)
        guard passesThrough?(local) != true else {
            return nil
        }
        return super.hitTest(point)
    }

    /// Reports the header's height after each layout.
    override func layout() {
        super.layout()
        onLayout?()
    }

    /// Escape on the pane.
    override func cancelOperation(_ sender: Any?) {
        if onCancel?() != true {
            super.cancelOperation(sender)
        }
    }
}
