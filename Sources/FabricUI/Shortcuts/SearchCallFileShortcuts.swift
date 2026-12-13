internal import AppKit
internal import FabricComponents
internal import FabricCore
internal import FabricStrings
package import FabricPresentation
internal import FabricVoIP
internal import FabricSearch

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
        "call.close", title: .callClose, keys: [MenuKeyEquivalent("\u{1B}", [])], scope: .callWindow, menu: .conversation)

    /// Calls back from an ended call window.
    package static let callBack = ShortcutCommand(
        "call.callBack", title: .callCallBack, keys: [MenuKeyEquivalent("\r", [])], scope: .callWindow, menu: .conversation)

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

    /// Shows the selected file's ordinary menu.
    static let fileMoreActions = ShortcutCommand(
        "files.moreActions", title: .actionsMoreActions, keys: [], scope: .files, menu: .file)

    /// Opens the selected file's share options.
    static let shareFile = ShortcutCommand("files.share", title: .mediaViewerShare, keys: [], scope: .files, menu: .file)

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
        (ShortcutCommand("viewer.rotate", title: .mediaViewerRotate, keys: [MenuKeyEquivalent("r", [])], scope: .viewer, menu: .view), .rotate),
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
    ].filter { SettingsPaneKind.navigation(in: BuildIdentity.channel).contains($0.1) }

    /// The tabs of the currently selected account's Settings pane.
    package static let accountSettingsTabs: [(ShortcutCommand, AccountSettingsTab)] = [
        (ShortcutCommand("settings.accountInformation", title: .shortcutAccountInformation, keys: [], scope: .settings, menu: .view), .accountInformation),
        (ShortcutCommand("settings.accountDevices", title: .shortcutAccountDevices, keys: [], scope: .settings, menu: .view), .devices),
        (ShortcutCommand("settings.server", title: .shortcutAccountServerSettings, keys: [], scope: .settings, menu: .view), .serverSettings),
    ]

    /// Controls of the current account's Devices tab.
    package static let sessionSettings: [(ShortcutCommand, SessionSettingsShortcut)] = [
        (ShortcutCommand("settings.devices.previous", title: .shortcutPreviousSession, keys: [], scope: .settings, menu: .view), .previous),
        (ShortcutCommand("settings.devices.next", title: .shortcutNextSession, keys: [], scope: .settings, menu: .view), .next),
        (ShortcutCommand("settings.devices.rename", title: .shortcutRenameSelectedSession, keys: [], scope: .settings, menu: .view), .rename),
        (ShortcutCommand("settings.devices.signOut", title: .shortcutSignOutSelectedSession, keys: [], scope: .settings, menu: .view), .signOut),
        (ShortcutCommand("settings.devices.skipOld", title: .shortcutSkipOldSession, keys: [], scope: .settings, menu: .view), .skipOld),
        (ShortcutCommand("settings.devices.retry", title: .shortcutRetrySessions, keys: [], scope: .settings, menu: .view), .retry),
        (ShortcutCommand("settings.devices.stopSignOut", title: .shortcutStopSessionSignOut, keys: [], scope: .settings, menu: .view), .stopSignOut),
    ]

    /// Cancels the open device sign-out question.
    package static let cancelDeviceSignOut = ShortcutCommand(
        "settings.devices.cancelSignOut", title: .shortcutCancelSessionSignOut, keys: [], scope: .settings, menu: .view)

    /// Confirms the open device sign-out question.
    package static let confirmDeviceSignOut = ShortcutCommand(
        "settings.devices.confirmSignOut", title: .shortcutConfirmSessionSignOut, keys: [], scope: .settings, menu: .view)

    /// Controls offered by the current Account Information form.
    package static let accountSettingsActions: [(ShortcutCommand, AccountSettingsShortcut)] = [
        (ShortcutCommand("settings.changePassword", title: .shortcutAccountChangePassword, keys: [], scope: .settings, menu: .view), .changePassword),
        (ShortcutCommand("settings.manageAccount", title: .shortcutAccountManageAccount, keys: [], scope: .settings, menu: .view), .manageAccount),
        (ShortcutCommand("settings.signOut", title: .shortcutAccountSignOut, keys: [], scope: .settings, menu: .view), .signOut),
        (ShortcutCommand("settings.signOutAll", title: .shortcutAccountSignOutAll, keys: [], scope: .settings, menu: .view), .signOutAll),
        (ShortcutCommand("settings.deactivate", title: .shortcutAccountDeactivate, keys: [], scope: .settings, menu: .view), .deactivate),
        (ShortcutCommand("settings.createAccount", title: .shortcutAccountCreateAccount, keys: [], scope: .settings, menu: .view), .createAccount),
        (ShortcutCommand("settings.choosePhoto", title: .shortcutAccountChoosePhoto, keys: [], scope: .settings, menu: .view), .choosePhoto),
        (ShortcutCommand("settings.removePhoto", title: .shortcutAccountRemovePhoto, keys: [], scope: .settings, menu: .view), .removePhoto),
        (ShortcutCommand("settings.toggleOnline", title: .shortcutAccountToggleOnline, keys: [], scope: .settings, menu: .view), .toggleOnline),
        (ShortcutCommand("settings.shareTimeZone", title: .shortcutAccountShareTimeZone, keys: [], scope: .settings, menu: .view), .shareTimeZone),
        (ShortcutCommand("settings.addEmail", title: .shortcutAccountAddEmail, keys: [], scope: .settings, menu: .view), .addEmail),
        (ShortcutCommand("settings.addPhone", title: .shortcutAccountAddPhone, keys: [], scope: .settings, menu: .view), .addPhone),
        (ShortcutCommand("settings.retryContacts", title: .shortcutAccountRetryContacts, keys: [], scope: .settings, menu: .view), .retryContacts),
    ]

    /// Buttons and fixed choices of the Notifications settings pane.
    package static let notificationSettingsActions: [(ShortcutCommand, NotificationSettingsShortcut)] = [
        (ShortcutCommand("settings.notification.enableAll", title: .shortcutNotifyEnableAll, keys: [], scope: .settings, menu: .view), .enableAll),
        (ShortcutCommand("settings.notification.toggleDevice", title: .shortcutNotifyToggleDevice, keys: [], scope: .settings, menu: .view), .toggleDevice),
        (ShortcutCommand("settings.notification.toggleBackground", title: .shortcutNotifyToggleBackground, keys: [], scope: .settings, menu: .view), .toggleBackground),
        (ShortcutCommand("settings.notification.fixBackground", title: .shortcutNotifyFixBackground, keys: [], scope: .settings, menu: .view), .fixBackground),
        (ShortcutCommand("settings.notification.openSystem", title: .shortcutNotifyOpenSystem, keys: [], scope: .settings, menu: .view), .openSystem),
        (ShortcutCommand("settings.notification.privacyFull", title: .shortcutNotifyPrivacyFull, keys: [], scope: .settings, menu: .view), .privacyFull),
        (ShortcutCommand("settings.notification.privacySender", title: .shortcutNotifyPrivacySender, keys: [], scope: .settings, menu: .view), .privacySender),
        (ShortcutCommand("settings.notification.privacyHidden", title: .shortcutNotifyPrivacyHidden, keys: [], scope: .settings, menu: .view), .privacyHidden),
        (ShortcutCommand("settings.notification.allGroupMessages", title: .shortcutNotifyAllGroupMessages, keys: [], scope: .settings, menu: .view), .allGroupMessages),
        (ShortcutCommand("settings.notification.groupMentions", title: .shortcutNotifyGroupMentions, keys: [], scope: .settings, menu: .view), .groupMentions),
        (ShortcutCommand("settings.notification.toggleDirect", title: .shortcutNotifyToggleDirect, keys: [], scope: .settings, menu: .view), .toggleDirect),
        (ShortcutCommand("settings.notification.toggleCalls", title: .shortcutNotifyToggleCalls, keys: [], scope: .settings, menu: .view), .toggleCalls),
        (ShortcutCommand("settings.notification.toggleInvites", title: .shortcutNotifyToggleInvites, keys: [], scope: .settings, menu: .view), .toggleInvites),
        (ShortcutCommand("settings.notification.retry", title: .shortcutNotifyRetry, keys: [], scope: .settings, menu: .view), .retry),
    ]

    /// Controls in the active account's Privacy and Security pane.
    package static let privacySettingsActions: [(ShortcutCommand, PrivacySettingsShortcut)] = [
        (ShortcutCommand("settings.privacy.toggleInvitations", title: .shortcutPrivacyToggleInvitations, keys: [], scope: .settings, menu: .view), .toggleInvitations),
        (ShortcutCommand("settings.privacy.blockUser", title: .shortcutPrivacyBlockUser, keys: [], scope: .settings, menu: .view), .blockUser),
        (ShortcutCommand("settings.privacy.retryBlocked", title: .shortcutPrivacyRetryBlocked, keys: [], scope: .settings, menu: .view), .retryBlocked),
        (ShortcutCommand("settings.privacy.retryPrivacyChange", title: .shortcutPrivacyRetryPrivacyChange, keys: [], scope: .settings, menu: .view), .retryPrivacyChange),
        (ShortcutCommand("settings.privacy.readEncryption", title: .shortcutPrivacyReadEncryption, keys: [], scope: .settings, menu: .view), .readEncryption),
        (ShortcutCommand("settings.privacy.setUpRecovery", title: .shortcutPrivacySetUpRecovery, keys: [], scope: .settings, menu: .view), .setUpRecovery),
        (ShortcutCommand("settings.privacy.changeRecovery", title: .shortcutPrivacyChangeRecovery, keys: [], scope: .settings, menu: .view), .changeRecovery),
        (ShortcutCommand("settings.privacy.enterRecovery", title: .shortcutPrivacyEnterRecovery, keys: [], scope: .settings, menu: .view), .enterRecovery),
        (ShortcutCommand("settings.privacy.repairRecovery", title: .shortcutPrivacyRepairRecovery, keys: [], scope: .settings, menu: .view), .repairRecovery),
        (ShortcutCommand("settings.privacy.resetBackup", title: .shortcutPrivacyResetBackup, keys: [], scope: .settings, menu: .view), .resetBackup),
        (ShortcutCommand("settings.privacy.exportKeys", title: .shortcutPrivacyExportKeys, keys: [], scope: .settings, menu: .view), .exportKeys),
        (ShortcutCommand("settings.privacy.importKeys", title: .shortcutPrivacyImportKeys, keys: [], scope: .settings, menu: .view), .importKeys),
        (ShortcutCommand("settings.privacy.toggleBackup", title: .shortcutPrivacyToggleBackup, keys: [], scope: .settings, menu: .view), .toggleBackup),
        (ShortcutCommand("settings.privacy.createIdentity", title: .shortcutPrivacyCreateIdentity, keys: [], scope: .settings, menu: .view), .createIdentity),
        (ShortcutCommand("settings.privacy.resetIdentity", title: .shortcutPrivacyResetIdentity, keys: [], scope: .settings, menu: .view), .resetIdentity),
        (ShortcutCommand("settings.privacy.verifyThisMac", title: .shortcutPrivacyVerifyThisMac, keys: [], scope: .settings, menu: .view), .verifyThisMac),
        (ShortcutCommand("settings.privacy.showKeptRecovery", title: .shortcutPrivacyShowKeptRecovery, keys: [], scope: .settings, menu: .view), .showKeptRecovery),
        (ShortcutCommand("settings.privacy.confirmSecurity", title: .shortcutPrivacyConfirmSecurity, keys: [], scope: .settings, menu: .view), .confirmSecurity),
        (ShortcutCommand("settings.privacy.declineSecurity", title: .shortcutPrivacyDeclineSecurity, keys: [], scope: .settings, menu: .view), .declineSecurity),
        (ShortcutCommand("settings.privacy.dismissSecurity", title: .shortcutPrivacyDismissSecurity, keys: [], scope: .settings, menu: .view), .dismissSecurity),
    ]

    /// Opens the confirmation for restoring every shortcut.
    static let restoreShortcutDefaults = ShortcutCommand(
        "settings.shortcuts.restoreDefaults", title: .shortcutsRestoreDefaults, keys: [], scope: .settings, menu: .view)

    /// Accepts restoring the default keys for all commands.
    static let confirmShortcutDefaults = ShortcutCommand(
        "settings.sheet.shortcuts.confirmRestore", title: .shortcutsRestoreConfirm, keys: [], scope: .settings)

    /// Moves a conflicting assignment to the command being edited.
    static let moveShortcut = ShortcutCommand(
        "settings.sheet.shortcuts.move", title: .shortcutsMove, keys: [], scope: .settings)

    /// Closes the current shortcut confirmation or rejected assignment.
    static let cancelShortcutChange = ShortcutCommand(
        "settings.sheet.shortcuts.cancel", title: .shortcutsCancelChange, keys: [], scope: .settings)

    /// Uses the Add Account row of the Settings window.
    package static let addAccountFromSettings = ShortcutCommand(
        "settings.addAccount", title: .accountMenuAddAccount, keys: [], scope: .settings, menu: .file)

    /// Actions from the Agents and Storage Settings panes.
    package static let settingsUtilities: [(ShortcutCommand, SettingsPaneKind, SettingsUtilityShortcut)] = [
        (ShortcutCommand("settings.agents.toggleAccess", title: .shortcutToggleAgentAccess, keys: [], scope: .settings, menu: .view), .agents, .toggleAgentAccess),
        (ShortcutCommand("settings.agents.retry", title: .shortcutRetryAgentAccess, keys: [], scope: .settings, menu: .view), .agents, .retryAgentAccess),
        (ShortcutCommand("settings.agents.copySetup", title: .shortcutCopyAgentSetup, keys: [], scope: .settings, menu: .view), .agents, .copyAgentSetup),
        (ShortcutCommand("settings.agents.review", title: .shortcutReviewAgent, keys: [], scope: .settings, menu: .view), .agents, .reviewAgent),
        (ShortcutCommand("settings.agents.activity", title: .agentsShowActivity, keys: [], scope: .settings, menu: .view), .agents, .agentActivity),
        (ShortcutCommand("settings.agents.remove", title: .agentsRemove, keys: [], scope: .settings, menu: .view), .agents, .removeAgent),
        (ShortcutCommand("settings.agents.forgetAll", title: .agentsForgetAll, keys: [], scope: .settings, menu: .view), .agents, .forgetAgents),
        (ShortcutCommand("settings.storage.remeasure", title: .shortcutRemeasureStorage, keys: [], scope: .settings, menu: .view), .storage, .remeasureStorage),
        (ShortcutCommand("settings.storage.recoverDrafts", title: .shortcutRecoverKeptDrafts, keys: [], scope: .settings, menu: .view), .storage, .recoverKeptDrafts),
        (ShortcutCommand("settings.storage.removeFile", title: .shortcutRemoveDamagedFile, keys: [], scope: .settings, menu: .view), .storage, .removeDamagedFile),
    ].filter { SettingsPaneKind.navigation(in: BuildIdentity.channel).contains($0.1) }

    /// Cancels the open damaged-file removal question.
    package static let cancelDamagedRemoval = ShortcutCommand(
        "settings.storage.cancelRemoval", title: .shortcutCancelDamagedRemoval, keys: [], scope: .settings, menu: .view)

    /// Confirms the open damaged-file removal question.
    package static let confirmDamagedRemoval = ShortcutCommand(
        "settings.storage.confirmRemoval", title: .shortcutConfirmDamagedRemoval, keys: [], scope: .settings, menu: .view)

    /// Commands offered by the account setup or authentication page's current controls.
    static let setupCommands: [ShortcutCommand] = [
        ShortcutCommand("setup.otherOptions", title: .shortcutOpenOtherSignInOptions, keys: [], scope: .setup, menu: .file),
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

    /// Actions of the focused search field and its suggestions.
    static let searchFieldCommands: [(ShortcutCommand, SearchFieldShortcut)] = [
        (ShortcutCommand("search.removeRecent", title: .shortcutRemoveRecent, keys: [], scope: .search, menu: .find), .removeRecent),
        (ShortcutCommand("search.applySuggestion", title: .shortcutApplySuggestion, keys: [], scope: .search, menu: .find), .applySuggestion),
        (ShortcutCommand("search.openSuggestedConversation", title: .shortcutOpenSuggestedConversation, keys: [], scope: .search, menu: .find), .openSuggestedConversation),
        (ShortcutCommand("search.openSuggestedProfile", title: .shortcutOpenSuggestedProfile, keys: [], scope: .search, menu: .find), .openSuggestedProfile),
        (ShortcutCommand("search.openSuggestedMessage", title: .shortcutOpenSuggestedMessage, keys: [], scope: .search, menu: .find), .openSuggestedMessage),
        (ShortcutCommand("search.openSuggestedAddress", title: .shortcutOpenSuggestedAddress, keys: [], scope: .search, menu: .find), .openSuggestedAddress),
        (ShortcutCommand("search.openSuggestedLink", title: .shortcutOpenSuggestedLink, keys: [], scope: .search, menu: .find), .openSuggestedLink),
        (ShortcutCommand("search.messageSuggestedPerson", title: .shortcutMessageSuggestedPerson, keys: [], scope: .search, menu: .find), .messageSuggestedPerson),
        (ShortcutCommand("search.submit", title: .shortcutSubmitSearch, keys: [], scope: .search, menu: .find), .submit),
        (ShortcutCommand("search.clear", title: .shortcutClearSearch, keys: [], scope: .search, menu: .find), .clear),
        (ShortcutCommand("search.dismissSuggestions", title: .shortcutDismissSuggestions, keys: [], scope: .search, menu: .find), .dismiss),
        (ShortcutCommand("search.nextSuggestion", title: .shortcutNextSearchSuggestion, keys: [], scope: .search, menu: .find), .next),
        (ShortcutCommand("search.previousSuggestion", title: .shortcutPreviousSearchSuggestion, keys: [], scope: .search, menu: .find), .previous),
        (ShortcutCommand("search.completeSuggestion", title: .shortcutCompleteSearchSuggestion, keys: [], scope: .search, menu: .find), .complete),
        (ShortcutCommand("search.clearRecents", title: .searchClearRecentSearches, keys: [], scope: .search, menu: .find), .clearRecents),
    ]

    /// Quick filter chips in the field's suggestions.
    static let searchChips: [(ShortcutCommand, SearchQuickFilter)] = [
        (ShortcutCommand("search.inConversation", title: .searchQuickInConversation, keys: [], scope: .search, menu: .find), .inConversation),
        (ShortcutCommand("search.fromMe", title: .searchQuickFromMe, keys: [], scope: .search, menu: .find), .fromMe),
        (ShortcutCommand("search.mentionsMe", title: .searchQuickMentionsMe, keys: [], scope: .search, menu: .find), .mentionsMe),
        (ShortcutCommand("search.hasLink", title: .searchQuickHasLink, keys: [], scope: .search, menu: .find), .hasLink),
        (ShortcutCommand("search.inThread", title: .searchQuickInThread, keys: [], scope: .search, menu: .find), .inThread),
        (ShortcutCommand("search.moreFilters", title: .searchQuickMore, keys: [], scope: .search, menu: .find), .more),
    ]

    /// Sort choices offered by the results page.
    static let searchSorts: [(ShortcutCommand, SearchPageSort)] = [
        (ShortcutCommand("search.sortRelevant", title: .searchPageSortRelevant, keys: [], scope: .searchResults, menu: .find), .relevance),
        (ShortcutCommand("search.sortNewest", title: .searchPageSortNewest, keys: [], scope: .searchResults, menu: .find), .newest),
        (ShortcutCommand("search.sortOldest", title: .searchPageSortOldest, keys: [], scope: .searchResults, menu: .find), .oldest),
    ]

    /// Filters opened or toggled by a results-page chip.
    static let searchResultChips: [(ShortcutCommand, SearchChipRole)] = [
        (ShortcutCommand("search.filterBySender", title: .searchPageFrom, keys: [], scope: .searchResults, menu: .find), .from),
        (ShortcutCommand("search.filterByConversation", title: .searchPageIn, keys: [], scope: .searchResults, menu: .find), .in),
        (ShortcutCommand("search.resultMentionsMe", title: .searchPageMentionsMe, keys: [], scope: .searchResults, menu: .find), .toggle(.mentionsMe)),
        (ShortcutCommand("search.resultHasLink", title: .searchPageHasLink, keys: [], scope: .searchResults, menu: .find), .toggle(.hasLink)),
        (ShortcutCommand("search.resultInThread", title: .searchPageInThread, keys: [], scope: .searchResults, menu: .find), .toggle(.inThread)),
        (ShortcutCommand("search.resultRecent", title: .searchPageLastSevenDays, keys: [], scope: .searchResults, menu: .find), .toggle(.lastSevenDays)),
        (ShortcutCommand("search.resultMoreFilters", title: .shortcutMoreResultFilters, keys: [], scope: .searchResults, menu: .find), .more),
    ]

    /// Date choices of the results More menu.
    static let searchResultDates: [(ShortcutCommand, SearchDatePreset)] = [
        (ShortcutCommand("search.date.anyTime", title: .searchPageMoreAnyTime, keys: [], scope: .searchResults, menu: .find), .anyTime),
        (ShortcutCommand("search.date.today", title: .searchPageMoreToday, keys: [], scope: .searchResults, menu: .find), .today),
        (ShortcutCommand("search.date.yesterday", title: .searchPageMoreYesterday, keys: [], scope: .searchResults, menu: .find), .yesterday),
        (ShortcutCommand("search.date.last30Days", title: .searchPageMoreLast30Days, keys: [], scope: .searchResults, menu: .find), .last30Days),
        (ShortcutCommand("search.date.thisYear", title: .searchPageMoreThisYear, keys: [], scope: .searchResults, menu: .find), .thisYear),
    ]

    /// Date › Custom Range… of the results More menu: the sheet choosing the first and the last day searched (C-197).
    static let searchResultCustomRange = ShortcutCommand("search.date.customRange", title: .searchPageMoreCustomRange, keys: [], scope: .searchResults, menu: .find)

    /// Checkboxes of the results More menu and their stored filter values.
    static let searchResultMoreChoices: [(ShortcutCommand, SearchModifier, String)] = [
        (ShortcutCommand("search.has.file", title: .searchPageMoreHasFile, keys: [], scope: .searchResults, menu: .find), .has, "file"),
        (ShortcutCommand("search.has.image", title: .searchPageMoreHasImage, keys: [], scope: .searchResults, menu: .find), .has, "image"),
        (ShortcutCommand("search.has.video", title: .searchPageMoreHasVideo, keys: [], scope: .searchResults, menu: .find), .has, "video"),
        (ShortcutCommand("search.has.audio", title: .searchPageMoreHasAudio, keys: [], scope: .searchResults, menu: .find), .has, "audio"),
        (ShortcutCommand("search.has.poll", title: .searchPageMoreHasPoll, keys: [], scope: .searchResults, menu: .find), .has, "poll"),
        (ShortcutCommand("search.has.location", title: .searchPageMoreHasLocation, keys: [], scope: .searchResults, menu: .find), .has, "location"),
        (ShortcutCommand("search.has.pin", title: .searchPageMoreHasPin, keys: [], scope: .searchResults, menu: .find), .has, "pin"),
        (ShortcutCommand("search.has.reaction", title: .searchPageMoreHasReaction, keys: [], scope: .searchResults, menu: .find), .has, "reaction"),
        (ShortcutCommand("search.type.images", title: .searchPageMoreTypeImages, keys: [], scope: .searchResults, menu: .find), .type, "images"),
        (ShortcutCommand("search.type.videos", title: .searchPageMoreTypeVideos, keys: [], scope: .searchResults, menu: .find), .type, "videos"),
        (ShortcutCommand("search.type.audio", title: .searchPageMoreTypeAudio, keys: [], scope: .searchResults, menu: .find), .type, "audio"),
        (ShortcutCommand("search.type.documents", title: .searchPageMoreTypeDocuments, keys: [], scope: .searchResults, menu: .find), .type, "documents"),
        (ShortcutCommand("search.type.pdfs", title: .searchPageMoreTypePdfs, keys: [], scope: .searchResults, menu: .find), .type, "pdfs"),
        (ShortcutCommand("search.type.spreadsheets", title: .searchPageMoreTypeSpreadsheets, keys: [], scope: .searchResults, menu: .find), .type, "spreadsheets"),
        (ShortcutCommand("search.type.presentations", title: .searchPageMoreTypePresentations, keys: [], scope: .searchResults, menu: .find), .type, "presentations"),
        (ShortcutCommand("search.type.archives", title: .searchPageMoreTypeArchives, keys: [], scope: .searchResults, menu: .find), .type, "archives"),
        (ShortcutCommand("search.type.code", title: .searchPageMoreTypeCode, keys: [], scope: .searchResults, menu: .find), .type, "code"),
        (ShortcutCommand("search.directOnly", title: .searchPageMoreDirectOnly, keys: [], scope: .searchResults, menu: .find), .is, "dm"),
    ]

    /// The people popovers attached to the results More menu.
    static let searchResultPeopleFilters: [(ShortcutCommand, SearchModifier)] = [
        (ShortcutCommand("search.filterWith", title: .searchPageMoreWith, keys: [], scope: .searchResults, menu: .find), .with),
        (ShortcutCommand("search.filterMentions", title: .searchPageMoreMentions, keys: [], scope: .searchResults, menu: .find), .mentions),
    ]

    /// Result categories.
    static let searchCategories: [(ShortcutCommand, SearchResultKind)] = [
        (ShortcutCommand("search.messages", title: .searchTabMessages, keys: [], scope: .searchResults, menu: .find), .messages),
        (ShortcutCommand("search.files", title: .searchTabFiles, keys: [], scope: .searchResults, menu: .find), .files),
        (ShortcutCommand("search.conversations", title: .searchTabConversations, keys: [], scope: .searchResults, menu: .find), .conversations),
        (ShortcutCommand("search.people", title: .searchPageKindPeople, keys: [], scope: .searchResults, menu: .find), .people),
    ]

    /// Opens the chosen result as the main conversation.
    static let openSearchResult = ShortcutCommand(
        "search.openResult", title: .shortcutOpenSearchResult, keys: [], scope: .searchResults, menu: .find)

    /// Closes the current results page.
    static let closeSearchResults = ShortcutCommand(
        "search.closeResults", title: .shortcutCloseSearchResults, keys: [], scope: .searchResults, menu: .find)

    /// Clears the results page's filters.
    static let clearSearchFilters = ShortcutCommand(
        "search.clearFilters", title: .searchPageClearFilters, keys: [], scope: .searchResults, menu: .find)

    /// Accepts the spelling action shown on the results page.
    static let searchSpelling = ShortcutCommand(
        "search.applyCorrection", title: .shortcutSearchSpelling, keys: [], scope: .searchResults, menu: .find)

    /// Retries a failed search page.
    static let retryResults = ShortcutCommand("search.retry", title: .shortcutRetrySearch, keys: [], scope: .searchResults, menu: .find)

    /// Requests the next page of the current results.
    static let loadMoreResults = ShortcutCommand("search.loadMore", title: .shortcutLoadMoreSearchResults, keys: [], scope: .searchResults, menu: .find)

    /// Expands the selected result's excerpt.
    static let expandSearchResult = ShortcutCommand("search.expandResult", title: .shortcutExpandSearchResult, keys: [], scope: .searchResults, menu: .find)

    /// Removes the filter chip with keyboard focus.
    static let removeFocusedFilter = ShortcutCommand("search.removeFocusedFilter", title: .shortcutRemoveFocusedFilter, keys: [], scope: .searchResults, menu: .find)

    /// Closes the search filter chooser.
    static let closeSearchFacet = ShortcutCommand("search.closeFacet", title: .shortcutCloseSearchFacet, keys: [], scope: .searchResults, menu: .find)

    /// The settings controls that act on this Mac.
    package static let localSettings: [(ShortcutCommand, SettingsPane, LocalSettingsShortcut)] = [
        (ShortcutCommand("settings.toggleLinkPreviews", title: .settingsShowLinkPreviews, keys: [], scope: .settings, menu: .view), .messagesAndMedia, .toggleLinkPreviews),
        (ShortcutCommand("settings.toggleAutomaticSpelling", title: .settingsCorrectSpelling, keys: [], scope: .settings, menu: .view), .messagesAndMedia, .toggleAutomaticSpelling),
        (ShortcutCommand("settings.clearMediaCache", title: .settingsClearMediaCache, keys: [], scope: .settings, menu: .view), .messagesAndMedia, .clearMediaCache),
        (ShortcutCommand("settings.downloadNever", title: .settingsDownloadNever, keys: [], scope: .settings, menu: .view), .messagesAndMedia, .downloadNever),
        (ShortcutCommand("settings.downloadOneMB", title: .shortcutMediaDownloadOneMB, keys: [], scope: .settings, menu: .view), .messagesAndMedia, .downloadOneMB),
        (ShortcutCommand("settings.downloadFiveMB", title: .shortcutMediaDownloadFiveMB, keys: [], scope: .settings, menu: .view), .messagesAndMedia, .downloadFiveMB),
        (ShortcutCommand("settings.downloadTwentyMB", title: .shortcutMediaDownloadTwentyMB, keys: [], scope: .settings, menu: .view), .messagesAndMedia, .downloadTwentyMB),
        (ShortcutCommand("settings.useBuiltInTheme", title: .shortcutUseBuiltInTheme, keys: [], scope: .settings, menu: .view), .appearance, .useBuiltInTheme),
        (ShortcutCommand("settings.importTheme", title: .shortcutImportTheme, keys: [], scope: .settings, menu: .view), .appearance, .importTheme),
        (ShortcutCommand("settings.exportTheme", title: .shortcutExportTheme, keys: [], scope: .settings, menu: .view), .appearance, .exportTheme),
        (ShortcutCommand("settings.removeTheme", title: .shortcutRemoveTheme, keys: [], scope: .settings, menu: .view), .appearance, .removeTheme),
        (ShortcutCommand("settings.copyThemeSchema", title: .shortcutCopyThemeSchema, keys: [], scope: .settings, menu: .view), .appearance, .copyThemeSchema),
        (ShortcutCommand("settings.saveThemeSchema", title: .shortcutSaveThemeSchema, keys: [], scope: .settings, menu: .view), .appearance, .saveThemeSchema),
        (ShortcutCommand("settings.useDefaultCamera", title: .callDefaultCamera, keys: [], scope: .settings, menu: .view), .calls, .useDefaultCamera),
        (ShortcutCommand("settings.microphonePrivacy", title: .shortcutOpenMicrophonePrivacy, keys: [], scope: .settings, menu: .view), .calls, .microphonePrivacy),
        (ShortcutCommand("settings.cameraPrivacy", title: .shortcutOpenCameraPrivacy, keys: [], scope: .settings, menu: .view), .calls, .cameraPrivacy),
    ]

    /// The call More menu's hold or resume action.
    static let toggleHold = ShortcutCommand(
        "call.toggleHold", title: .shortcutToggleHoldCall, keys: [], scope: .call, menu: .conversation)

    /// Closes the active keypad.
    static let closeKeypad = ShortcutCommand(
        "call.closeKeypad", title: .shortcutCloseCallKeypad, keys: [], scope: .call, menu: .conversation)

    /// Each current keypad button has an assignable command.
    static let callTones: [(ShortcutCommand, DialTone)] = [
        (ShortcutCommand("call.keypad.one", title: .shortcutCallToneOne, keys: [], scope: .call, menu: .conversation), .one),
        (ShortcutCommand("call.keypad.two", title: .shortcutCallToneTwo, keys: [], scope: .call, menu: .conversation), .two),
        (ShortcutCommand("call.keypad.three", title: .shortcutCallToneThree, keys: [], scope: .call, menu: .conversation), .three),
        (ShortcutCommand("call.keypad.four", title: .shortcutCallToneFour, keys: [], scope: .call, menu: .conversation), .four),
        (ShortcutCommand("call.keypad.five", title: .shortcutCallToneFive, keys: [], scope: .call, menu: .conversation), .five),
        (ShortcutCommand("call.keypad.six", title: .shortcutCallToneSix, keys: [], scope: .call, menu: .conversation), .six),
        (ShortcutCommand("call.keypad.seven", title: .shortcutCallToneSeven, keys: [], scope: .call, menu: .conversation), .seven),
        (ShortcutCommand("call.keypad.eight", title: .shortcutCallToneEight, keys: [], scope: .call, menu: .conversation), .eight),
        (ShortcutCommand("call.keypad.nine", title: .shortcutCallToneNine, keys: [], scope: .call, menu: .conversation), .nine),
        (ShortcutCommand("call.keypad.star", title: .shortcutCallToneStar, keys: [], scope: .call, menu: .conversation), .star),
        (ShortcutCommand("call.keypad.zero", title: .shortcutCallToneZero, keys: [], scope: .call, menu: .conversation), .zero),
        (ShortcutCommand("call.keypad.pound", title: .shortcutCallTonePound, keys: [], scope: .call, menu: .conversation), .pound),
    ]

    /// Changes the current call window between its two sizes.
    static let resizeCallWindow = ShortcutCommand(
        "call.changeWindowSize", title: .shortcutResizeCallWindow, keys: [], scope: .call, menu: .window)

    /// Opens the call's conversation, as the name capsule does.
    static let showCallConversation = ShortcutCommand(
        "call.showConversation", title: .callShowConversation, keys: [], scope: .call, menu: .window)

    /// The device choices attached to the microphone and camera controls.
    static let callDeviceChoices: [(ShortcutCommand, CallControl)] = [
        (ShortcutCommand("call.microphoneChoices", title: .callChooseMicrophone, keys: [], scope: .callWindow, menu: .conversation), .microphone),
        (ShortcutCommand("call.cameraChoices", title: .callChooseCamera, keys: [], scope: .callWindow, menu: .conversation), .camera),
    ]

    /// Submits the verified new password.
    static let submitPassword = ShortcutCommand(
        "settings.sheet.password.submit", title: .shortcutSettingsSubmitPassword, keys: [], scope: .sheet)

    /// Cancel Password Change.
    static let cancelPassword = ShortcutCommand(
        "settings.sheet.password.cancel", title: .shortcutSettingsCancelPassword, keys: [], scope: .sheet)

    /// Finish Password Change.
    static let finishPassword = ShortcutCommand(
        "settings.sheet.password.done", title: .shortcutSettingsFinishPassword, keys: [], scope: .sheet)

    /// Toggle Signing Out Other Devices.
    static let signOutOtherDevices = ShortcutCommand(
        "settings.sheet.password.signOutOthers", title: .shortcutSettingsSignOutOtherDevices, keys: [], scope: .sheet)

    /// Save Device Name.
    static let saveDeviceName = ShortcutCommand(
        "settings.sheet.renameDevice.save", title: .shortcutSettingsSaveDeviceName, keys: [], scope: .sheet)

    /// Cancel Device Rename.
    static let cancelDeviceRename = ShortcutCommand(
        "settings.sheet.renameDevice.cancel", title: .shortcutSettingsCancelDeviceRename, keys: [], scope: .sheet)

    /// Close Theme Review.
    static let closeThemeReview = ShortcutCommand(
        "settings.sheet.themeReview.close", title: .shortcutSettingsCloseThemeReview, keys: [], scope: .sheet)

    /// Add Reviewed Theme.
    static let addReviewedTheme = ShortcutCommand(
        "settings.sheet.themeReview.add", title: .shortcutSettingsAddReviewedTheme, keys: [], scope: .sheet)

    /// Confirm Block.
    static let confirmBlock = ShortcutCommand(
        "settings.sheet.block.confirm", title: .shortcutSettingsConfirmBlock, keys: [], scope: .sheet)

    /// Cancel Blocking.
    static let cancelBlock = ShortcutCommand(
        "settings.sheet.block.cancel", title: .shortcutSettingsCancelBlock, keys: [], scope: .sheet)

    /// Continue Key Storage Repair.
    static let continueRecoveryRepair = ShortcutCommand(
        "settings.sheet.repair.continue", title: .shortcutSettingsContinueRecoveryRepair, keys: [], scope: .sheet)

    /// Cancel Key Storage Repair.
    static let cancelRecoveryRepair = ShortcutCommand(
        "settings.sheet.repair.cancel", title: .shortcutSettingsCancelRecoveryRepair, keys: [], scope: .sheet)

    /// Reset Backup with Recovery Key.
    static let resetBackupWithKey = ShortcutCommand(
        "settings.sheet.resetBackup.continue", title: .shortcutSettingsResetBackupWithKey, keys: [], scope: .sheet)

    /// Reset Backup without Recovery Key.
    static let resetBackupWithoutKey = ShortcutCommand(
        "settings.sheet.resetBackup.withoutKey", title: .shortcutSettingsResetBackupWithoutKey, keys: [], scope: .sheet)

    /// Cancel Backup Reset.
    static let cancelBackupReset = ShortcutCommand(
        "settings.sheet.resetBackup.cancel", title: .shortcutSettingsCancelBackupReset, keys: [], scope: .sheet)

    /// Save Profile Photo Crop.
    static let saveProfilePhoto = ShortcutCommand(
        "settings.sheet.photo.save", title: .shortcutSettingsSaveProfilePhoto, keys: [], scope: .sheet)

    /// Cancel Profile Photo Crop.
    static let cancelProfilePhoto = ShortcutCommand(
        "settings.sheet.photo.cancel", title: .shortcutSettingsCancelProfilePhoto, keys: [], scope: .sheet)

    /// Submit Contact Address.
    static let submitContactAddress = ShortcutCommand(
        "settings.sheet.contact.submitAddress", title: .shortcutSettingsSubmitContactAddress, keys: [], scope: .sheet)

    /// Verify Contact Code.
    static let submitContactCode = ShortcutCommand(
        "settings.sheet.contact.submitCode", title: .shortcutSettingsSubmitContactCode, keys: [], scope: .sheet)

    /// Finish Adding Contact.
    static let finishContact = ShortcutCommand(
        "settings.sheet.contact.finish", title: .shortcutSettingsFinishContact, keys: [], scope: .sheet)

    /// Resend Contact Confirmation.
    static let resendContactCode = ShortcutCommand(
        "settings.sheet.contact.resend", title: .shortcutSettingsResendContactCode, keys: [], scope: .sheet)

    /// Cancel Adding Contact.
    static let cancelAddContact = ShortcutCommand(
        "settings.sheet.contact.cancel", title: .shortcutSettingsCancelAddContact, keys: [], scope: .sheet)

    /// Confirm Find Me Code.
    static let submitFindMeCode = ShortcutCommand(
        "settings.sheet.findMe.submit", title: .shortcutSettingsSubmitFindMeCode, keys: [], scope: .sheet)

    /// Cancel Find Me Confirmation.
    static let cancelFindMe = ShortcutCommand(
        "settings.sheet.findMe.cancel", title: .shortcutSettingsCancelFindMe, keys: [], scope: .sheet)

    /// Use This Identity Server.
    static let useIdentityServer = ShortcutCommand(
        "settings.sheet.identity.use", title: .shortcutSettingsUseIdentityServer, keys: [], scope: .sheet)

    /// Cancel Identity Server Change.
    static let cancelIdentityServer = ShortcutCommand(
        "settings.sheet.identity.cancel", title: .shortcutSettingsCancelIdentityServer, keys: [], scope: .sheet)

    /// Confirm Leaving Identity Server.
    static let leaveIdentityServer = ShortcutCommand(
        "settings.sheet.identity.leave", title: .shortcutSettingsLeaveIdentityServer, keys: [], scope: .sheet)

    /// Keep the Current Identity Server.
    static let keepIdentityServer = ShortcutCommand(
        "settings.sheet.identity.keep", title: .shortcutSettingsKeepIdentityServer, keys: [], scope: .sheet)

    /// Agree to Identity Server Terms.
    static let agreeIdentityTerms = ShortcutCommand(
        "settings.sheet.identity.agreeTerms", title: .shortcutSettingsAgreeIdentityTerms, keys: [], scope: .sheet)

    /// Decline Identity Server Terms.
    static let declineIdentityTerms = ShortcutCommand(
        "settings.sheet.identity.declineTerms", title: .shortcutSettingsDeclineIdentityTerms, keys: [], scope: .sheet)

    /// Close Activity History.
    static let closeActivityHistory = ShortcutCommand(
        "settings.sheet.activity.done", title: .shortcutSettingsCloseActivityHistory, keys: [], scope: .sheet)

    /// Load Older Activity.
    static let loadOlderActivity = ShortcutCommand(
        "settings.sheet.activity.more", title: .shortcutSettingsLoadOlderActivity, keys: [], scope: .sheet)

    /// Retry Loading Activity History.
    static let retryActivityHistory = ShortcutCommand(
        "settings.sheet.activity.retry", title: .shortcutSettingsRetryActivityHistory, keys: [], scope: .sheet)

    /// Clear Activity History.
    static let clearActivityHistory = ShortcutCommand(
        "settings.sheet.activity.clear", title: .shortcutSettingsClearActivityHistory, keys: [], scope: .sheet)

    /// Allow App Request.
    static let allowAppRequest = ShortcutCommand(
        "settings.sheet.approval.allow", title: .shortcutSettingsAllowAppRequest, keys: [], scope: .sheet)

    /// Decline App Request.
    static let denyAppRequest = ShortcutCommand(
        "settings.sheet.approval.deny", title: .shortcutSettingsDenyAppRequest, keys: [], scope: .sheet)

    /// Close Account Departure.
    static let closeDeparture = ShortcutCommand(
        "settings.sheet.departure.close", title: .shortcutSettingsCloseDeparture, keys: [], scope: .sheet)

    /// Confirm Sign-Out of All Devices.
    static let confirmSignOutAll = ShortcutCommand(
        "settings.sheet.departure.signOutAll", title: .shortcutSettingsConfirmSignOutAll, keys: [], scope: .sheet)

    /// Confirm Account Deactivation.
    static let confirmDeactivation = ShortcutCommand(
        "settings.sheet.departure.deactivate", title: .shortcutSettingsConfirmDeactivation, keys: [], scope: .sheet)

    /// Toggle Erasing Messages on Deactivation.
    static let toggleEraseOnDeparture = ShortcutCommand(
        "settings.sheet.departure.erase", title: .shortcutSettingsToggleEraseOnDeparture, keys: [], scope: .sheet)

    /// Stop Account Departure.
    static let stopDeparture = ShortcutCommand(
        "settings.sheet.departure.stop", title: .shortcutSettingsStopDeparture, keys: [], scope: .sheet)

    /// Cancel Account Departure Request.
    static let cancelDepartureRequest = ShortcutCommand(
        "settings.sheet.departure.cancelRequest", title: .shortcutSettingsCancelDepartureRequest, keys: [], scope: .sheet)

    /// Close Guest Upgrade.
    static let closeGuestUpgrade = ShortcutCommand(
        "settings.sheet.guestUpgrade.close", title: .shortcutSettingsCloseGuestUpgrade, keys: [], scope: .sheet)

    /// Submit Guest Upgrade.
    static let submitGuestUpgrade = ShortcutCommand(
        "settings.sheet.guestUpgrade.submit", title: .shortcutSettingsSubmitGuestUpgrade, keys: [], scope: .sheet)

    /// Create Account after Guest Upgrade.
    static let createAccountAfterUpgrade = ShortcutCommand(
        "settings.sheet.guestUpgrade.createAccount", title: .shortcutSettingsCreateAccountAfterUpgrade, keys: [], scope: .sheet)

    /// Cancel Security Form.
    static let cancelSecurityInput = ShortcutCommand(
        "settings.sheet.security.cancel", title: .shortcutSettingsCancelSecurityInput, keys: [], scope: .sheet)

    /// Create a Recovery Key.
    static let setUpRecoveryKey = ShortcutCommand(
        "settings.sheet.security.setUpKey", title: .shortcutSettingsSetUpRecoveryKey, keys: [], scope: .sheet)

    /// Replace the Recovery Key.
    static let changeRecoveryKey = ShortcutCommand(
        "settings.sheet.security.changeKey", title: .shortcutSettingsChangeRecoveryKey, keys: [], scope: .sheet)

    /// Use the Entered Recovery Key.
    static let submitRecoveryKey = ShortcutCommand(
        "settings.sheet.security.submitKey", title: .shortcutSettingsSubmitRecoveryKey, keys: [], scope: .sheet)

    /// Choose the Key Export Destination.
    static let chooseKeyExportFile = ShortcutCommand(
        "settings.sheet.security.chooseExportFile", title: .shortcutSettingsChooseKeyExportFile, keys: [], scope: .sheet)

    /// Choose the Key Import File.
    static let chooseKeyImportFile = ShortcutCommand(
        "settings.sheet.security.chooseImportFile", title: .shortcutSettingsChooseKeyImportFile, keys: [], scope: .sheet)

    /// Export Message Keys.
    static let exportMessageKeys = ShortcutCommand(
        "settings.sheet.security.exportKeys", title: .shortcutSettingsExportMessageKeys, keys: [], scope: .sheet)

    /// Import Message Keys.
    static let importMessageKeys = ShortcutCommand(
        "settings.sheet.security.importKeys", title: .shortcutSettingsImportMessageKeys, keys: [], scope: .sheet)

    /// Choose a Random Recovery Key.
    static let chooseRandomRecovery = ShortcutCommand(
        "settings.sheet.security.chooseRandom", title: .shortcutSettingsChooseRandomRecovery, keys: [], scope: .sheet)

    /// Choose a Recovery Passphrase.
    static let chooseRecoveryPassphrase = ShortcutCommand(
        "settings.sheet.security.choosePassphrase", title: .shortcutSettingsChooseRecoveryPassphrase, keys: [], scope: .sheet)

    /// The commands offered inside nested Settings dialogs.
    private static let settingsSheetCommands = [
        submitPassword, cancelPassword, finishPassword, signOutOtherDevices, saveDeviceName, cancelDeviceRename, cancelDeviceSignOut, confirmDeviceSignOut,
        closeThemeReview, addReviewedTheme, confirmBlock, cancelBlock, continueRecoveryRepair,
        cancelRecoveryRepair, resetBackupWithKey, resetBackupWithoutKey, cancelBackupReset,
        saveProfilePhoto, cancelProfilePhoto, submitContactAddress, submitContactCode, finishContact, resendContactCode, cancelAddContact,
        submitFindMeCode, cancelFindMe, useIdentityServer, cancelIdentityServer, leaveIdentityServer, keepIdentityServer,
        agreeIdentityTerms, declineIdentityTerms, closeActivityHistory, loadOlderActivity, retryActivityHistory, clearActivityHistory,
        allowAppRequest, denyAppRequest, closeDeparture, confirmSignOutAll, confirmDeactivation, toggleEraseOnDeparture,
        stopDeparture, cancelDepartureRequest, closeGuestUpgrade, submitGuestUpgrade, createAccountAfterUpgrade,
        cancelSecurityInput, setUpRecoveryKey, changeRecoveryKey, submitRecoveryKey, chooseKeyExportFile, chooseKeyImportFile,
        exportMessageKeys, importMessageKeys, chooseRandomRecovery, chooseRecoveryPassphrase, cancelDamagedRemoval, confirmDamagedRemoval,
    ]

    /// Commands declared in this scope for the common registry.
    package static let commands: [ShortcutCommand] = [
        search, findInConversation, findNext, findPrevious, useSelectionForFind,
        toggleCall, toggleMicrophone, toggleCamera, toggleScreenShare, endCall, callMore, callKeypad, closeCall, callBack,
        openFilesTab, openFile, loadOlderFiles, fileFilterMenu, retryFiles, fileMoreActions, shareFile, addAccountFromSettings,
        showMediaInConversation, openMediaInApp, videoPlayPause, openSearchResult, closeSearchResults,
        clearSearchFilters, searchSpelling, retryResults, loadMoreResults, expandSearchResult, removeFocusedFilter, closeSearchFacet,
        toggleHold, closeKeypad, resizeCallWindow, showCallConversation,
        restoreShortcutDefaults, confirmShortcutDefaults, moveShortcut, cancelShortcutChange,
    ] + contextualCommands + settingsSheetCommands + ShortcutEditorRowAction.allCases.map(\.command)

    /// Dynamic groups which share their action path.
    private static let contextualCommands: [ShortcutCommand] = [
        fileSegments.map(\.0), fileFilters.map(\.0), fileActions.map(\.0), settingsPanes.map(\.0), accountSettingsTabs.map(\.0),
        accountSettingsActions.map(\.0), localSettings.map(\.0), notificationSettingsActions.map(\.0), privacySettingsActions.map(\.0), setupCommands,
        searchFieldCommands.map(\.0), searchChips.map(\.0), searchSorts.map(\.0), searchCategories.map(\.0), searchResultChips.map(\.0),
        viewerControls.map(\.0), viewerArrows.map(\.0), callTones.map(\.0), searchResultDates.map(\.0), [searchResultCustomRange],
        searchResultMoreChoices.map(\.0), searchResultPeopleFilters.map(\.0), settingsUtilities.map(\.0), callDeviceChoices.map(\.0),
        sessionSettings.map(\.0),
    ].flatMap { $0 }
}

