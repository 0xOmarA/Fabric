internal import AppKit
internal import FabricStrings
package import FabricPresentation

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

    /// Viewer buttons and their configurable commands.
    static let viewerControls: [(ShortcutCommand, MediaViewerCommand)] = [
        (ShortcutCommand("viewer.close", title: .mediaViewerCloseViewer, keys: [MenuKeyEquivalent("\u{1B}", [])], scope: .viewer, menu: .file), .close),
        (ShortcutCommand("viewer.previous", title: .mediaViewerPrevious, keys: [MenuKeyEquivalent(leftArrow, [.option])], scope: .viewer, menu: .view), .previous),
        (ShortcutCommand("viewer.next", title: .mediaViewerNext, keys: [MenuKeyEquivalent(rightArrow, [.option])], scope: .viewer, menu: .view), .next),
        (ShortcutCommand("viewer.zoomIn", title: .mediaViewerZoomIn, keys: [], scope: .viewer, menu: .view), .zoomIn),
        (ShortcutCommand("viewer.zoomOut", title: .mediaViewerZoomOut, keys: [], scope: .viewer, menu: .view), .zoomOut),
        (ShortcutCommand("viewer.actualSize", title: .mediaViewerActualSize, keys: [], scope: .viewer, menu: .view), .actualSize),
        (ShortcutCommand("viewer.fit", title: .mediaViewerZoomToFit, keys: [], scope: .viewer, menu: .view), .zoomToFit),
        (ShortcutCommand("viewer.retry", title: .mediaViewerTryAgain, keys: [], scope: .viewer, menu: .file), .tryAgain),
        (ShortcutCommand("viewer.save", title: .mediaViewerSave, keys: [], scope: .viewer, menu: .file), .save),
        (ShortcutCommand("viewer.copy", title: .mediaViewerCopy, keys: [], scope: .viewer, menu: .edit), .copy),
        (ShortcutCommand("viewer.share", title: .mediaViewerShare, keys: [], scope: .viewer, menu: .file), .share),
        (ShortcutCommand("viewer.more", title: .mediaViewerMore, keys: [], scope: .viewer, menu: .view), .more),
    ]

    /// Displays the message that contains the shown file.
    static let showMediaInConversation = ShortcutCommand(
        "viewer.showInConversation", title: .mediaViewerShowInConversation, keys: [], scope: .viewer, menu: .view)

    /// Opens the shown original in the system's app for its type.
    static let openMediaInApp = ShortcutCommand(
        "viewer.openOriginal", title: .shortcutOpenMediaInApp, keys: [], scope: .viewer, menu: .file)

    /// Toggles playback if a video is ready.
    static let videoPlayPause = ShortcutCommand(
        "viewer.playPause", title: .shortcutVideoPlayPause, keys: [MenuKeyEquivalent(" ", [])], scope: .viewer, menu: .view)

    /// The left arrow's function-key character.
    private static let leftArrow = String(UnicodeScalar(UInt32(NSLeftArrowFunctionKey)).map(Character.init) ?? " ")

    /// The right arrow's function-key character.
    private static let rightArrow = String(UnicodeScalar(UInt32(NSRightArrowFunctionKey)).map(Character.init) ?? " ")

    /// The viewer's arrow-key movement in its four directions.
    static let viewerArrows: [(ShortcutCommand, CGVector)] = [
        (ShortcutCommand("viewer.moveLeft", title: .shortcutViewerMoveLeft, keys: [MenuKeyEquivalent(leftArrow, [])], scope: .viewer, menu: .view),
         CGVector(dx: -40, dy: 0)),
        (ShortcutCommand("viewer.moveRight", title: .shortcutViewerMoveRight, keys: [MenuKeyEquivalent(rightArrow, [])], scope: .viewer, menu: .view),
         CGVector(dx: 40, dy: 0)),
        (ShortcutCommand("viewer.moveUp", title: .shortcutViewerMoveUp, keys: [MenuKeyEquivalent(MenuKeyEquivalent.upArrow, [])], scope: .viewer, menu: .view),
         CGVector(dx: 0, dy: -40)),
        (ShortcutCommand("viewer.moveDown", title: .shortcutViewerMoveDown, keys: [MenuKeyEquivalent(MenuKeyEquivalent.downArrow, [])], scope: .viewer, menu: .view),
         CGVector(dx: 0, dy: 40)),
    ]

    /// Opens one of the fixed Settings panes while the Settings window is active.
    package static let settingsPanes: [(ShortcutCommand, SettingsPaneKind)] = [
        (ShortcutCommand("settings.notifications", title: .settingsPaneNotifications, keys: [], scope: .settings, menu: .view), .notifications),
        (ShortcutCommand("settings.appearance", title: .settingsPaneAppearance, keys: [], scope: .settings, menu: .view), .appearance),
        (ShortcutCommand("settings.messagesAndMedia", title: .settingsPaneMessagesAndMedia, keys: [], scope: .settings, menu: .view), .messagesAndMedia),
        (ShortcutCommand("settings.calls", title: .settingsPaneCalls, keys: [], scope: .settings, menu: .view), .calls),
        (ShortcutCommand("settings.privacyAndSecurity", title: .settingsPanePrivacyAndSecurity, keys: [], scope: .settings, menu: .view), .privacyAndSecurity),
        (ShortcutCommand("settings.agents", title: .settingsPaneAgents, keys: [], scope: .settings, menu: .view), .agents),
        (ShortcutCommand("settings.storage", title: .settingsPaneStorage, keys: [], scope: .settings, menu: .view), .storage),
        (ShortcutCommand("settings.advanced", title: .settingsPaneAdvanced, keys: [], scope: .settings, menu: .view), .advanced),
    ]

    /// Uses the Add Account row of the Settings window.
    package static let addAccountFromSettings = ShortcutCommand(
        "settings.addAccount", title: .accountMenuAddAccount, keys: [], scope: .settings, menu: .file)

    /// Commands offered by the account setup or authentication page's current controls.
    static let setupCommands: [ShortcutCommand] = [
        ShortcutCommand("setup.submitServer", title: .shortcutSetupSubmitServer, keys: [], scope: .setup, menu: .file),
        ShortcutCommand("setup.useServerAnyway", title: .shortcutSetupUseServerAnyway, keys: [], scope: .setup, menu: .file),
        ShortcutCommand("setup.changeServer", title: .shortcutSetupChangeServer, keys: [], scope: .setup, menu: .file),
        ShortcutCommand("setup.signInWithPassword", title: .shortcutSetupSignInWithPassword, keys: [], scope: .setup, menu: .file),
        ShortcutCommand("setup.continueWithOAuth", title: .shortcutSetupContinueWithOAuth, keys: [], scope: .setup, menu: .file),
        ShortcutCommand("setup.singleSignOn", title: .shortcutSetupSingleSignOn, keys: [], scope: .setup, menu: .file),
        ShortcutCommand("setup.signInWithAnotherDevice", title: .shortcutSetupSignInWithAnotherDevice, keys: [], scope: .setup, menu: .file),
        ShortcutCommand("setup.forgotPassword", title: .shortcutSetupForgotPassword, keys: [], scope: .setup, menu: .file),
        ShortcutCommand("setup.createAccount", title: .shortcutSetupCreateAccount, keys: [], scope: .setup, menu: .file),
        ShortcutCommand("setup.openSignInCode", title: .shortcutSetupOpenSignInCode, keys: [], scope: .setup, menu: .file),
        ShortcutCommand("setup.submitSignInCode", title: .shortcutSetupSubmitSignInCode, keys: [], scope: .setup, menu: .file),
        ShortcutCommand("setup.openGuest", title: .shortcutSetupOpenGuest, keys: [], scope: .setup, menu: .file),
        ShortcutCommand("setup.continueAsGuest", title: .shortcutSetupContinueAsGuest, keys: [], scope: .setup, menu: .file),
        ShortcutCommand("setup.register", title: .shortcutSetupRegister, keys: [], scope: .setup, menu: .file),
        ShortcutCommand("setup.back", title: .shortcutSetupBack, keys: [], scope: .setup, menu: .file),
        ShortcutCommand("setup.cancel", title: .shortcutSetupCancel, keys: [], scope: .setup, menu: .file),
        ShortcutCommand("setup.tryAgain", title: .shortcutSetupTryAgain, keys: [], scope: .setup, menu: .file),
        ShortcutCommand("setup.chooseRegion", title: .shortcutSetupChooseRegion, keys: [], scope: .setup, menu: .file),
        ShortcutCommand("setup.learnMore", title: .shortcutSetupLearnMore, keys: [], scope: .setup, menu: .file),
        ShortcutCommand("setup.requestReset", title: .shortcutSetupRequestReset, keys: [], scope: .setup, menu: .file),
        ShortcutCommand("setup.submitResetCode", title: .shortcutSetupSubmitResetCode, keys: [], scope: .setup, menu: .file),
        ShortcutCommand("setup.resetPassword", title: .shortcutSetupResetPassword, keys: [], scope: .setup, menu: .file),
        ShortcutCommand("setup.resend", title: .shortcutSetupResend, keys: [], scope: .setup, menu: .file),
        ShortcutCommand("setup.toggleSignOutOthers", title: .shortcutSetupToggleSignOutOthers, keys: [], scope: .setup, menu: .file),
        ShortcutCommand("setup.signInAfterReset", title: .shortcutSetupSignInAfterReset, keys: [], scope: .setup, menu: .file),
        ShortcutCommand("setup.skipStep", title: .shortcutSetupSkipStep, keys: [], scope: .setup, menu: .file),
        ShortcutCommand("setup.verifyWithAnotherDevice", title: .shortcutSetupVerifyWithAnotherDevice, keys: [], scope: .setup, menu: .file),
        ShortcutCommand("setup.verifyWithRecoveryKey", title: .shortcutSetupVerifyWithRecoveryKey, keys: [], scope: .setup, menu: .file),
        ShortcutCommand("setup.copyRecoveryKey", title: .shortcutSetupCopyRecoveryKey, keys: [], scope: .setup, menu: .file),
        ShortcutCommand("setup.saveRecoveryKey", title: .shortcutSetupSaveRecoveryKey, keys: [], scope: .setup, menu: .file),
        ShortcutCommand("setup.keyWasSaved", title: .shortcutSetupKeyWasSaved, keys: [], scope: .setup, menu: .file),
        ShortcutCommand("setup.submitRecoveryKey", title: .shortcutSetupSubmitRecoveryKey, keys: [], scope: .setup, menu: .file),
        ShortcutCommand("setup.makeRecoveryKey", title: .shortcutSetupMakeRecoveryKey, keys: [], scope: .setup, menu: .file),
        ShortcutCommand("setup.turnOnNotifications", title: .shortcutSetupTurnOnNotifications, keys: [], scope: .setup, menu: .file),
        ShortcutCommand("setup.allowBackgroundItem", title: .shortcutSetupAllowBackgroundItem, keys: [], scope: .setup, menu: .file),
        ShortcutCommand("setup.finish", title: .shortcutSetupFinish, keys: [], scope: .setup, menu: .file),
        ShortcutCommand("setup.submitStage", title: .shortcutSetupSubmitStage, keys: [], scope: .setup, menu: .file),
        ShortcutCommand("setup.toggleAgreement", title: .shortcutSetupToggleAgreement, keys: [], scope: .setup, menu: .file),
    ]

    /// The commands belonging to this scope.
    package static let commands = [
        search, findInConversation, findNext, findPrevious, useSelectionForFind,
        toggleCall, toggleMicrophone, toggleCamera, toggleScreenShare, endCall, callMore, callKeypad, closeCall, callBack,
        openFilesTab, openFile, loadOlderFiles, fileFilterMenu, retryFiles, addAccountFromSettings, showMediaInConversation, openMediaInApp, videoPlayPause,
    ] + fileSegments.map(\.0) + fileFilters.map(\.0) + fileActions.map(\.0) + settingsPanes.map(\.0) + setupCommands + viewerControls.map(\.0) + viewerArrows.map(\.0)
}
