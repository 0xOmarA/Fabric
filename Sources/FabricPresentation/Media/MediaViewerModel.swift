package import FabricCore
package import FabricProtocol

/// One picture the media viewer shows (DESIGN.md C71): an image or a video of a conversation, with what its header
/// says about it.
nonisolated package struct MediaViewerItem: Sendable, Equatable, Identifiable {
    /// The message's event.
    package let id: EventId
    /// Whether it is a still or animated image, or a video.
    package let kind: MediaViewerKind
    /// The message as the timeline holds it, which the window fetches the original of.
    package let media: MediaItem
    /// The declared size in pixels (`info.w`, `info.h`), when the event gives a valid one.
    package let declaredSize: MediaViewerSize?

    /// The item of a timeline media message; nil for what the viewer never shows (stickers, audio, files).
    package init?(_ media: MediaItem) {
        guard let kind = MediaViewerKind(media.kind) else {
            return nil
        }
        id = media.header.event
        self.kind = kind
        self.media = media
        switch media.media.info?.size {
        case .valid(let size): declaredSize = MediaViewerSize(width: Double(size.width), height: Double(size.height))
        case .invalid, .absent, .none: declaredSize = nil
        }
    }

    /// The file name line's text (`MediaMessage.fileName(body:)`), never the caption.
    package var fileName: String {
        media.media.fileName(body: media.body.revealForDisplay()).value
    }

    /// The sender's name as the row shows it.
    package var senderName: String {
        switch media.header.senderLabel {
        case .named(let name): name.revealForDisplay()
        case .userId(let user): user.rawValue
        }
    }

    /// The sender.
    package var sender: UserId {
        media.header.sender
    }

    /// The time as the row shows it.
    package var time: String {
        media.header.time
    }
}

/// A size in points or pixels, as the viewer's model measures pictures and the space they show in.
nonisolated package struct MediaViewerSize: Sendable, Equatable {
    /// The width.
    package var width: Double
    /// The height.
    package var height: Double

    /// A size of `width` by `height`.
    package init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }
}

extension MediaItem {
    /// A link preview's picture (`og:image`, stored by the server at `uri`, declared `size`) of the message `header`, as
    /// the media viewer shows it (DESIGN.md C71): an image named `title`, sent by the message's sender at its time, which
    /// the viewer fetches through the account's media like any picture. It is no message of the conversation, so it opens
    /// alone.
    package static func linkPicture(of header: EventHeader, uri: MxcUri, size: DeclaredSize, title: String) -> MediaItem {
        MediaItem(
            header: header, kind: .image, media: MediaMessage(url: uri, info: MediaInfo(size: size)), body: UserText(title), caption: nil,
            reply: .none, mentionsOfYou: .unmentioned)
    }
}

/// What kind of picture an item is.
nonisolated package enum MediaViewerKind: Sendable, Hashable {
    /// `m.image`, still or animated.
    case image
    /// `m.video`.
    case video

    /// The viewer's kind of a timeline media kind: images and video only (C71). Stickers, audio and files never open
    /// the viewer.
    package init?(_ kind: MediaKind) {
        switch kind {
        case .image: self = .image
        case .video: self = .video
        case .sticker, .audio, .file: return nil
        }
    }
}