/// Actions of the focused row in Keyboard Shortcuts settings.
nonisolated package enum ShortcutEditorRowAction: String, CaseIterable, Hashable, Sendable {
    /// Starts recording a replacement key.
    case record
    /// Clears the current keys.
    case clear
    /// Restores the selected command's defaults.
    case reset

    /// This action's user-configurable command.
    package var command: ShortcutCommand {
        let title: L10nKey = switch self {
        case .record: .shortcutsRecordFocused
        case .clear: .shortcutsClearFocused
        case .reset: .shortcutsResetFocused
        }
        return ShortcutCommand("settings.shortcuts." + rawValue + "Focused", title: title, keys: [], scope: .settings, menu: .view)
    }
}

/// The Devices tab's configurable actions.
nonisolated package enum SessionSettingsShortcut: Sendable {
    /// Selects the preceding device.
    case previous
    /// Selects the following device.
    case next
    /// Opens Rename for the selected device.
    case rename
    /// Asks to sign out the selected device or opens the server's account page.
    case signOut
    /// Dismisses the old session offer for this Mac.
    case skipOld
    /// Retries loading the devices.
    case retry
    /// Stops an ongoing sign-out that the pane says is still waiting.
    case stopSignOut
}

/// Utilities offered by the visible Settings pane.
nonisolated package enum SettingsUtilityShortcut: Sendable {
    /// Changes whether local access is on.
    case toggleAgentAccess
    /// Re-reads Access and the app list when the pane offers Try Again.
    case retryAgentAccess
    /// Copies the setup text for the currently chosen target.
    case copyAgentSetup
    /// Reviews the selected request or additional abilities.
    case reviewAgent
    /// Opens the activity history for the selected app.
    case agentActivity
    /// Offers the selected app's removal confirmation.
    case removeAgent
    /// Offers the confirmation to forget all apps.
    case forgetAgents
    /// Retries the chosen account's storage measurement.
    case remeasureStorage
    /// Reads drafts from the focused damaged file or the sole file shown.
    case recoverKeptDrafts
    /// Offers to remove the focused damaged file or the sole file shown.
    case removeDamagedFile
}

