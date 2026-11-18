package import FabricCore
package import FabricE2EE
package import FabricPresentation
internal import FabricStore
internal import FabricSync

/// The Recent Photos of the suggestions panel (DESIGN.md 3.6.2): the newest images of the account's most recently
/// opened conversations, from the gallery query (ES 5.1), read in one snapshot off the main actor.
///
/// Each conversation's newest window of its main timeline (400 rows) is classified by the timeline's own builder, as the
/// gallery reads it, so an encrypted image is found like a clear one and a redacted one never is; the images are
/// listed newest first across the conversations, at most `limit`.
///
/// ```swift
/// let photos = await SearchRecentPhotos(reader: readers, own: device, formatter: formatter).photos(in: recents, limit: 24)
/// ```
nonisolated package struct SearchRecentPhotos: Sendable {
    /// The account's snapshots.
    private let reader: any SnapshotReading
    /// The account's device, for the timeline builder's authorship and authenticity marks.
    private let own: OwnDevice
    /// The formatter of the rows' times.
    private let formatter: TimeFormatter

    /// Photos read through `reader` for `own`'s account.
    package init(reader: any SnapshotReading, own: OwnDevice, formatter: TimeFormatter) {
        self.reader = reader
        self.own = own
        self.formatter = formatter
    }

    /// The newest images of `rooms`, newest first, at most `limit`; an unreadable store lists none.
    @concurrent package func photos(in rooms: [RoomId], limit: Int) async -> [SearchPhoto] {
        guard !rooms.isEmpty, limit > 0 else {
            return []
        }
        let own = own
        let formatter = formatter
        do {
            return try await reader.read { snapshot throws(StoreFailure) -> [SearchPhoto] in
                let gallery = GalleryDefinition(own: own)
                let timeline = TimelineDefinition(own: own)
                var found: [SearchPhoto] = []
                for room in rooms {
                    let parameters = GalleryParameters(room: room, filter: .images, depth: GalleryDepth(pages: 1), formatter: formatter)
                    let scan = try gallery.read(parameters, in: snapshot)
                    for page in scan.pages {
                        let window = timeline.build(page, parameters: parameters.window(at: .liveEnd), prior: .nothingShown)
                        for item in window.items.reversed() {
                            guard case .media(let media) = item.content, media.kind == .image else {
                                continue
                            }
                            let photo = try RoomSummaryRead.memberAvatar(of: media.header.sender, in: room, snapshot: snapshot)
                            found.append(SearchPhoto(event: media.header.event, room: room, sender: Self.sender(of: media.header, photo: photo), media: media))
                        }
                    }
                }
                let newest = found.sorted { ($0.media?.header.timestamp ?? .init(milliseconds: 0)) > ($1.media?.header.timestamp ?? .init(milliseconds: 0)) }
                return Array(newest.prefix(limit))
            }.value
        } catch {
            return []
        }
    }

    /// The sender of a row: their user, named as the room names them, pictured by `photo`.
    private static func sender(of header: EventHeader, photo: MxcUri?) -> SearchSender {
        switch header.senderLabel {
        case .named(let name): SearchSender(user: header.sender, name: name.revealForDisplay(), photo: photo)
        case .userId(let user): SearchSender(user: user, name: user.rawValue, photo: photo)
        }
    }
}
