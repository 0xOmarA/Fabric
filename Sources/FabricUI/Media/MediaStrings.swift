internal import FabricStrings

/// The texts of the gallery and the media viewers (ES 1.5, 1.8.1), read through the generated `L10n` functions.
nonisolated enum MediaStrings {
    /// The title of a room's media gallery window.
    static var galleryTitle: String { L10n.galleryTitle() }
    /// The gallery filter that shows every kind.
    static var filterAll: String { L10n.galleryFilterAll() }
    /// The gallery filter for images.
    static var filterImages: String { L10n.galleryFilterImages() }
    /// The gallery filter for videos.
    static var filterVideos: String { L10n.galleryFilterVideos() }
    /// The gallery filter for audio.
    static var filterAudio: String { L10n.galleryFilterAudio() }
    /// The gallery filter for other files.
    static var filterFiles: String { L10n.galleryFilterFiles() }
    /// The text of a gallery with no entries and nothing more to load.
    static var empty: String { L10n.galleryEmpty() }
    /// The text while the gallery asks the server for older messages.
    static var loadingHistory: String { L10n.galleryLoadingHistory() }
    /// The button that continues a search through older messages.
    static var loadMore: String { L10n.galleryLoadMore() }
    /// The text when the server cannot provide older history.
    static var historyUnavailable: String { L10n.galleryHistoryUnavailable() }
    /// The text when the gallery's store read failed.
    static var readFailed: String { L10n.galleryReadFailed() }
    /// The spoken kind of an image entry.
    static var kindImage: String { L10n.mediaKindImage() }
    /// The spoken kind of a video entry.
    static var kindVideo: String { L10n.mediaKindVideo() }
    /// The spoken kind of an audio entry.
    static var kindAudio: String { L10n.mediaKindAudio() }
    /// The spoken kind of a file entry.
    static var kindFile: String { L10n.mediaKindFile() }
    /// The text when a file could not be opened and nothing more is known.
    static var openFailed: String { L10n.mediaOpenFailed() }
    /// The text when the message names no file to open.
    static var openNoFile: String { L10n.mediaOpenNoFile() }
    /// The text when the download failed on the network.
    static var openNetwork: String { L10n.mediaOpenNetwork() }
    /// The text when the server refused the file's size.
    static var openTooLarge: String { L10n.mediaOpenTooLarge() }
    /// The text when the sender has not finished uploading the file.
    static var openNotReady: String { L10n.mediaOpenNotReady() }
    /// The text when the downloaded bytes do not match what the sender uploaded.
    static var openDamaged: String { L10n.mediaOpenDamaged() }
    /// The text when the encrypted file cannot be decrypted.
    static var openCannotDecrypt: String { L10n.mediaOpenCannotDecrypt() }
    /// The text when Fabric cannot store the file.
    static var openStorage: String { L10n.mediaOpenStorage() }
}