extension ShortcutBindings {
    /// Puts the current modifier chord on a context menu item as it opens.
    func showKey(for command: ShortcutCommand, in item: NSMenuItem) {
        let key = keys(for: command).first { !$0.modifiers.isEmpty }
        item.keyEquivalent = key?.key ?? ""
        item.keyEquivalentModifierMask = key?.modifiers.mask ?? []
    }
}

/// The existing controls whose values live on this Mac.
nonisolated package enum LocalSettingsShortcut: Sendable {
    /// Applies the toggle link previews control.
    case toggleLinkPreviews
    /// Applies the toggle automatic spelling control.
    case toggleAutomaticSpelling
    /// Applies the clear media cache control.
    case clearMediaCache
    /// Applies the download never control.
    case downloadNever
    /// Applies the download one m b control.
    case downloadOneMB
    /// Applies the download five m b control.
    case downloadFiveMB
    /// Applies the download twenty m b control.
    case downloadTwentyMB
    /// Applies the use built in theme control.
    case useBuiltInTheme
    /// Applies the import theme control.
    case importTheme
    /// Applies the export theme control.
    case exportTheme
    /// Applies the remove theme control.
    case removeTheme
    /// Applies the copy theme schema control.
    case copyThemeSchema
    /// Applies the save theme schema control.
    case saveThemeSchema
    /// Applies the use default camera control.
    case useDefaultCamera
    /// Applies the microphone privacy control.
    case microphonePrivacy
    /// Applies the camera privacy control.
    case cameraPrivacy
}