/// The pictures the viewer pages through and the one it shows (C71): the opened message's picture, among the
/// conversation's images and videos in time order, so the previous picture is the older one.
nonisolated package struct MediaViewerSequence: Sendable, Equatable {
    /// The pictures, oldest first; never empty.
    package let items: [MediaViewerItem]
    /// The shown one.
    package private(set) var index: Int

    /// A sequence of `items` showing the one at `index`; nil when there is no such item.
    package init?(items: [MediaViewerItem], index: Int) {
        guard items.indices.contains(index) else {
            return nil
        }
        self.items = items
        self.index = index
    }

    /// The conversation's pictures among `rows` (a timeline's displayed rows, oldest first), showing `event`'s; nil when
    /// `event` is not a picture the viewer shows. A thread reply can be included among the conversation's own rows.
    package static func conversation(_ rows: [TimelineItem], opening event: EventId, including reply: MediaViewerItem? = nil) -> MediaViewerSequence? {
        var items = rows.compactMap { row -> MediaViewerItem? in
            guard case .media(let media) = row.content else {
                return nil
            }
            return MediaViewerItem(media)
        }
        if let reply {
            place(reply, among: &items)
        }
        guard let index = items.firstIndex(where: { $0.id == event }) else {
            return nil
        }
        return MediaViewerSequence(items: items, index: index)
    }

    /// Places a thread reply in timestamp order without duplicating a picture the room has already read.
    package static func place(_ reply: MediaViewerItem, among items: inout [MediaViewerItem]) {
        guard !items.contains(where: { $0.id == reply.id }) else {
            return
        }
        let position = items.firstIndex { $0.media.header.timestamp > reply.media.header.timestamp } ?? items.endIndex
        items.insert(reply, at: position)
    }

    /// The shown picture.
    package var current: MediaViewerItem {
        items[index]
    }

    /// Whether there is an older picture.
    package var hasPrevious: Bool {
        index > 0
    }

    /// Whether there is a newer picture.
    package var hasNext: Bool {
        index < items.count - 1
    }

    /// Moves to the older picture; false at the first.
    @discardableResult
    package mutating func previous() -> Bool {
        guard hasPrevious else {
            return false
        }
        index -= 1
        return true
    }

    /// Moves to the newer picture; false at the last.
    @discardableResult
    package mutating func next() -> Bool {
        guard hasNext else {
            return false
        }
        index += 1
        return true
    }

    /// The sequence over `newItems` (the conversation's pictures read again: older ones fetched, one removed), still
    /// showing the shown picture; when it is gone, the next of its old neighbours that is still there, else the previous
    /// one, as a removal does; nil when nothing is left.
    package func replacing(_ newItems: [MediaViewerItem]) -> MediaViewerSequence? {
        guard !newItems.isEmpty else {
            return nil
        }
        func place(of id: EventId) -> Int? {
            newItems.firstIndex { $0.id == id }
        }
        let neighbours = [current.id] + items[(index + 1)...].map(\.id) + items[..<index].reversed().map(\.id)
        let shown = neighbours.lazy.compactMap(place(of:)).first ?? min(index, newItems.count - 1)
        return MediaViewerSequence(items: newItems, index: shown)
    }

    /// The pictures of a room's gallery (`GalleryOutput.entries`, newest first) in the viewer's order, oldest first;
    /// stickers, audio and files are left out.
    package static func gallery(newestFirst items: [MediaItem]) -> [MediaViewerItem] {
        items.reversed().compactMap(MediaViewerItem.init)
    }

    /// The sequence without `event` (its message was removed): the shown picture moves to the next one, or the previous
    /// when it was the last; nil when nothing is left.
    package func removing(_ event: EventId) -> MediaViewerSequence? {
        guard let removed = items.firstIndex(where: { $0.id == event }) else {
            return self
        }
        var left = items
        left.remove(at: removed)
        guard !left.isEmpty else {
            return nil
        }
        let shown = removed < index ? index - 1 : min(index, left.count - 1)
        return MediaViewerSequence(items: left, index: shown)
    }
}

/// How far the original has come while the viewer shows the preview (C71's 3 pt bar).
nonisolated package enum MediaViewerProgress: Sendable, Equatable {
    /// Asked for, not yet arriving (queued, or the server not yet answering): the bar runs without a value.
    case waiting
    /// Bytes arriving: the fraction when the size is known, nil otherwise.
    case downloading(Double?)
    /// Arrived; checked, decrypted and decoded.
    case finishing
}

/// Where the shown picture stands (C71).
nonisolated package enum MediaViewerPhase: Sendable, Equatable {
    /// The original is on its way; the preview shows when there is one.
    case loading(MediaViewerProgress)
    /// The original shows.
    case shown
    /// The original cannot be had: why, in plain words, and whether Try Again may help.
    case failed(reason: String, canRetry: Bool)
}

/// Whether a video starts playing when it opens (C71): it does, with its sound, since the person opened it, except while
/// a call is connected, when it opens paused so the call is never talked over.
nonisolated package enum MediaViewerPlayback: Sendable, Equatable {
    /// It plays at once.
    case plays
    /// It waits for the person.
    case paused

    /// The start of a video opened while a call is `callConnected` or not.
    package static func start(callConnected: Bool) -> MediaViewerPlayback {
        callConnected ? .paused : .plays
    }
}
