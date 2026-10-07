internal import FabricStrings

/// The base texts of the gallery and the media viewers (ES 1.5, 1.8.1), rendered through `L10nFormatter`.
///
/// Like `CallStrings`, these entries stand in for keys that W11.5 requests for `Localization/en.strings`
/// (`galleryTitle` and the rest); each entry names its future key, and an entry with an argument will become a
/// generated `L10n` function when its key lands.
nonisolated enum MediaStrings {
    /// Key `galleryTitle`: the title of a room's media gallery window.
    static var galleryTitle: String { text("Media and files") }
    /// Key `galleryFilterAll`: the gallery filter that shows every kind.
    static var filterAll: String { text("All") }
    /// Key `galleryFilterImages`: the gallery filter for images.
    static var filterImages: String { text("Images") }
    /// Key `galleryFilterVideos`: the gallery filter for videos.
    static var filterVideos: String { text("Videos") }
    /// Key `galleryFilterAudio`: the gallery filter for audio.
    static var filterAudio: String { text("Audio") }
    /// Key `galleryFilterFiles`: the gallery filter for other files.
    static var filterFiles: String { text("Files") }
    /// Key `galleryEmpty`: the text of a gallery with no entries and nothing more to load.
    static var empty: String { text("No media or files in this room") }
    /// Key `galleryLoadingHistory`: the text while the gallery asks the server for older messages.
    static var loadingHistory: String { text("Looking through older messages") }
    /// Key `galleryLoadMore`: the button that continues a search through older messages.
    static var loadMore: String { text("Load older media") }
    /// Key `galleryHistoryUnavailable`: the text when the server cannot provide older history.
    static var historyUnavailable: String { text("Older history is not available here") }
    /// Key `galleryReadFailed`: the text when the gallery's store read failed.
    static var readFailed: String { text("The gallery could not be read") }
    /// Key `mediaKindImage`: the spoken kind of an image entry.
    static var kindImage: String { text("Image") }
    /// Key `mediaKindVideo`: the spoken kind of a video entry.
    static var kindVideo: String { text("Video") }
    /// Key `mediaKindAudio`: the spoken kind of an audio entry.
    static var kindAudio: String { text("Audio") }
    /// Key `mediaKindFile`: the spoken kind of a file entry.
    static var kindFile: String { text("File") }
    /// Key `mediaOpenFailed`: the text when a file could not be opened and nothing more is known.
    static var openFailed: String { text("The file could not be opened") }
    /// Key `mediaOpenNoFile`: the text when the message names no file to open.
    static var openNoFile: String { text("This message has no file to open") }
    /// Key `mediaOpenNetwork`: the text when the download failed on the network.
    static var openNetwork: String { text("The file could not be downloaded. Check your connection and try again.") }
    /// Key `mediaOpenTooLarge`: the text when the server refused the file's size.
    static var openTooLarge: String { text("The server refused the file because it is too large") }
    /// Key `mediaOpenNotReady`: the text when the sender has not finished uploading the file.
    static var openNotReady: String { text("The file is not ready yet. Try again in a moment.") }
    /// Key `mediaOpenDamaged`: the text when the downloaded bytes do not match what the sender uploaded.
    static var openDamaged: String { text("The file is damaged: it does not match what the sender uploaded") }
    /// Key `mediaOpenCannotDecrypt`: the text when the encrypted file cannot be decrypted.
    static var openCannotDecrypt: String { text("The file could not be decrypted") }
    /// Key `mediaOpenStorage`: the text when Fabric cannot store the file.
    static var openStorage: String { text("Fabric could not store the file. Check the free space on this Mac.") }

    /// The base text `literal` through the formatter, which copies a template without placeholders as is.
    private static func text(_ literal: String) -> String {
        L10nFormatter.format(L10nTemplate(segments: [.literal(literal)]), arguments: [])
    }
}
