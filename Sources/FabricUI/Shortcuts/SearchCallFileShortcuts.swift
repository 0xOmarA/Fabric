internal import AppKit
internal import FabricStrings

/// Search, call and file shortcut declarations.
nonisolated package enum SearchCallFileShortcuts {
    /// Begins account-wide search when the results page is closed.
    package static let search = ShortcutCommand(
        "window.search", title: .key(.menuSearch), keys: [MenuKeyEquivalent("g", [.command])],
        scope: .windowOutsideSearchResults, slackRows: [12],
        action: .fabric(.searchConversations, tag: 0), trace: .feature("Search (local and server)"))

    /// Searches the displayed conversation.
    package static let findInConversation = ShortcutCommand(
        "window.findInConversation", title: .key(.menuFindInConversation), keys: [MenuKeyEquivalent("f", [.command]), MenuKeyEquivalent("f", [.command, .option])], slackRows: [13],
        action: .fabric(.findInConversation, tag: 0), trace: .feature("Search (local and server)"))

    /// Steps to the next result while the page is open.
    package static let findNext = ShortcutCommand(
        "window.findNext", title: .key(.menuFindNext), keys: [MenuKeyEquivalent("g", [.command])], scope: .searchResults,
        action: .responderChain("performTextFinderAction:", tag: NSTextFinder.Action.nextMatch.rawValue))

    /// Steps to the previous result while the page is open.
    package static let findPrevious = ShortcutCommand(
        "window.findPrevious", title: .key(.menuFindPrevious), keys: [MenuKeyEquivalent("g", [.command, .shift])], scope: .searchResults,
        action: .responderChain("performTextFinderAction:", tag: NSTextFinder.Action.previousMatch.rawValue))

    /// Puts the selected text on the system find pasteboard.
    package static let useSelectionForFind = ShortcutCommand(
        "window.useSelectionForFind", title: .key(.menuUseSelectionForFind), keys: [],
        action: .responderChain("performTextFinderAction:", tag: NSTextFinder.Action.setSearchString.rawValue))

    /// Starts or joins the shown conversation's call, or leaves it.
    package static let toggleCall = ShortcutCommand(
        "call.toggleConversation", title: .shortcutToggleConversationCall, keys: [MenuKeyEquivalent("h", [.command, .shift])],
        scope: .window, slackRows: [14], menu: .conversation)

    /// Toggles the active call's microphone.
    package static let toggleMicrophone = ShortcutCommand(
        "call.toggleMicrophone", title: .shortcutToggleMicrophone, keys: [MenuKeyEquivalent(" ", [.command, .shift])],
        scope: .call, slackRows: [15], menu: .conversation)

    /// Toggles the active call's camera when the call offers video controls.
    package static let toggleCamera = ShortcutCommand(
        "call.toggleCamera", title: .shortcutToggleCamera, keys: [], scope: .call, menu: .conversation)

    /// Toggles screen sharing through the call's existing sharing picker or Stop Sharing.
    package static let toggleScreenShare = ShortcutCommand(
        "call.toggleScreenShare", title: .shortcutToggleScreenShare, keys: [], scope: .call, menu: .conversation)

    /// Leaves the call through its End control.
    package static let endCall = ShortcutCommand(
        "call.end", title: .callEnd, keys: [], scope: .call, menu: .conversation)

    /// Opens the call's more menu.
    package static let callMore = ShortcutCommand(
        "call.more", title: .callDevices, keys: [], scope: .call, menu: .conversation)

    /// Opens the call keypad where the connection offers one.
    package static let callKeypad = ShortcutCommand(
        "call.showKeypad", title: .callShowKeypad, keys: [], scope: .call, menu: .conversation)

    /// Closes an ended call's window.
    package static let closeCall = ShortcutCommand(
        "call.close", title: .callClose, keys: [], scope: .call, menu: .conversation)

    /// Calls back from an ended call window.
    package static let callBack = ShortcutCommand(
        "call.callBack", title: .callCallBack, keys: [], scope: .call, menu: .conversation)

    /// Opens the displayed conversation's Files tab.
    package static let openFilesTab = ShortcutCommand(
        "files.openTab", title: .headerTabFiles, keys: [], scope: .window, menu: .view)

    /// Selects the Files tab segment.
    static let fileSegments: [(ShortcutCommand, FilesTabSegment)] = [
        (ShortcutCommand("files.photosAndVideos", title: .filesTabPhotosAndVideos, keys: [], scope: .files, menu: .view), .photosAndVideos),
        (ShortcutCommand("files.documents", title: .filesTabDocuments, keys: [], scope: .files, menu: .view), .documents),
    ]

    /// Chooses the media filter on the Files tab.
    static let fileFilters: [(ShortcutCommand, FilesTabVisualFilter)] = [
        (ShortcutCommand("files.photosOnly", title: .filesTabFilterPhotos, keys: [], scope: .files, menu: .view), .photos),
        (ShortcutCommand("files.videosOnly", title: .filesTabFilterVideos, keys: [], scope: .files, menu: .view), .videos),
        (ShortcutCommand("files.allMedia", title: .filesTabFilterAll, keys: [], scope: .files, menu: .view), .all),
    ]

    /// Opens the selected file in its normal viewer.
    static let openFile = ShortcutCommand("files.open", title: .shortcutOpenSelectedFile, keys: [], scope: .files, menu: .file)

    /// Requests older files for the displayed conversation.
    static let loadOlderFiles = ShortcutCommand("files.loadOlder", title: .galleryLoadMore, keys: [], scope: .files, menu: .view)

    /// Opens the filter menu for the selected file segment.
    static let fileFilterMenu = ShortcutCommand("files.filterMenu", title: .filesTabFilter, keys: [], scope: .files, menu: .view)

    /// Actions from the selected file's context menu.
    static let fileActions: [(ShortcutCommand, FilesMenuAction)] = [
        (ShortcutCommand("files.quickLook", title: .filesTabOpenInQuickLook, keys: [], scope: .files, menu: .file), .openInQuickLook),
        (ShortcutCommand("files.save", title: .filesTabSave, keys: [], scope: .files, menu: .file), .save),
        (ShortcutCommand("files.copyImage", title: .filesTabCopyImage, keys: [], scope: .files, menu: .edit), .copyImage),
        (ShortcutCommand("files.copyLink", title: .actionCopyLink, keys: [], scope: .files, menu: .edit), .copyLink),
        (ShortcutCommand("files.forward", title: .actionsMenuForward, keys: [], scope: .files, menu: .file), .forward),
        (ShortcutCommand("files.showInConversation", title: .filesTabShowInConversation, keys: [], scope: .files, menu: .view), .showInConversation),
    ]

    /// The retry action shown after a Files tab read fails.
    static let retryFiles = ShortcutCommand("files.retry", title: .filesTabTryAgain, keys: [], scope: .files, menu: .view)

    /// The commands belonging to this scope.
    package static let commands = [
        search, findInConversation, findNext, findPrevious, useSelectionForFind,
        toggleCall, toggleMicrophone, toggleCamera, toggleScreenShare, endCall, callMore, callKeypad, closeCall, callBack,
        openFilesTab, openFile, loadOlderFiles, fileFilterMenu, retryFiles,
    ] + fileSegments.map(\.0) + fileFilters.map(\.0) + fileActions.map(\.0)
}