/// The account form's buttons with fixed or current-state-only arguments.
nonisolated package enum AccountSettingsShortcut: Sendable {
    /// Change Password in Account Information.
    case changePassword
    /// Manage Account in Account Information.
    case manageAccount
    /// Sign Out of Account in Account Information.
    case signOut
    /// Sign Out of All Devices in Account Information.
    case signOutAll
    /// Deactivate Account in Account Information.
    case deactivate
    /// Create an Account from Guest in Account Information.
    case createAccount
    /// Choose Profile Photo in Account Information.
    case choosePhoto
    /// Remove Profile Photo in Account Information.
    case removePhoto
    /// Toggle Online Status in Account Information.
    case toggleOnline
    /// Toggle Time Zone Sharing in Account Information.
    case shareTimeZone
    /// Add Email Address in Account Information.
    case addEmail
    /// Add Phone Number in Account Information.
    case addPhone
    /// Retry Loading Contacts in Account Information.
    case retryContacts
}


/// The Notifications settings pane's fixed controls.
nonisolated package enum NotificationSettingsShortcut: Sendable {
    /// Turn All Notifications Back On in Notifications Settings.
    case enableAll
    /// Toggle Notifications on This Mac in Notifications Settings.
    case toggleDevice
    /// Toggle Background Notification Delivery in Notifications Settings.
    case toggleBackground
    /// Resolve Background Delivery in Notifications Settings.
    case fixBackground
    /// Open macOS Notification Settings in Notifications Settings.
    case openSystem
    /// Show Notification Previews in Notifications Settings.
    case privacyFull
    /// Show Notification Senders Only in Notifications Settings.
    case privacySender
    /// Hide Notification Content in Notifications Settings.
    case privacyHidden
    /// Notify on All Group Messages in Notifications Settings.
    case allGroupMessages
    /// Notify on Group Mentions and Keywords in Notifications Settings.
    case groupMentions
    /// Toggle Direct Chat Notifications in Notifications Settings.
    case toggleDirect
    /// Toggle Call Notifications in Notifications Settings.
    case toggleCalls
    /// Toggle Invite Notifications in Notifications Settings.
    case toggleInvites
    /// Retry Notification Change in Notifications Settings.
    case retry
}


