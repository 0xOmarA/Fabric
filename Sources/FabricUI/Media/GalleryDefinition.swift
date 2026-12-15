package import FabricCore
package import FabricE2EE
internal import FabricMedia
package import FabricPresentation
package import FabricStore
internal import FabricSync
internal import FabricRichText

/// The live query behind a room's media gallery (MEDIA-09; ES 1.5, DC 7.8).
///
/// The gallery is a query over the same stored timeline the room shows, not a second timeline: one reader
/// snapshot walks the room's main sequence from the live end toward older rows in windows of 400 rows, the
/// timeline's own builder classifies every candidate (decrypted payloads and confirmed edits included, so an
/// encrypted file is found like a clear one), and the media items that pass the filter become entries. A redacted
/// event builds as a redacted row, so it can never be listed, and its ID is reported so the model can evict what
/// it had cached. The walk stops at the first gap, where the model asks DC's pagination to continue, so the
/// gallery extends the room's history through the room's own gap machinery and never creates a gap of its own.
///
/// The read costs one snapshot however many windows it walks, and a scan budget (`GalleryDepth`) bounds it for
/// rooms with very long histories; reaching the budget reads as "more stored" and the model raises it on demand.
nonisolated package struct GalleryDefinition: LiveQueryDefinition {
    /// This device of the account, for the timeline builder's authorship and authenticity marks.
    package let own: OwnDevice

    /// A definition for the galleries of `own`'s account.
    package init(own: OwnDevice) {
        self.own = own
    }

    /// Room changes that can affect a gallery entry or its sender.
    private static let roomInputs: Set<InputKind> = [.timeline, .relations, .redactions, .decryption, .summary, .membership]

    /// The timeline also consults ignored users and device trust before it discloses a message.
    package var interest: Set<InputKind> {
        Self.roomInputs.union([.accountData, .trust])
    }

    /// Changes inside the room (or account-wide) concern the gallery.
    package func touches(_ changes: DirtySet, parameters: GalleryParameters) -> Bool {
        ChangeMatch.touches(changes, kinds: Self.roomInputs, room: parameters.room)
            || !changes.restricted(to: [.accountData], .room(parameters.room)).isEmpty
            || ChangeMatch.touches(changes, kinds: [.trust])
    }

    /// The windows of the room's main sequence from the live end back to the first gap, the start of history or the
    /// scan budget, read in one snapshot.
    package func read(_ parameters: GalleryParameters, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> GalleryScan {
        try read(parameters, prior: .nothingShown, in: snapshot)
    }

    /// Extend a listing from its oldest cursor only if it belongs to this exact snapshot.
    /// Any intervening write, including an edit or removal, requires a walk from the live end.
    package func read(
        _ parameters: GalleryParameters, prior: Prior<GalleryOutput>, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> GalleryScan {
        let timeline = TimelineDefinition(own: own)
        var pages: [TimelinePage] = []
        var anchor = TimelineAnchor.liveEnd
        var remaining = parameters.depth.pages
        var prefix: GalleryOutput?
        if case .shown(let output) = prior, let continuation = output.continuation, continuation.version == snapshot.version,
            continuation.parameters.depth.pages < remaining, continuation.parameters.scanning(parameters.depth) == parameters
        {
            prefix = output
            anchor = .before(continuation.cursor)
            remaining -= continuation.parameters.depth.pages
        }
        while pages.count < remaining {
            let page = try timeline.readForGallery(parameters.window(at: anchor), includingLinks: parameters.listsLinks, in: snapshot)
            pages.append(page)
            guard !Task.isCancelled, let next = Self.cursorBefore(page) else {
                break
            }
            anchor = .before(next)
        }
        return GalleryScan(pages: pages, prefix: prefix, version: snapshot.version)
    }

    /// The entries and redactions of the scan, newest first, and what lies before the oldest window.
    package func build(_ scan: GalleryScan, parameters: GalleryParameters, prior: Prior<GalleryOutput>) -> GalleryOutput {
        let timeline = TimelineDefinition(own: own)
        var entries = scan.prefix?.entries ?? []
        var links = scan.prefix?.links ?? []
        var seenLinks = Set(links)
        var redacted = scan.prefix?.redacted ?? []
        var older = OlderHistory.nothingStored
        var rows = scan.prefix?.scannedRows ?? 0
        for page in scan.pages {
            let window = timeline.build(page, parameters: parameters.window(at: .liveEnd), prior: .nothingShown)
            rows += page.scannedRows
            older = window.older
            for item in window.items.reversed() {
                switch item.content {
                // Media from a device its sender has not cross-signed stays out, as its row stays collapsed
                // (`UnverifiedDeviceHold`).
                case .media(let media) where parameters.filter.admits(media.kind) && media.header.disclosure == .shown:
                    entries.append(GalleryEntry(media))
                case .message(let message) where parameters.listsLinks && message.header.disclosure == .shown:
                    for link in MessageLinks.links(in: message.document) where link.placement == .prose {
                        guard let url = try? LinkURL(link.text), case .web(let scheme, _) = url.destination,
                              scheme == .http || scheme == .https else { continue }
                        let entry = GalleryLink(event: message.header.event, url: url)
                        if seenLinks.insert(entry).inserted { links.append(entry) }
                    }
                case .redacted(let header):
                    redacted.insert(header.event)
                case .media, .message, .location, .call, .verificationRequest, .poll, .stateChange, .collapsedRun, .awaitingDecryption,
                    .undecryptable, .unsupported, .gap, .windowEdge, .boundary, .daySeparator, .readMarker, .outgoing, .fromUnverifiedDevice:
                    continue
                }
            }
        }
        var result = GalleryOutput(entries: entries, redacted: redacted, older: older, scannedRows: rows, links: links)
        if case .stored = older, let last = scan.pages.last, let cursor = Self.cursorBefore(last) {
            result.continuation = GalleryContinuation(parameters: parameters, version: scan.version, cursor: cursor)
        }
        return result
    }

    /// The cursor of the window's first row when more stored rows may lie before it: the first row is an event and
    /// the window is full. A gap, a boundary or a short window ends the walk.
    private static func cursorBefore(_ page: TimelinePage) -> WindowCursor? {
        guard let first = page.rows.first, case .event = first.content, page.scannedRows >= TimelineRows.maximum.value,
            case .main(let cursor) = first.cursor
        else {
            return nil
        }
        return cursor
    }
}

/// What a gallery asks for.
nonisolated package struct GalleryParameters: Sendable, Equatable {
    /// The room.
    package let room: RoomId
    /// Which kinds are listed.
    package let filter: GalleryFilter
    /// How far back one read may walk.
    package let depth: GalleryDepth
    /// The formatter of the times the entries show.
    package let formatter: TimeFormatter
    /// Whether the All view also includes links.
    package let includesLinks: Bool

    /// Whether the current filter asks for links.
    var listsLinks: Bool { filter == .links || (includesLinks && filter == .all) }

    /// Parameters from their parts.
    package init(room: RoomId, filter: GalleryFilter, depth: GalleryDepth, formatter: TimeFormatter, includesLinks: Bool = false) {
        self.room = room
        self.filter = filter
        self.depth = depth
        self.formatter = formatter
        self.includesLinks = includesLinks
    }

    /// These parameters with another filter.
    func filtered(by filter: GalleryFilter) -> GalleryParameters {
        GalleryParameters(room: room, filter: filter, depth: depth, formatter: formatter, includesLinks: includesLinks)
    }

    /// These parameters with another scan budget.
    func scanning(_ depth: GalleryDepth) -> GalleryParameters {
        GalleryParameters(room: room, filter: filter, depth: depth, formatter: formatter, includesLinks: includesLinks)
    }

    /// The timeline window at `anchor` in the gallery's room.
    func window(at anchor: TimelineAnchor) -> TimelineParameters {
        TimelineParameters(room: room, thread: .main, anchor: anchor, rows: .maximum, formatter: formatter)
    }
}

/// How many windows of 400 rows one gallery read may walk: 25 windows, 10,000 rows, to begin with, and 25 more for
/// each request for older media.
nonisolated package struct GalleryDepth: Sendable, Equatable {
    /// The windows added by each request.
    package static let step = 25
    /// The first budget.
    package static let initial = GalleryDepth(pages: step)

    /// The number of windows, at least one.
    package let pages: Int

    /// A budget of `pages` windows, at least one.
    package init(pages: Int) {
        self.pages = max(pages, 1)
    }

    /// The budget after one more request for older media.
    package var deeper: GalleryDepth {
        GalleryDepth(pages: pages + Self.step)
    }
}

/// The windows one snapshot read.
nonisolated package struct GalleryScan: Sendable {
    /// The windows, newest first.
    package let pages: [TimelinePage]
    /// Already scanned output in the exact same snapshot, when looking further back.
    let prefix: GalleryOutput?
    /// The version shared by the prefix and every window.
    let version: StoreVersion
}

/// The boundary of a listing that stopped at its scan budget.
nonisolated struct GalleryContinuation: Sendable, Equatable {
    let parameters: GalleryParameters
    let version: StoreVersion
    let cursor: WindowCursor
}

/// What a gallery shows.
nonisolated package struct GalleryOutput: Sendable, Equatable {
    /// The files, newest first.
    package let entries: [GalleryEntry]
    /// The events of the scanned range that are redacted, whatever their kind.
    package let redacted: Set<EventId>
    /// What lies before the oldest scanned row.
    package let older: OlderHistory
    /// How many stored rows the read walked, for diagnostics and the footprint check.
    package let scannedRows: Int
    /// Website links in the same order as the scanned messages.
    package var links: [GalleryLink] = []
    /// Enough to continue the walk without retaining any timeline pages.
    var continuation: GalleryContinuation?

    /// Every segment shares the same scan boundary, edits and redactions.
    func filtered(by filter: GalleryFilter) -> GalleryOutput {
        if filter == .all { return self }
        return GalleryOutput(
            entries: filter == .links ? [] : entries.filter { filter.admits($0.kind) },
            redacted: redacted, older: older, scannedRows: scannedRows, links: filter == .links ? links : [])
    }
}
