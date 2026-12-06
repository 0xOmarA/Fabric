internal import FabricStrings

/// The texts of the gallery and the media viewers (ES 1.5, 1.8.1), read through the generated `L10n` functions.
nonisolated enum MediaStrings {
    /// The Files tab's name.
    static var filesTab: String { L10n.headerTabFiles() }
    /// The Files tab's accessible placeholder while the first page loads.
    static var loading: String { L10n.designLoading() }
    /// The VoiceOver name of the Files tab's switch.
    static var fileKinds: String { L10n.filesTabKinds() }
    /// The Files tab's segment of photos and videos.
    static var photosAndVideos: String { L10n.filesTabPhotosAndVideos() }
    /// The Files tab's segment of documents.
    static var documents: String { L10n.filesTabDocuments() }
    /// The Files tab's All pill.
    static var allPill: String { L10n.filesTabAllPill() }
    /// The Files tab's Files pill.
    static var filesPill: String { L10n.filesTabFilesPill() }
    /// The Files tab's Media pill.
    static var mediaPill: String { L10n.filesTabMediaPill() }
    /// The All view's photos and videos heading.
    static var mediaSection: String { L10n.filesTabMediaSection() }
    /// A section's See all.
    static var seeAll: String { L10n.filesTabSeeAll() }
    /// The search field's placeholder.
    static var search: String { L10n.filesTabSearch() }
    /// The search field's VoiceOver name.
    static var searchLabel: String { L10n.filesTabSearchLabel() }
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
    /// The empty Photos & Videos title with no filter, naming both kinds the segment holds.
    static var noPhotosOrVideos: String { L10n.filesTabNoPhotosOrVideos() }
    /// The empty Photos & Videos body.
    static var noPhotosBody: String { L10n.filesTabNoPhotosBody() }
    /// The empty Videos filter's heading.
    static var noVideos: String { L10n.filesTabNoVideos() }
    /// The empty Videos filter's explanation.
    static var noVideosBody: String { L10n.filesTabNoVideosBody() }
    /// The empty Photos filter's explanation.
    static var onlyPhotosBody: String { L10n.filesTabOnlyPhotosBody() }
    /// The empty Documents title.
    /// The empty All view's title.
    static var noFiles: String { L10n.filesTabNoFiles() }
    /// The empty All view's body.
    static var noFilesBody: String { L10n.filesTabNoFilesBody() }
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
    /// A file that is web content, which no viewer is given.
    static var openWebContent: String { L10n.mediaOpenWebContent() }
    /// The text when the message names no file to open.
    static var openNoFile: String { L10n.mediaOpenNoFile() }
    /// The text when the download failed on the network.
    static var openNetwork: String { L10n.mediaOpenNetwork() }
    /// The text when the server says the file is gone.
    static var openGone: String { L10n.mediaOpenGone() }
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
    /// The text when the server sent far more of the file than its message declared.
    static var openLargerThanDeclared: String { L10n.mediaOpenLargerThanDeclared() }
    /// The text when Copy Image found a picture too large to decode.
    static var copyTooLarge: String { L10n.mediaCopyTooLarge() }
    /// The viewer's text when the picture has more pixels than Fabric decodes.
    static var viewerTooLarge: String { L10n.mediaViewerTooLarge() }

    /// The media viewer's Save….
    static var viewerSave: String { L10n.mediaViewerSave() }
    /// The media viewer's Copy.
    static var viewerCopy: String { L10n.mediaViewerCopy() }
    /// The media viewer's Share.
    static var viewerShare: String { L10n.mediaViewerShare() }
    /// The media viewer's More.
    static var viewerMore: String { L10n.mediaViewerMore() }
    /// The media viewer's Close.
    static var viewerClose: String { L10n.mediaViewerClose() }
    /// The media viewer's older picture.
    static var viewerPrevious: String { L10n.mediaViewerPrevious() }
    /// The media viewer's newer picture.
    static var viewerNext: String { L10n.mediaViewerNext() }
    /// Zoom In.
    static var viewerZoomIn: String { L10n.mediaViewerZoomIn() }
    /// Zoom Out.
    static var viewerZoomOut: String { L10n.mediaViewerZoomOut() }
    /// Actual Size.
    static var viewerActualSize: String { L10n.mediaViewerActualSize() }
    /// Zoom to Fit.
    static var viewerZoomToFit: String { L10n.mediaViewerZoomToFit() }
    /// Show in Conversation.
    static var viewerShowInConversation: String { L10n.mediaViewerShowInConversation() }
    /// Open in Preview.
    static var viewerOpenInPreview: String { L10n.mediaViewerOpenInPreview() }
    /// Open in QuickTime Player.
    static var viewerOpenInQuickTime: String { L10n.mediaViewerOpenInQuickTime() }
    /// Try Again.
    static var viewerTryAgain: String { L10n.mediaViewerTryAgain() }
    /// The failure line of a picture.
    static var viewerFailedPicture: String { L10n.mediaViewerFailedPicture() }
    /// The failure line of a video.
    static var viewerFailedVideo: String { L10n.mediaViewerFailedVideo() }
    /// The loading bar's VoiceOver name.
    static var viewerLoading: String { L10n.mediaViewerLoading() }
    /// A fitted picture, for VoiceOver.
    static var viewerFitted: String { L10n.mediaViewerFitted() }
    /// Why Save, Copy and Share wait.
    static var viewerAvailableAfterDownload: String { L10n.mediaViewerAvailableAfterDownload() }
    /// The viewer's Play over an animated picture kept still.
    static var viewerPlay: String { L10n.mediaViewerPlay() }
    /// File > Close Window's title while the viewer shows.
    static var viewerCloseViewer: String { L10n.mediaViewerCloseViewer() }
}
