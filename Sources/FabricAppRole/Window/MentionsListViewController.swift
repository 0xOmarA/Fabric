package import AppKit
internal import FabricCore
package import FabricPresentation
internal import FabricRichText
internal import FabricStrings
internal import FabricSync
package import FabricUI

/// The rail's Mentions view in the list pane (DESIGN.md 3.5.6, Slack's Activity slot): the account's mentions newest
/// first, applied once per frame from `MentionsListModel`. Each row shows the conversation and time, the sender and
/// the message; a click, or Return on the selected row, opens the conversation at the message, and Mentions stays the
/// view. With none recorded it shows "No Mentions".
///
/// ```swift
/// let mentions = MentionsListViewController(scheduler: scheduler, locale: locale) { destination in window.openMention(destination) }
/// mentions.show(MentionsListModel(own: device, rooms: .every, reader: pool, feed: feed, scheduler: scheduler, formatter: formatter))
/// ```
package final class MentionsListViewController: NSViewController, FrameClient {
    /// The header's height.
    static let headerHeight: CGFloat = 46
    /// A row's height.
    static let rowHeight: CGFloat = 76

    /// Where frames come from.
    private let scheduler: any FrameScheduling
    /// The locale texts are formatted in.
    private let locale: Locale
    /// Opens a row's message.
    private let open: (Destination) -> Void
    /// The header, "Mentions".
    private let header = NSTextField(labelWithString: L10n.mentionsHeader())
    /// The scroll view.
    private let scrollView = NSScrollView()
    /// The rows.
    package let table = MentionsTable()
    /// The empty state's title.
    private let emptyTitle = NSTextField(labelWithString: L10n.mentionsEmptyTitle())
    /// The empty state's line.
    private let emptyLine = NSTextField(wrappingLabelWithString: L10n.mentionsEmptyLine())
    /// The list shown.
    package private(set) var model: MentionsListModel?
    /// The rows the table shows.
    package private(set) var displayed: [MentionRow] = []
    /// Whether a frame is asked for.
    private var frameRequested = false

    /// A Mentions view applying at `scheduler`'s frames, opening messages through `open`.
    package init(scheduler: any FrameScheduling, locale: Locale, open: @escaping (Destination) -> Void) {
        self.scheduler = scheduler
        self.locale = locale
        self.open = open
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Builds the header, the table and the empty state.
    package override func loadView() {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("mention"))
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.rowHeight = Self.rowHeight
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked(_:))
        table.onReturn = { [weak self] row in
            self?.open(row: row)
        }
        table.setAccessibilityLabel(L10n.mentionsListLabel())
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.documentView = table
        header.font = FabricFont.font(size: 18, weight: .black, design: .standard)
        header.setVoiceOverRole(.headingRole)
        emptyTitle.font = FabricFont.font(size: 15, weight: .bold, design: .standard)
        emptyTitle.alignment = .center
        emptyLine.font = FabricFont.font(size: 13, weight: .regular, design: .standard)
        emptyLine.alignment = .center
        let container = NSView()
        for part in [header, scrollView, emptyTitle, emptyLine] as [NSView] {
            container.addSubview(part)
        }
        view = container
        refreshColours()
        showEmptyState(false)
    }

    /// The header at the top, the rows under it, the empty state near the top of the pane.
    package override func viewDidLayout() {
        super.viewDidLayout()
        let bounds = view.bounds
        header.frame = NSRect(x: 16, y: bounds.height - Self.headerHeight + 10, width: max(bounds.width - 32, 0), height: 26)
        scrollView.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(bounds.height - Self.headerHeight, 0))
        emptyTitle.frame = NSRect(x: 16, y: bounds.height - Self.headerHeight - 60, width: max(bounds.width - 32, 0), height: 22)
        emptyLine.frame = NSRect(x: 16, y: bounds.height - Self.headerHeight - 100, width: max(bounds.width - 32, 0), height: 36)
    }

    /// Colours follow the appearance.
    package override func viewDidAppear() {
        super.viewDidAppear()
        refreshColours()
    }

    /// Shows `model`'s rows.
    package func show(_ model: MentionsListModel) {
        self.model = model
        displayed = []
        table.reloadData()
        requestFrame()
    }

    /// Applies the model's rows.
    package func frame(_ tick: FrameTick) {
        frameRequested = false
        guard let model else {
            return
        }
        let content = withObservationTracking {
            model.content
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.requestFrame()
            }
        }
        let output: MentionRowsOutput? =
            switch content {
            case .loaded(let output), .failedKeeping(let output, _): output
            case .loading, .failed: nil
            }
        let items = output?.items ?? []
        showEmptyState(output != nil && items.isEmpty)
        guard items != displayed else {
            return
        }
        displayed = items
        table.reloadData()
    }

    /// What a row shows: the context line, the sender, the message and the sender's face.
    package func words(of row: MentionRow) -> MentionRowWords {
        let room = row.roomName.map { RoomListText.title(RoomTitle($0, locale: locale), locale: locale) } ?? row.room.rawValue
        let context = L10n.mentionsContext(room: room, time: row.time)
        guard case .shown(let content) = row.event, let header = TimelineRowHeader.header(of: content) else {
            return MentionRowWords(context: context, sender: "", body: "", avatar: TimelinePeoplePhotos.content(of: nil, user: row.id.rawValue, in: [:]))
        }
        let body = TimelineText.summary(
            of: content, context: TimelineRowContext(backward: .idle, freshness: .neverLoaded, names: NoMentionNames(), locale: locale))
        return MentionRowWords(
            context: context, sender: SenderText.text(of: header.senderLabel).revealForDisplay(), body: body,
            avatar: TimelinePeoplePhotos.content(of: header.senderAvatar, user: header.sender.rawValue, in: [:]))
    }

    /// Opens the message of the row at `row`.
    func open(row: Int) {
        guard displayed.indices.contains(row) else {
            return
        }
        open(displayed[row].destination)
    }

    /// A click on a row opens its message.
    @objc private func rowClicked(_ sender: Any?) {
        open(row: table.clickedRow)
    }

    /// Shows or hides the empty state, the rows taking its place.
    private func showEmptyState(_ empty: Bool) {
        emptyTitle.isHidden = !empty
        emptyLine.isHidden = !empty
        scrollView.isHidden = empty
    }

    /// The header's and the empty state's colours in the current appearance.
    private func refreshColours() {
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            header.textColor = FabricColor.color(.listTextUnread)
            emptyTitle.textColor = FabricColor.color(.listTextUnread)
            emptyLine.textColor = FabricColor.color(.listMeta)
        }
    }

    /// Asks for one frame unless one is asked for.
    private func requestFrame() {
        guard !frameRequested else {
            return
        }
        frameRequested = true
        scheduler.requestFrame(for: self)
    }
}

