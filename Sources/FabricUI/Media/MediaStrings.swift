internal import FabricStrings

/// The texts of the gallery and the media viewers (ES 1.5, 1.8.1), read through the generated `L10n` functions.
nonisolated enum MediaStrings {
    /// The Files tab's name.
    static var filesTab: String { L10n.headerTabFiles() }
    /// The VoiceOver name of the Files tab's switch.
    static var fileKinds: String { L10n.filesTabKinds() }
    /// The Files tab's segment of photos and videos.
    static var photosAndVideos: String { L10n.filesTabPhotosAndVideos() }
    /// The Files tab's segment of documents.
    static var documents: String { L10n.filesTabDocuments() }
    /// The Files tab's filter button.
    static var filter: String { L10n.filesTabFilter() }
    /// The filter menu's Photos.
    static var filterPhotos: String { L10n.filesTabFilterPhotos() }
    /// The filter menu's Videos.
    static var filterVisualVideos: String { L10n.filesTabFilterVideos() }
    /// The filter menu's All.
    static var filterVisualAll: String { L10n.filesTabFilterAll() }
    /// The count of `count` photos.
    static func photoCount(_ count: Int) -> String { L10n.filesTabPhotoCount(count: count) }
    /// The count of `count` videos.
    static func videoCount(_ count: Int) -> String { L10n.filesTabVideoCount(count: count) }
    /// The count of `count` photos and videos.
    static func itemCount(_ count: Int) -> String { L10n.filesTabItemCount(count: count) }
    /// The count of `count` documents.
    static func documentCount(_ count: Int) -> String { L10n.filesTabDocumentCount(count: count) }
    /// The empty Photos & Videos title.
    static var noPhotos: String { L10n.filesTabNoPhotos() }
    /// The empty Photos & Videos body.
    static var noPhotosBody: String { L10n.filesTabNoPhotosBody() }
    /// The empty Documents title.
    static var noDocuments: String { L10n.filesTabNoDocuments() }
    /// The empty Documents body.
    static var noDocumentsBody: String { L10n.filesTabNoDocumentsBody() }
    /// The failed state's title.
    static var filesReadFailed: String { L10n.filesTabReadFailed() }
    /// The failed state's body.
    static var filesReadFailedBody: String { L10n.filesTabReadFailedBody() }
    /// The failed state's button.
    static var tryAgain: String { L10n.filesTabTryAgain() }
    /// A document row's second line.
    static func documentLine(sender: String, day: String) -> String { L10n.filesTabDocumentLine(sender: sender, day: day) }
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
