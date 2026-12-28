package import AppKit
package import FabricComponents
package import FabricCore
package import FabricPresentation
internal import FabricStrings
package import FabricSync

/// The Seen by sheet (owner R4, 2026-11-17): everyone who has read a message up to it or past it, the full list behind
/// the Seen by menu's "Show All 76". Titled "Seen by 76", with the line "Read up to this message or later." under the
/// title, since a server keeps one read position per person and the list can say no more; then every reader newest
/// first, as the member list names people (their picture, their name, their ID where two names are alike), with "at
/// 9:14 AM" where their read position is on this message and "by 9:14 AM" where it is on a later one. The list
/// scrolls; the keyboard moves through it and Return opens the person's profile card, as a click does; VoiceOver reads
/// each row as the person and the time.
///
/// The order of readers is taken once, when the sheet opens, and pages of 200 are named from it ("Showing 200 of
/// 1,240", Load More), so a receipt that arrives meanwhile never lists a person twice or skips one; when more people
/// have read the message since, the sheet says "3 more since you opened this" with Reload, as soon as their receipt is
/// stored, on the first page too, and the list stays as it is under the pointer until Reload. A read of the store that
/// fails says "This list couldn't be read." with Try Again and keeps the count the menu gave. The sheet asks for the
/// pictures of every row it holds and takes each as it arrives. Opening it, loading a page or a profile sends nothing
/// and marks nothing read.
///
/// ```swift
/// let sheet = SeenBySheetController(count: 76, times: times, today: today, source: source)
/// presentSheet(sheet)
/// await sheet.open()
/// ```
@MainActor
package final class SeenBySheetController: FormSheetController, NSTableViewDataSource, NSTableViewDelegate {
    /// Where the sheet reads its readers: their order now, and the names and pictures of some of them.
    package struct Source {
        /// Who has read the message now, newest receipt first, unnamed; nil when the store cannot say.
        package let order: @MainActor () async -> [MessageReader]?
        /// The given readers named, in their order; nil when the store cannot be read.
        package let names: @MainActor ([MessageReader]) async -> [NamedReader]?
        /// The room's read positions moving from now on, which the open sheet follows; nil where nothing says.
        package let changes: (@MainActor () -> RoomReceiptChanges)?

        package init(
            order: @escaping @MainActor () async -> [MessageReader]?, names: @escaping @MainActor ([MessageReader]) async -> [NamedReader]?,
            changes: (@MainActor () -> RoomReceiptChanges)? = nil
        ) {
            self.order = order
            self.names = names
            self.changes = changes
        }
    }

    /// How many readers one page holds.
    package static let pageSize = 200
    /// The readers named so far, in the order taken when the sheet opened.
    package private(set) var readers: [NamedReader] = []
    /// The order taken when the sheet opened (or was reloaded), nil until it was read.
    package private(set) var order: [MessageReader]?
    /// How many readers there are: the order's count once read, the menu's count before.
    package private(set) var total: Int?
    /// Whether the last read of the store failed.
    package private(set) var failed = false
    /// How many people have read the message since the order was taken, as the last look found.
    package private(set) var newSince = 0
    /// The readers and their native viewport.
    private lazy var readerList = ReceiptReaderList.viewport(for: table)
    /// The table's data source and selection are owned here.
    package let table = ReceiptReaderList.table(label: L10n.seenByReadUpToHereOrLater())
    /// The window this sheet fits into.
    private weak var parentWindow: NSWindow?
    /// Follows the host window as it resizes.
    private var parentResize: NotificationObservation?
    /// Load More, while readers remain.
    package let loadMoreButton = FormKit.button(FormsCopy.loadMore, style: .outlined)
    /// Try Again, after a failed read.
    package let tryAgainButton = FormKit.button(FormsCopy.tryAgain, style: .outlined)
    /// Reload, when more people have read the message since the sheet opened.
    package let reloadButton = FormKit.button(L10n.seenByReload(), style: .outlined)
    /// "Showing 200 of 1,240", "This list couldn't be read." or "3 more since you opened this".
    package let showing = FormKit.label("", font: FormKit.metaFont, ink: .metaText, lines: 2)
    /// Writes the times.
    private let times: TimeFormatter
    /// Today, for the times.
    private let today: TranscriptToday
    /// Reads the readers.
    private let source: Source
    /// The pictures decoded so far, by picture.
    private var photos: [PersonPhoto: CGImage]
    /// Opens a person's profile card.
    package var openPerson: ((UserId) -> Void)?
    /// Asks for the pictures of the rows the sheet holds; they arrive through `showPhotos`.
    package var wantPhotos: ((Set<PersonPhoto>) -> Void)?
    /// Whether a read runs.
    private var loading = false
    /// A failure while refreshing the snapshot retries the refresh, including when an older page is still usable.
    private var retryRefresh = false
    /// The reads its buttons start.
    package let tasks = ModelTasks()
    /// The follower of the room's read positions, which runs while the sheet is open.
    private let following = ModelTasks()
    /// The read positions followed, once the sheet first opened.
    private var followed: RoomReceiptChanges?
    /// Each taking of the order, so a look that began before a Reload says nothing about the order taken since.
    private var takings = 0
    /// How many times a moved read position made the sheet look for new readers, the look done.
    package private(set) var looksAfterMoves = 0
    /// The tests waiting for a look after a move, with the count each waits past.
    private var lookWaiters: [(past: Int, resumer: TrackedResumer<Void, Never>)] = []

    /// A sheet of `count` readers (the menu's count, until the sheet's own read says) read from `source`, writing times
    /// with `times` against `today`, showing `photos` once decoded.
    package init(count: Int?, times: TimeFormatter, today: TranscriptToday, photos: [PersonPhoto: CGImage] = [:], source: Source) {
        total = count
        self.times = times
        self.today = today
        self.photos = photos
        self.source = source
        super.init()
    }

    /// Builds the sheet: the title, the line, the list and the footer.
    override package func viewDidLoad() {
        super.viewDidLoad()
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked)
        table.onOpen = { [weak self] row in self?.open(row: row) }
        for (button, action) in [(loadMoreButton, #selector(loadMorePressed)), (tryAgainButton, #selector(tryAgainPressed)), (reloadButton, #selector(reloadPressed))] {
            button.target = self
            button.action = action
        }
        let line = FormKit.label(L10n.seenByReadUpToHereOrLater(), font: FormKit.metaFont, ink: .metaText, lines: 2)
        showing.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let done = FormKit.dialogButton(FormsCopy.done, style: .green)
        done.target = self
        done.action = #selector(donePressed)
        done.keyEquivalent = "\r"
        drawFooter()
        let form = FormSheetView(
            width: ReceiptReaderList.sheetWidth, title: title(), body: [line, readerList],
            spacing: ReceiptReaderList.spacing, buttons: [tryAgainButton, reloadButton, loadMoreButton, done], status: showing)
        if let parentWindow {
            readerList.fit(in: form, parentHeight: parentWindow.contentLayoutRect.height)
        }
        show(form, firstResponder: table)
    }

    /// Fits the reader viewport to the presenting window and keeps the title and both kinds of footer visible.
    package func fit(to parent: NSWindow?) {
        guard let parent else { return }
        parentWindow = parent
        parentResize = NotificationObservation(center: .default, names: [NSWindow.didResizeNotification], object: parent, delivery: .duringPost) {
            [weak self] in
            self?.fitReaderList()
        }
        fitReaderList()
    }

    /// Measures the new viewport before the sheet's fitting size reaches AppKit.
    override package func viewDidLayout() {
        fitReaderList()
        super.viewDidLayout()
    }

    /// The viewport absorbs space changes while the current selection and scroll remain in the same table.
    private func fitReaderList() {
        guard let sheet, let parentWindow else { return }
        readerList.fit(in: sheet, parentHeight: parentWindow.contentLayoutRect.height)
    }

    /// The title: "Seen by 76", "Seen by" while no count is known.
    private func title() -> String {
        total.map { L10n.actionsMenuSeenBy(count: $0) } ?? L10n.actionsMenuSeenByReading()
    }

    /// Takes the order of readers now and names its first page: what the sheet does when it opens, and Reload.
    package func open() async {
        guard !loading else {
            return
        }
        loading = true
        drawFooter()
        // Followed before the order is taken, so a receipt stored while it is read is looked at after it.
        follow()
        retryRefresh = true
        guard let taken = await source.order() else {
            loading = false
            failed = true
            drawFooter()
            return
        }
        let selected = readers.indices.contains(table.selectedRow) ? readers[table.selectedRow].reader.user : nil
        let index = selected.flatMap { user in taken.firstIndex { $0.user == user } }
        let end = min(taken.count, max(Self.pageSize, readers.count, (index ?? -1) + 1))
        var refreshed: [NamedReader] = []
        for start in stride(from: 0, to: end, by: Self.pageSize) {
            let page = Array(taken[start..<min(start + Self.pageSize, end)])
            guard let names = await source.names(page), names.count == page.count else {
                loading = false
                failed = true
                drawFooter()
                return
            }
            refreshed += names
        }
        // A selection can change while names are being read.
        let current = readers.indices.contains(table.selectedRow) ? readers[table.selectedRow].reader.user : nil
        let place = readingPosition()
        loading = false
        retryRefresh = false
        takings += 1
        order = taken
        readers = refreshed
        newSince = 0
        total = taken.count
        failed = false
        retitle(title())
        table.reloadData()
        if let current, let row = readers.firstIndex(where: { $0.reader.user == current }) {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        } else {
            table.deselectAll(nil)
        }
        if let place, let row = readers.firstIndex(where: { $0.reader.user == place.user }) {
            table.layoutSubtreeIfNeeded()
            let y = table.rect(ofRow: row).minY - place.offset
            readerList.contentView.scroll(to: NSPoint(x: 0, y: y))
            readerList.reflectScrolledClipView(readerList.contentView)
        }
        await finishPage()
    }

    /// Keep a selected reader at the same height on Reload. After a manual scroll, anchor the
    /// first visible reader instead. At the top, leave space for the newest arrivals.
    private func readingPosition() -> (user: UserId, offset: CGFloat)? {
        let visible = readerList.documentVisibleRect
        let range = table.rows(in: visible)
        guard range.length > 0 else { return nil }
        let row = NSLocationInRange(table.selectedRow, range) ? table.selectedRow : range.location
        guard readers.indices.contains(row), row == table.selectedRow || visible.minY > 0 else { return nil }
        return (readers[row].reader.user, table.rect(ofRow: row).minY - visible.minY)
    }

    /// Names the next page of the order taken; before the order was taken (a failed open), takes it.
    package func loadMore() async {
        guard let order else {
            await open()
            return
        }
        guard !loading, readers.count < order.count else {
            return
        }
        loading = true
        drawFooter()
        let slice = Array(order[readers.count..<min(readers.count + Self.pageSize, order.count)])
        let named = await source.names(slice)
        loading = false
        guard let named, named.count == slice.count else {
            failed = true
            drawFooter()
            return
        }
        failed = false
        let selection = table.selectedRowIndexes
        readers += named
        table.reloadData()
        table.selectRowIndexes(selection, byExtendingSelection: false)
        await finishPage()
    }

    private func finishPage() async {
        fitReaderList()
        wantPhotos?(Set(readers.compactMap(\.avatar).map { PersonPhoto(uri: $0, pixels: TimelinePeoplePhotos.rowPixels) }))
        await lookForNewReaders()
        drawFooter()
    }

    /// Counts the people who have read the message since the order was taken.
    private func lookForNewReaders() async {
        guard let order else {
            return
        }
        let taking = takings
        guard let now = await source.order(), taking == takings else {
            return
        }
        let listed = Set(order.map(\.user))
        newSince = now.filter { !listed.contains($0.user) }.count
    }

    /// Follows the room's read positions from now until the sheet goes: each move looks for new readers again and says
    /// them in the footer; the rows stay as they are until Reload.
    private func follow() {
        guard followed == nil, let changes = source.changes?() else {
            return
        }
        followed = changes
        following.spawn { [weak self] in
            for await _ in changes.wakeups where changes.moved() {
                await self?.lookAfterMove()
            }
        }
    }

    /// The sheet closed: it follows the room's read positions no more, and its feed subscription goes.
    package func stopFollowing() {
        parentResize = nil
        following.cancelAll()
        followed = nil
        let waiting = lookWaiters
        lookWaiters.removeAll()
        for waiter in waiting {
            _ = waiter.resumer.resume(returning: ())
        }
    }

    /// A read position moved: the sheet looks for new readers and says what it found.
    private func lookAfterMove() async {
        await lookForNewReaders()
        drawFooter()
        looksAfterMoves += 1
        let done = lookWaiters.filter { $0.past < looksAfterMoves }
        lookWaiters.removeAll { $0.past < looksAfterMoves }
        for waiter in done {
            _ = waiter.resumer.resume(returning: ())
        }
    }

    /// Returns once a moved read position made the sheet look more than `count` times (`looksAfterMoves`), the look
    /// done; at once when the sheet follows no read positions, or when the waiting task is cancelled.
    package func untilLooked(past count: Int) async {
        guard followed != nil, looksAfterMoves <= count else {
            return
        }
        await TrackedContinuation.wait(endingOnCancelWith: ()) { (resumer: TrackedResumer<Void, Never>) in
            lookWaiters.append((count, resumer))
        }
    }

    /// Takes pictures decoded since, in place of the default avatars.
    package func showPhotos(_ decoded: [PersonPhoto: CGImage]) {
        let before = photos.count
        photos.merge(decoded) { _, new in new }
        if photos.count != before || !decoded.isEmpty {
            table.reloadData(forRowIndexes: IndexSet(readers.indices), columnIndexes: IndexSet(integer: 0))
        }
    }

    /// The footer: the failure and Try Again; else "3 more since you opened this" and Reload; else "Showing 200 of 1,240"
    /// and Load More while readers remain; nothing once all are shown.
    private func drawFooter() {
        let remaining = order.map { readers.count < $0.count } ?? false
        tryAgainButton.isHidden = !failed
        reloadButton.isHidden = failed || newSince == 0
        loadMoreButton.isHidden = failed || !remaining
        loadMoreButton.isEnabled = !loading
        tryAgainButton.isEnabled = !loading
        if failed {
            showing.stringValue = L10n.seenByCouldNotRead()
        } else if newSince > 0 {
            showing.stringValue = L10n.seenByNewSince(count: newSince)
        } else if remaining, let order {
            showing.stringValue = L10n.seenByShowing(shown: Self.number(readers.count), total: Self.number(order.count))
        } else {
            showing.stringValue = ""
        }
        showing.isHidden = showing.stringValue.isEmpty
        fitReaderList()
    }

    /// A count with its separators.
    private static func number(_ value: Int) -> String {
        NumberFormatter.localizedString(from: NSNumber(value: value), number: .decimal)
    }

    package func rowWords(_ index: Int) -> (name: String, time: String) {
        let reader = readers[index]
        return (MessageMenuReceipts.displayName(of: reader), MessageMenuReceipts.time(of: reader, times: times, today: today))
    }

    /// What row `index`'s avatar shows: the person's picture once decoded, else their default avatar.
    package func rowFace(_ index: Int) -> AvatarContent {
        let reader = readers[index]
        return TimelinePeoplePhotos.content(of: reader.avatar, user: reader.reader.user.rawValue, in: photos)
    }

    // MARK: The list

    /// One row per reader named.
    package func numberOfRows(in tableView: NSTableView) -> Int {
        readers.count
    }

    /// A reader's row: picture, name and time.
    package func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let words = rowWords(row)
        let portrait = AvatarView(side: ReceiptReaderList.rowVariant.leadingSide, surface: .card)
        portrait.show(rowFace(row))
        let reader = readers[row]
        return ReceiptReaderList.Cell(
            portrait: portrait, name: words.name, time: words.time,
            spoken: MessageMenuReceipts.spoken(reader, time: words.time), handle: reader.identity?.compact,
            nameFont: FormKit.dialogButtonFont, nameInk: FabricColor.color(.nameText),
            timeFont: FormKit.metaFont, timeInk: FabricColor.color(.metaText))
    }

    /// A row was clicked: the person's profile card opens.
    @objc private func rowClicked() {
        open(row: table.clickedRow)
    }

    /// Opens the profile card of row `row`'s person.
    private func open(row: Int) {
        guard readers.indices.contains(row) else {
            return
        }
        openPerson?(readers[row].reader.user)
    }

    /// Load More was pressed.
    @objc private func loadMorePressed() {
        tasks.spawn { [weak self] in await self?.loadMore() }
    }

    /// Try Again was pressed: the read that failed runs again.
    @objc private func tryAgainPressed() {
        if retryRefresh { reloadPressed() } else { loadMorePressed() }
    }

    /// Reload was pressed: the order is taken again, with everyone who has read the message now.
    @objc private func reloadPressed() {
        tasks.spawn { [weak self] in await self?.open() }
    }

    /// Done closes the sheet.
    @objc private func donePressed() {
        cancel()
    }
}