/// What one Mentions row shows.
package struct MentionRowWords: Equatable {
    /// The conversation's name and the message's time.
    package let context: String
    /// The sender's name.
    package let sender: String
    /// The message's text.
    package let body: String
    /// The sender's avatar.
    package let avatar: AvatarContent
}

/// The rows.
extension MentionsListViewController: NSTableViewDataSource, NSTableViewDelegate {
    /// The rows shown.
    package func numberOfRows(in tableView: NSTableView) -> Int {
        displayed.count
    }

    /// A row's cell: one element VoiceOver reads and presses.
    package func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard displayed.indices.contains(row) else {
            return nil
        }
        let cell = MentionRowCell(words: words(of: displayed[row]))
        cell.press = { [weak self] in
            self?.open(row: row)
        }
        return cell
    }
}

/// The Mentions table: Return on the selected row opens it.
package final class MentionsTable: NSTableView {
    /// Return on a row.
    var onReturn: (Int) -> Void = { _ in }

    /// Return or Enter opens the selected row; other keys move the selection as a table does.
    override package func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76, selectedRow >= 0 {
            onReturn(selectedRow)
            return
        }
        super.keyDown(with: event)
    }
}

/// One Mentions row (DESIGN.md 3.5.6, 76 pt): the context line in 12 pt `listMeta`, then the sender's 28 pt avatar, the
/// sender's name in 14 pt Bold `listTextUnread` and the message in 13/18 pt `listText`, at most two lines. The cell is the
/// one element VoiceOver reads ("Ava Chen, design-review · 9:41 AM, the message") and presses.
final class MentionRowCell: NSTableCellView {
    /// The leading and trailing inset.
    static let inset: CGFloat = 16
    /// The avatar's side.
    static let avatarSide: CGFloat = 28

    /// The context line.
    private let context = NSTextField(labelWithString: "")
    /// The sender's avatar.
    private let avatar = AvatarView(side: MentionRowCell.avatarSide, surface: .card)
    /// The sender's name.
    private let sender = NSTextField(labelWithString: "")
    /// The message.
    private let body = NSTextField(wrappingLabelWithString: "")
    /// What a press does.
    var press: () -> Void = {}

    /// A row showing `words`.
    init(words: MentionRowWords) {
        super.init(frame: .zero)
        context.stringValue = words.context
        context.font = FabricFont.font(size: 12, weight: .regular, design: .standard)
        context.lineBreakMode = .byTruncatingTail
        sender.stringValue = words.sender
        sender.font = FabricFont.font(size: 14, weight: .bold, design: .standard)
        sender.lineBreakMode = .byTruncatingTail
        body.stringValue = words.body
        body.font = FabricFont.font(size: 13, weight: .regular, design: .standard)
        body.maximumNumberOfLines = 2
        body.lineBreakMode = .byTruncatingTail
        avatar.show(words.avatar)
        for part in [context, sender, body] {
            part.hideFromVoiceOver()
            addSubview(part)
        }
        avatar.setAccessibilityElement(false)
        addSubview(avatar)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel([words.sender, words.context, words.body].filter { !$0.isEmpty }.joined(separator: ", "))
        refreshColours()
    }

    /// Rows are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// VoiceOver's press opens the message.
    override func accessibilityPerformPress() -> Bool {
        press()
        return true
    }

    /// The context line on top, the avatar and the sender under it, the message under the sender; mirrored in a
    /// right-to-left language.
    override func layout() {
        super.layout()
        let mirror = LayoutMirror(self)
        let width = max(bounds.width - Self.inset * 2, 0)
        let top = bounds.height - 8
        context.frame = mirror(CGRect(x: Self.inset, y: top - 16, width: width, height: 16))
        avatar.frame = mirror(CGRect(x: Self.inset, y: top - 20 - Self.avatarSide, width: Self.avatarSide, height: Self.avatarSide))
        let textX = Self.inset + Self.avatarSide + 8
        let textWidth = max(bounds.width - textX - Self.inset, 0)
        sender.frame = mirror(CGRect(x: textX, y: top - 38, width: textWidth, height: 18))
        body.frame = mirror(CGRect(x: textX, y: 4, width: textWidth, height: max(top - 40 - 4, 0)))
    }

    /// Colours follow the appearance.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColours()
    }

    /// The row's colours in the current appearance.
    private func refreshColours() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            context.textColor = FabricColor.color(.listMeta)
            sender.textColor = FabricColor.color(.listTextUnread)
            body.textColor = FabricColor.color(.listText)
        }
    }
}
