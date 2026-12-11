package import FabricCore
package import FabricMedia
package import FabricPresentation
package import FabricProtocol
package import FabricRichText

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
    /// Links from messages.
    case links

    /// Whether the filter lists media of `kind`; stickers belong to the timeline and are never listed.
    func admits(_ kind: MediaKind) -> Bool {
        switch (self, kind) {
        case (.all, .image), (.all, .video), (.all, .audio), (.all, .file): true
        case (.images, .image), (.videos, .video), (.audio, .audio), (.files, .file): true
        case (.photosAndVideos, .image), (.photosAndVideos, .video), (.documents, .audio), (.documents, .file): true
        case (.all, .sticker), (.images, _), (.videos, _), (.audio, _), (.files, _), (.photosAndVideos, _), (.documents, _), (.links, _): false
        }
    }
}

/// A website shared in a conversation, keyed by its message and destination.
nonisolated package struct GalleryLink: Sendable, Hashable {
    /// The message containing the link.
    package let event: EventId
    /// The web destination displayed to the user.
    package let url: LinkURL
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
    /// The timeline's item of the message, which the media viewer shows (DESIGN.md C71).
    package let item: MediaItem

    /// The entry of a timeline media item (the gallery's own rows, and a media row the timeline opens).
    package init(_ item: MediaItem) {
        id = item.header.event
        kind = item.kind
        sender = item.header.senderLabel
        timestamp = item.header.timestamp
        time = item.header.time
        name = item.body
        media = item.media
        self.item = item
    }

    /// The one name the file is shown and written under (`MediaMessage.fileName(body:)`): `filename`, else the body, made
    /// safe; the save panel offers it, and a drag, a share and Quick Look's title use it.
    package var fileName: SafeFileName {
        media.fileName(body: name.revealForDisplay())
    }

    /// The name every label shows for the entry, as it was sent (`fileName`): the message row, the viewer, the Files
    /// tab's row, the gallery cell and search's preview title. What reaches the system is `saveName`.
    package var shownName: String {
        fileName.value
    }

    /// The name the entry's original reaches the system under before any byte is fetched: `fileName` with the extension
    /// of the message's declared type when the name has none or names no particular type (`OpenedFileName.suggested`), so
    /// a picture sent as "IMG_0042" with `image/png` is saved, shared and dragged as "IMG_0042.png" (row C8). The window
    /// and the viewer show `fileName`, the name as it was sent.
    package var typedFileName: SafeFileName {
        OpenedFileName.suggested(fileName, declared: media.info?.mimeType ?? .absent)
    }

    /// The name Save offers for the entry's original (`typedFileName`).
    package var suggestedSaveName: String {
        typedFileName.value
    }

    /// The name every path that hands the entry's original to the system writes it under: Save, Share, a drag out of the
    /// Files tab, the opened file Quick Look and the player get, and the question before opening a received file, which
    /// asks about that file (`typedFileName`). Never a label: labels show `shownName`.
    package var saveName: String {
        typedFileName.value
    }

    /// What the file's name and declared type say about it: a file macOS would run, or a type that differs from the
    /// name's; nil for an ordinary file.
    package var warning: ReceivedFileWarning? {
        ReceivedFileWarning.of(name: fileName, declared: media.info?.mimeType ?? .absent)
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
