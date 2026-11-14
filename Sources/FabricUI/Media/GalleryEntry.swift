package import FabricCore
package import FabricPresentation
package import FabricProtocol

/// Which kinds of media a gallery lists.
nonisolated package enum GalleryFilter: Sendable, Equatable, CaseIterable {
    /// Images, videos, audio and files.
    case all
    /// Images only.
    case images
    /// Videos only.
    case videos
    /// Audio only.
    case audio
    /// Files that are none of the above.
    case files
    /// Images and videos: the Files tab's Photos & Videos with its filter on All (DESIGN 3.13.8).
    case photosAndVideos
    /// Audio and files: the Files tab's Documents (DESIGN 3.13.8).
    case documents

    /// The filters the gallery window's bar offers, in order.
    static let windowFilters: [GalleryFilter] = [.all, .images, .videos, .audio, .files]

    /// Whether the filter lists media of `kind`; stickers belong to the timeline and are never listed.
    func admits(_ kind: MediaKind) -> Bool {
        switch (self, kind) {
        case (.all, .image), (.all, .video), (.all, .audio), (.all, .file): true
        case (.images, .image), (.videos, .video), (.audio, .audio), (.files, .file): true
        case (.photosAndVideos, .image), (.photosAndVideos, .video), (.documents, .audio), (.documents, .file): true
        case (.all, .sticker), (.images, _), (.videos, _), (.audio, _), (.files, _), (.photosAndVideos, _), (.documents, _): false
        }
    }

    /// The label of the filter's button.
    var label: String {
        switch self {
        case .all: MediaStrings.filterAll
        case .images: MediaStrings.filterImages
        case .videos: MediaStrings.filterVideos
        case .audio: MediaStrings.filterAudio
        case .files: MediaStrings.filterFiles
        case .photosAndVideos: MediaStrings.photosAndVideos
        case .documents: MediaStrings.documents
        }
    }
}

/// One file of a room as the gallery lists it: an unredacted media message of the room's main timeline.
///
/// The entry keeps the media fields as sent, so a viewer can fetch the original through the media repository and
/// the gallery can evict every content URI of the message when a redaction removes it (MEDIA-09).
nonisolated package struct GalleryEntry: Sendable, Equatable, Identifiable {
    /// The message's event ID.
    package let id: EventId
    /// Image, video, audio or file.
    package let kind: MediaKind
    /// Who sent it.
    package let sender: SenderLabel
    /// `origin_server_ts`, display only.
    package let timestamp: ServerInstant
    /// The time as shown.
    package let time: String
    /// The file name or description.
    package let name: UserText
    /// The media fields as sent.
    package let media: MediaMessage

    /// The entry of a timeline media item (the gallery's own rows, and a media row the timeline opens).
    package init(_ item: MediaItem) {
        id = item.header.event
        kind = item.kind
        sender = item.header.senderLabel
        timestamp = item.header.timestamp
        time = item.header.time
        name = item.body
        media = item.media
    }

    /// The name a save panel offers for the entry's original: the message's file name as sent.
    package var saveName: String {
        name.revealForDisplay()
    }

    /// Every content URI of the message: the file and its thumbnail, plain and encrypted forms, without
    /// duplicates, in a fixed order. A redaction evicts all of them.
    package var uris: [MxcUri] {
        var seen: [MxcUri] = []
        let candidates: [MxcUri?] = [media.url, media.file?.url, media.info?.thumbnailUrl, media.info?.thumbnailFile?.url]
        for case let uri? in candidates where !seen.contains(uri) {
            seen.append(uri)
        }
        return seen
    }

    /// What a screen reader says for the entry: the kind, the name, the sender and the time.
    package var spokenDescription: String {
        let spokenKind: String =
            switch kind {
            case .image, .sticker: MediaStrings.kindImage
            case .video: MediaStrings.kindVideo
            case .audio: MediaStrings.kindAudio
            case .file: MediaStrings.kindFile
            }
        let spokenSender: String =
            switch sender {
            case .named(let name): name.revealForDisplay()
            case .userId(let user): user.rawValue
            }
        return [spokenKind, name.revealForDisplay(), spokenSender, time].joined(separator: ", ")
    }
}
