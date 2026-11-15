package import AppKit
internal import FabricCore
internal import FabricMedia
internal import FabricPresentation
internal import FabricSync

/// The gallery of one room (MEDIA-09; ES 1.8.1): a filter bar, a grid of the room's unredacted files, and a status
/// line with the control that continues the search through older messages.
///
/// The controller draws what `GalleryModel` holds and sends it three requests: change the filter, load older
/// media, and open an entry. Opening goes to `MediaViewing`, and a failure is handed to `onOpenFailure` for the
/// composition root to show. The grid is an AppKit collection view over a diffable data source keyed by event ID,
/// so an update that adds or removes a file moves only that cell.
package final class GalleryViewController: NSViewController {
    /// What the grid shows.
    private let model: GalleryModel
    /// Thumbnails and downloads.
    private let files: any MediaFiles
    /// Opens entries.
    private let viewing: MediaViewing
    /// Told when an entry could not be opened.
    private let onOpenFailure: (MediaOpenFailure) -> Void
    /// The tasks an open starts.
    private let tasks = ModelTasks()
    /// The filter bar.
    private let filterBar = NSSegmentedControl()
    /// The grid.
    private let grid = GalleryCollectionView()
    /// The status line.
    private let statusLabel = NSTextField(labelWithString: "")
    /// The button that continues the search through older messages.
    private let olderButton = NSButton(title: MediaStrings.loadMore, target: nil, action: nil)
    /// The cells' data.
    private var dataSource: NSCollectionViewDiffableDataSource<Int, EventId>?
    /// The entries by event, for the cell provider and the open action.
    private var entries: [EventId: GalleryEntry] = [:]
    /// The automatic download limit of the cells' pictures.
    private let limit: AutomaticDownloadLimit

    /// A controller over `model`; `files` serves thumbnails (originals only up to `limit`), `viewing` opens entries
    /// and `onOpenFailure` hears about the ones that failed.
    package init(
        model: GalleryModel, files: any MediaFiles, viewing: MediaViewing, limit: AutomaticDownloadLimit = AutomaticDownloadLimit(),
        onOpenFailure: @escaping (MediaOpenFailure) -> Void
    ) {
        self.model = model
        self.limit = limit
        self.files = files
        self.viewing = viewing
        self.onOpenFailure = onOpenFailure
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// The entries the grid shows, in order.
    package var shownEntries: [GalleryEntry] {
        dataSource?.snapshot().itemIdentifiers.compactMap { entries[$0] } ?? []
    }

    /// The status line's text.
    package var statusText: String {
        statusLabel.stringValue
    }

    /// Whether the "load older media" button is shown.
    package var offersOlder: Bool {
        !olderButton.isHidden
    }

    /// Builds the filter bar, the grid and the status line.
    override package func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 720, height: 520))
        root.setAccessibilityLabel(MediaStrings.galleryTitle)
        filterBar.segmentCount = GalleryFilter.windowFilters.count
        for (index, filter) in GalleryFilter.windowFilters.enumerated() {
            filterBar.setLabel(filter.label, forSegment: index)
        }
        filterBar.segmentStyle = .texturedRounded
        filterBar.trackingMode = .selectOne
        filterBar.selectedSegment = GalleryFilter.windowFilters.firstIndex(of: model.filter) ?? 0
        filterBar.target = self
        filterBar.action = #selector(filterChanged)
        filterBar.setVoiceOverLabel(MediaStrings.galleryTitle)
        let layout = NSCollectionViewFlowLayout()
        layout.itemSize = NSSize(width: 140, height: 140)
        layout.minimumInteritemSpacing = 8
        layout.minimumLineSpacing = 8
        layout.sectionInset = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        grid.collectionViewLayout = layout
        grid.isSelectable = true
        grid.register(GalleryItem.self, forItemWithIdentifier: GalleryItem.identifier)
        grid.onOpenSelection = { [weak self] in self?.openSelection() }
        dataSource = NSCollectionViewDiffableDataSource(collectionView: grid) { [weak self] collection, indexPath, id in
            let item = collection.makeItem(withIdentifier: GalleryItem.identifier, for: indexPath)
            guard let cell = item as? GalleryItem, let self, let entry = self.entries[id] else {
                return item
            }
            cell.configure(entry, files: self.files, limit: self.limit.bytes) { [weak self] opened in self?.open(opened) }
            return cell
        }
        let scroll = NSScrollView()
        scroll.documentView = grid
        scroll.hasVerticalScroller = true
        statusLabel.textColor = LegacyStyle.color(.secondaryLabel)
        olderButton.target = self
        olderButton.action = #selector(loadOlder)
        olderButton.isHidden = true
        let footer = NSStackView(views: [statusLabel, olderButton])
        footer.orientation = .horizontal
        footer.spacing = 12
        let stack = NSStackView(views: [filterBar, scroll, footer])
        stack.orientation = .vertical
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor), stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor), stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -20),
        ])
        view = root
        model.onUpdate = { [weak self] in self?.redraw() }
        redraw()
    }

    /// Draws the model's content: the cells, then the status line and the button.
    private func redraw() {
        let content = model.content
        entries = Dictionary(content.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var snapshot = NSDiffableDataSourceSnapshot<Int, EventId>()
        snapshot.appendSections([0])
        snapshot.appendItems(content.entries.map(\.id))
        dataSource?.apply(snapshot, animatingDifferences: false)
        let status = Self.status(of: content, backward: model.backward)
        statusLabel.stringValue = status.text
        olderButton.isHidden = !status.offersOlder
    }

    /// Asks the model to list another set of kinds.
    @objc private func filterChanged() {
        let filters = GalleryFilter.windowFilters
        guard filters.indices.contains(filterBar.selectedSegment) else {
            return
        }
        model.setFilter(filters[filterBar.selectedSegment])
    }

    /// Asks the model to continue through older messages.
    @objc private func loadOlder() {
        model.loadOlder()
    }

    /// Opens the selected cell's entry.
    private func openSelection() {
        guard let index = grid.selectionIndexPaths.first, let id = dataSource?.itemIdentifier(for: index), let entry = entries[id] else {
            return
        }
        open(entry)
    }

    /// Opens `entry` in its viewer; a failure goes to `onOpenFailure`.
    private func open(_ entry: GalleryEntry) {
        let viewing = viewing
        tasks.spawn { [weak self] in
            if case .failed(let failure) = await viewing.open(entry) {
                self?.onOpenFailure(failure)
            }
        }
    }

    /// The status line and whether the older-media button shows, from what the model holds.
    private static func status(of content: GalleryContent, backward: PaginationActivity) -> GalleryStatus {
        switch content {
        case .loading:
            return GalleryStatus(text: MediaStrings.loadingHistory, offersOlder: false)
        case .failed:
            return GalleryStatus(text: MediaStrings.readFailed, offersOlder: false)
        case .loaded(let output, _), .failedKeeping(let output, _, _):
            switch (backward, output.older) {
            case (.loading, _): return GalleryStatus(text: MediaStrings.loadingHistory, offersOlder: false)
            case (.unavailable, _): return GalleryStatus(text: MediaStrings.historyUnavailable, offersOlder: true)
            case (.failing, _): return GalleryStatus(text: MediaStrings.readFailed, offersOlder: true)
            case (.idle, .gap): return GalleryStatus(text: MediaStrings.loadingHistory, offersOlder: true)
            case (.idle, .stored): return GalleryStatus(text: "", offersOlder: true)
            case (.idle, .boundary), (.idle, .nothingStored):
                return GalleryStatus(text: output.entries.isEmpty ? MediaStrings.empty : "", offersOlder: false)
            }
        }
    }
}

/// What the status line says and whether the older-media button shows.
private struct GalleryStatus {
    /// The text.
    let text: String
    /// Whether the button shows.
    let offersOlder: Bool
}

/// The grid, which opens the selected cell on Return and Space.
private final class GalleryCollectionView: NSCollectionView {
    /// Called for Return and Space.
    var onOpenSelection: () -> Void = {}

    /// Opens the selection on Return or Space; every other key goes up the responder chain.
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case Self.returnKey, Self.spaceKey: onOpenSelection()
        default: super.keyDown(with: event)
        }
    }

    /// The key code of Return.
    private static let returnKey: UInt16 = 36
    /// The key code of Space.
    private static let spaceKey: UInt16 = 49
}