/// Contextual actions of Privacy and Security.
nonisolated package enum PrivacySettingsShortcut: Sendable, Equatable {
    /// Toggle Invitations in Privacy and Security.
    case toggleInvitations
    /// Block Someone in Privacy and Security.
    case blockUser
    /// Retry Loading Blocked People in Privacy and Security.
    case retryBlocked
    /// Retry Privacy Change in Privacy and Security.
    case retryPrivacyChange
    /// Retry Loading Encryption Settings in Privacy and Security.
    case readEncryption
    /// Set Up Recovery in Privacy and Security.
    case setUpRecovery
    /// Change Recovery Key in Privacy and Security.
    case changeRecovery
    /// Enter Recovery Key in Privacy and Security.
    case enterRecovery
    /// Repair Key Storage in Privacy and Security.
    case repairRecovery
    /// Reset Key Backup in Privacy and Security.
    case resetBackup
    /// Export Message Keys in Privacy and Security.
    case exportKeys
    /// Import Message Keys in Privacy and Security.
    case importKeys
    /// Toggle Key Backup in Privacy and Security.
    case toggleBackup
    /// Create or Finish Setting Up Identity in Privacy and Security.
    case createIdentity
    /// Reset Identity in Privacy and Security.
    case resetIdentity
    /// Verify This Mac in Privacy and Security.
    case verifyThisMac
    /// Show Kept Recovery Key in Privacy and Security.
    case showKeptRecovery
    /// Confirm Security Action in Privacy and Security.
    case confirmSecurity
    /// Cancel Security Confirmation in Privacy and Security.
    case declineSecurity
    /// Dismiss Security Result in Privacy and Security.
    case dismissSecurity
}
