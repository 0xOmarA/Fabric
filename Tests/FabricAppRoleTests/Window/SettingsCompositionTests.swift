import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCallMedia
import FabricCore
import FabricMedia
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricNotify
import FabricPresentation
import FabricRuntime
import FabricSearch
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import FabricTextLayout
import FabricUI
import FabricVoIP
import FabricWork
import Foundation
import Synchronization
import Testing

/// The Settings window composed in the bundle (ES 1.8.11): every pane is a view over its subsystem's model, and the
/// models' backends act in the account's owner and on the homeserver: the sessions list and sign-out with its
/// interactive authentication sheet, the ledger's and the push rules' notification settings, the security pane's key
/// export, the media cache and the text size.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SettingsCompositionTests {
    /// No pane of an account's Settings says that one must sign in: every pane draws its rows for the shown account (the
    /// notification pane once the account's facts were read, as `notificationsRead(_:)` waits for them), and the pane
    /// list holds the account's row, Add Account…, the hairline and the eight panes in their fixed order.
    @Test func everySettingsPaneShowsItsFormForTheShownAccount() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()

        // Act
        open.window.openSettings(.notifications)
        let controller = try #require(open.window.settings)
        let settings = open.session.settings
        _ = controller.panes.view(for: .notifications)
        await open.scene.settle { Self.notificationsRead(settings.notifications) }
        let models = try #require(controller.panes.accountModels(open.account.key))
        let rows = SettingsListRow.rows(accounts: controller.model.accounts)
        let width = controller.window?.frame.width
        await open.close()

        // Assert
        #expect(models.notifications != nil)
        #expect(controller.model.accounts.map(\.key) == [open.account.key])
        #expect(rows == [.account(open.account.key), .addAccount] + SettingsPaneKind.allCases.map { .pane($0) })
        #expect(width == 780)
    }

    /// Settings › Accounts lists the account's sessions as `GET /devices` answers, this device first.
    @Test func sessionsPaneListsTheServersDevicesThisDeviceFirst() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.scene.transport.answer(.get, "/_matrix/client/v3/devices", status: 200, body: Self.devices(["OLDLAPTOP", "APPROLEDEV"]))

        // Act
        open.window.openSettings(.account(open.account.key, tab: .devices))
        let sessions = open.session.settings.sessions
        await open.scene.settle { sessions.state.listing != .loading }
        let listing = sessions.state.listing
        await open.close()

        // Assert
        guard case .listed(let listed) = listing else {
            Issue.record("the sessions were not listed: \(listing)")
            return
        }
        #expect(listed.map(\.id.rawValue) == ["APPROLEDEV", "OLDLAPTOP"])
        #expect(listed.first?.isCurrent == true)
    }

    /// A push-rule setting of the notification pane (calls off) is recorded as a shared-document edit of the push rules.
    @Test func turningCallNotificationsOffRecordsThePushRuleEdit() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        open.window.openSettings(.notifications)
        let settings = open.session.settings
        await open.scene.settle { Self.notificationsRead(settings.notifications) }
        guard case .ready(let model) = settings.notifications else {
            Issue.record("the notification pane did not load: \(settings.notifications)")
            await open.close()
            return
        }

        // Act
        model.apply(.rule(.calls(.off)))
        let kinds = try await open.intentKinds(holding: "sync.sharedDocumentEdit", orOnceEnded: { await model.settled() })
        await open.close()

        // Assert
        #expect(kinds.contains("sync.sharedDocumentEdit"))
    }

    /// Settings › Appearance's text size slider changes the timeline's text size at once, as View › Bigger does, and keeps
    /// it.
    @Test func appearancePaneChangesTheTimelinesTextSize() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.window.openSettings(.appearance)
        let local = try #require(open.window.settings?.panes.local)

        // Act
        local.change { $0.textScale = .size17 }
        let size = open.window.textLayout.style.textSize.points
        let stored = open.scene.preferences.textSize.points
        await open.close()

        // Assert
        #expect(size == 17)
        #expect(stored == 17)
    }

    /// Settings › Messages & Media's Clear Media Cache… asks first and, confirmed, deletes the opened accounts' cached
    /// files, then measures the cache again.
    @Test func clearMediaCacheAsksAndDeletesTheCachedFiles() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let cacheFolder = open.scene.paths.account(open.account.key).mediaCache
        try FileManager.default.createDirectory(at: cacheFolder, withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: cacheFolder.appending(path: "leftover"))
        open.scene.prompts.confirmation = .confirmed
        open.window.openSettings(.messagesAndMedia)
        let local = try #require(open.window.settings?.panes.local)
        await open.scene.settle { local.facts.mediaCache != .measuring }

        // Act
        local.actions.clearMediaCache()
        await open.scene.settle { !FileManager.default.fileExists(atPath: cacheFolder.appending(path: "leftover").path(percentEncoded: false)) }
        let remains = FileManager.default.fileExists(atPath: cacheFolder.appending(path: "leftover").path(percentEncoded: false))
        await open.close()

        // Assert
        #expect(open.scene.prompts.confirmations == [AppCopy.clearMediaCacheQuestion])
        #expect(remains == false)
    }

    /// Clear Media Cache… clears "from this Mac" (fourth audit S-C7): the cache of an account signed in on this Mac that
    /// no window opened is cleared too, and nothing is said against it.
    @Test func clearMediaCacheClearsAnAccountNoWindowOpened() async throws {
        // Arrange
        let second = SecondAccountKey()
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            second.key = try await scene.signInSecondAccount().key
        }
        let key = try #require(second.key)
        let cacheFolder = open.scene.paths.account(key).mediaCache
        try FileManager.default.createDirectory(at: cacheFolder, withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: cacheFolder.appending(path: "leftover"))
        open.scene.prompts.confirmation = .confirmed
        open.window.openSettings(.messagesAndMedia)
        let local = try #require(open.window.settings?.panes.local)
        await open.scene.settle { local.facts.mediaCache != .measuring }
        let opened = open.window.openedSessions().map(\.surface.key)

        // Act
        local.actions.clearMediaCache()
        await open.scene.settle { !FileManager.default.fileExists(atPath: cacheFolder.appending(path: "leftover").path(percentEncoded: false)) }
        await open.scene.settle { local.facts.mediaCache != .measuring }
        let remains = FileManager.default.fileExists(atPath: cacheFolder.appending(path: "leftover").path(percentEncoded: false))
        let notCleared = local.facts.mediaCacheNotCleared
        await open.close()

        // Assert
        #expect(!opened.contains(key))
        #expect(remains == false)
        #expect(notCleared == false)
    }

    /// A cache Clear Media Cache… cannot clear is said under the row with Try Again (fourth audit S-C7), never only
    /// logged: a folder stands where the second account's cache index goes, so the index cannot be opened.
    @Test func aMediaCacheThatCannotBeClearedIsSaid() async throws {
        // Arrange
        let second = SecondAccountKey()
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            second.key = try await scene.signInSecondAccount().key
        }
        let key = try #require(second.key)
        let cacheFolder = open.scene.paths.account(key).mediaCache
        let index = cacheFolder.deletingLastPathComponent().appending(path: "media-index.sqlite", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: index, withIntermediateDirectories: true)
        open.scene.prompts.confirmation = .confirmed
        open.window.openSettings(.messagesAndMedia)
        let local = try #require(open.window.settings?.panes.local)
        await open.scene.settle { local.facts.mediaCache != .measuring }

        // Act
        local.actions.clearMediaCache()
        await open.scene.settle { local.facts.mediaCacheNotCleared }
        let notCleared = local.facts.mediaCacheNotCleared
        await open.close()

        // Assert
        #expect(notCleared)
    }

    /// Settings › Messages & Media › Typing › Correct spelling automatically (the owner's report of 2026-11-18): on at
    /// first; turned off, the conversation's box stops correcting and replacing text at once and keeps its underline,
    /// the thread's box shares the one choice, the choice is kept in the window's preferences and a window built again
    /// over them (a relaunch) starts with it off; Edit › Spelling and Grammar › Correct Spelling Automatically in a box
    /// turns it back on and the Settings row follows. The app's user defaults keep it across a new reading of them.
    @Test func spellingCorrectionAppliesToEveryBoxAndIsKept() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        try await open.showRoomWithRows(open.rooms[0])
        open.window.openSettings(.messagesAndMedia)
        let local = try #require(open.window.settings?.panes.local)
        let box = try #require(open.window.pane.composerSurface.composer?.textView)
        let shownFirst = local.values.correctsSpelling
        let defaults = try #require(UserDefaults(suiteName: try TestScratch.newDefaultsDomain(named: "spelling")))

        // Act
        local.change { $0.correctsSpelling = false }
        let applied = (box.isAutomaticSpellingCorrectionEnabled, box.isAutomaticTextReplacementEnabled, box.isContinuousSpellCheckingEnabled)
        let kept = open.scene.preferences.composerSpelling.correctsAutomatically
        let shared = open.window.threadCard.composerSurface.formatting.spelling === open.window.pane.composerSurface.formatting.spelling
        let relaunched = MainWindowController(parts: EditLifetimeCompositionTests.relaunchedParts(open.window.parts))
        let afterRelaunch = relaunched.parts.formatting.spelling.choices.correctsAutomatically
        relaunched.close()
        box.toggleAutomaticSpellingCorrection(nil)
        let backOn = (box.isAutomaticSpellingCorrectionEnabled, local.values.correctsSpelling)
        let stored = DefaultsWindowPreferences(defaults: defaults)
        let fresh = stored.composerSpelling
        stored.composerSpelling.correctsAutomatically = false
        let reread = DefaultsWindowPreferences(defaults: defaults).composerSpelling
        await open.close()

        // Assert
        #expect(shownFirst)
        #expect(applied == (false, false, true))
        #expect(!kept)
        #expect(shared)
        #expect(!afterRelaunch)
        #expect(backOn == (true, true))
        #expect(fresh == .standard)
        #expect(reread == ComposerSpellingChoices(correctsAutomatically: false, underlinesMisspellings: true, checksGrammar: true))
    }

    /// Advanced keeps both choices in the window's preferences. The running process keeps the engine it launched with.
    @Test func advancedKeepsBothSearchChoicesForTheNextLaunch() async throws {
        // Arrange
        let time = ManualTimeSource()
        let engines = try SeamResultsPageWindowTests.launchEngines(time: time.timeSource)
        let open = try await OpenWindow.launch(rooms: 0, time: time, search: engines)
        await open.scene.settled { open.window.openSettings(.advanced) }
        let settings = try #require(open.window.settings)
        let local = settings.panes.local
        let defaultChoice = local.values.searchEngine

        // Act
        local.change { $0.searchEngine = .blindIndex }
        let storedEarlier = open.scene.preferences.searchEngine
        let active = open.composition.process?.environment.search.choice
        local.change { $0.searchEngine = .searchFile }
        let storedNew = open.scene.preferences.searchEngine
        await open.close()

        // Assert
        #expect(defaultChoice == .searchFile)
        #expect(storedEarlier == .blindIndex)
        #expect(storedNew == .searchFile)
        #expect(active == .searchFile)
    }

    /// Settings › Messages & Media's automatic download limit is the limit the window's rows and galleries fetch under,
    /// and it is kept in the window's preferences.
    @Test func automaticDownloadLimitAppliesToTheWindowAndIsKept() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.window.openSettings(.messagesAndMedia)
        let local = try #require(open.window.settings?.panes.local)

        // Act
        local.change { $0.downloadLimit = 20_971_520 }
        let applied = open.window.downloadLimit.bytes
        let kept = open.scene.preferences.automaticDownloadLimit
        await open.close()

        // Assert
        #expect(applied == 20_971_520)
        #expect(kept == 20_971_520)
    }

    /// The download limit reaches search as soon as it changes (fourth audit S-C5): search's results and the field's
    /// recent photos fetch under "Never" once it is chosen, without the account being shown again.
    @Test func aDownloadLimitChangeReachesSearch() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.window.openSettings(.messagesAndMedia)
        let local = try #require(open.window.settings?.panes.local)
        let search = try #require(open.window.search)
        let resultsBefore = search.results.downloadLimit
        let fieldBefore = open.window.searchField.downloadLimit

        // Act
        local.change { $0.downloadLimit = 0 }
        let resultsAfter = search.results.downloadLimit
        let fieldAfter = open.window.searchField.downloadLimit
        await open.close()

        // Assert
        #expect(resultsBefore > 0)
        #expect(fieldBefore > 0)
        #expect(resultsAfter == 0)
        #expect(fieldAfter == 0)
    }

    /// Settings › Messages & Media › Link previews starts at its default (shown); a change is what the window's timelines
    /// read from then on, and it is kept in the window's preferences. There is no row for encrypted conversations, which
    /// never preview (fourth audit S-C4).
    @Test func linkPreviewSettingsApplyToTheWindowAndAreKept() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.window.openSettings(.messagesAndMedia)
        let local = try #require(open.window.settings?.panes.local)
        let shownFirst = local.values.linkPreviews

        // Act
        local.change { $0.linkPreviews.shown = .off }
        let applied = open.window.linkPreviewSettings.settings
        let kept = open.scene.preferences.linkPreviewSettings
        await open.close()

        // Assert
        #expect(shownFirst == .standard)
        #expect(applied == LinkPreviewSettings(shown: .off))
        #expect(kept == applied)
    }

    /// The link preview rows are offered for a full account whose server is not known to lack previews; once the
    /// window learnt from an answer that the server does not recognise the preview endpoint, Settings shows no rows,
    /// and the timelines ask that server nothing more.
    @Test func linkPreviewRowsGoWhenTheServerOffersNone() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.window.openSettings(.messagesAndMedia)
        let local = try #require(open.window.settings?.panes.local)
        await open.scene.settle { local.facts.mediaCache != .measuring }
        let before = local.facts.linkPreviews

        // Act
        open.window.linkPreviewSource.support.record(.unavailable(.network(.rejected(.unrecognized, status: 404))), for: open.account.key)
        open.window.openSettings(.messagesAndMedia)
        let reopened = try #require(open.window.settings?.panes.local)
        await open.scene.settle { reopened.facts.mediaCache != .measuring }
        let after = reopened.facts.linkPreviews
        let asks = open.window.linkPreviewSource.support.mayAsk(open.account.key)
        let kept = open.scene.preferences.linkPreviewSupport[open.account.key.rawValue]
        await open.close()

        // Assert
        #expect(before == .offered)
        #expect(after == .notOfferedByServer)
        #expect(!asks)
        #expect(kept.map { if case .notOffered = $0 { true } else { false } } == true)
    }

    /// Settings › Calls' Open Privacy Settings… opens the camera's and the microphone's panes in System Settings.
    @Test func callsPaneOpensThePrivacyPanes() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.window.openSettings(.calls)
        let local = try #require(open.window.settings?.panes.local)

        // Act
        local.actions.openPrivacySettings(.camera)
        local.actions.openPrivacySettings(.microphone)
        let opened = open.scene.systemSettings.opened
        await open.close()

        // Assert
        #expect(opened == [.cameraPrivacy, .microphonePrivacy])
    }

    /// Settings › Storage lists the damaged `ui.sqlite` copies kept in the data root.
    @Test func storagePaneListsTheDamagedInterfaceFiles() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let root = open.scene.paths.uiStore.deletingLastPathComponent()
        try Data("not a database".utf8).write(to: root.appending(path: "ui.sqlite.corrupt-1"))
        open.window.openSettings(.storage)
        _ = try #require(open.window.settings?.panes.view(for: .storage))

        // Act
        let storage = try #require(open.window.settings?.panes.storageModel)
        await open.scene.settled { await storage.settled() }
        let names = storage.state.files.map(\.name)
        await open.close()

        // Assert
        #expect(names == ["ui.sqlite.corrupt-1"])
    }

    /// Settings › Storage shows the account's encrypted share and "Keep all encrypted history on this Mac" as its store
    /// holds them; checking the box shows it checked at once and records `keptAll`, with the store's budget, through the
    /// account's inbox, so its owner writes the retention the compaction job reads (DC 16, 3.24.11,
    /// `keepAllEncryptedHistoryWritesTheRetention`).
    @Test func keepAllEncryptedHistoryWritesTheRetention() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        open.window.openSettings(.storage)
        let panes = try #require(open.window.settings?.panes)
        let key = open.account.key
        _ = panes.view(for: .storage)
        await open.scene.settle { panes.storageFigures().first { $0.account.key == key }?.retention != nil }
        let before = panes.storageFigures().first { $0.account.key == key }?.retention

        // Act
        panes.keepAllEncryptedHistory(true, for: key)
        let shown = panes.storageFigures().first { $0.account.key == key }?.retention?.keepsAll
        let rest = await open.scene.rest()
        let stored = try await open.scene.read(key) { snapshot throws(StoreFailure) in try CompactionRecord.read(in: snapshot).settings }
        await open.close()

        // Assert
        #expect(
            before
                == StorageRetentionFacts(
                    usedBytes: before?.usedBytes ?? -1, encryptedBytes: before?.encryptedBytes ?? -1, keepsAll: false,
                    budgetBytes: StoreBytes.defaultBudget.value))
        #expect(shown == true)
        #expect(rest == .resting)
        #expect(stored == StorageSettings(budget: .defaultBudget, encryptedHistory: .keptAll))
    }

    /// Choosing Storage again re-reads the store's report; the person checks "Keep all encrypted history" before that
    /// read lands. The read, which saw the store before the choice reached it, does not put the box back: it stays
    /// checked, and the store records `keptAll`. Before, the box unchecked itself while the store followed the click.
    @Test
    func aStoreReportReadBeforeTheChoiceReachedTheStoreKeepsTheBoxAsClicked() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        open.window.openSettings(.storage)
        let panes = try #require(open.window.settings?.panes)
        let model = try #require(open.window.settings?.model)
        let key = open.account.key
        _ = panes.view(for: .storage)
        await open.scene.settle { panes.storageFigures().first { $0.account.key == key }?.retention != nil }
        let before = panes.storageFigures().first { $0.account.key == key }?.retention?.keepsAll

        // Act
        model.select(SettingsPaneRow.pane(.appearance))
        model.select(SettingsPaneRow.pane(.storage))
        panes.keepAllEncryptedHistory(true, for: key)
        let rest = await open.scene.rest()
        let shown = panes.storageFigures().first { $0.account.key == key }?.retention?.keepsAll
        let stored = try await open.scene.read(key) { snapshot throws(StoreFailure) in try CompactionRecord.read(in: snapshot).settings }
        await open.close()

        // Assert
        #expect(before == false)
        #expect(rest == .resting)
        #expect(shown == true)
        #expect(stored.encryptedHistory == .keptAll)
    }

    /// Storage's figure for an account is its store's own report (`StorageReport`: the pages that hold data, the figure the
    /// budget is held to), never the files in the account's folder: a large file beside the store leaves the figure where
    /// the store puts it (3.24.11, `storageFiguresComeFromTheStore`).
    @Test func storageFiguresComeFromTheStore() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        let key = open.account.key
        try Data(repeating: 7, count: 1_048_576).write(to: open.scene.paths.account(key).directory.appending(path: "beside-the-store.bin"))
        _ = await open.scene.rest()

        // Act
        open.window.openSettings(.storage)
        let panes = try #require(open.window.settings?.panes)
        _ = panes.view(for: .storage)
        await open.scene.settle { panes.storageFigures().first { $0.account.key == key }?.used != nil }
        let shown = panes.storageFigures().first { $0.account.key == key }?.used
        let report = try await open.scene.read(key) { snapshot throws(StoreFailure) in try StorageReport.measure(in: snapshot) }
        await open.close()

        // Assert
        #expect(shown == report.space.live.value)
    }

    /// Storage's figures are read again when the pane is chosen again (3.24.11): a budget the account's store records after
    /// the first read shows once the person comes back to Storage, never the first figure for the life of the window.
    @Test func storageFiguresAreReadAgainWhenChosen() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        let key = open.account.key
        open.window.openSettings(.storage)
        let panes = try #require(open.window.settings?.panes)
        let model = try #require(open.window.settings?.model)
        _ = panes.view(for: .storage)
        await open.scene.settle { panes.storageFigures().first { $0.account.key == key }?.retention != nil }
        let before = panes.storageFigures().first { $0.account.key == key }?.retention?.budgetBytes
        let budget = try StoreBytes(StoreBytes.defaultBudget.value * 2)
        let settings = StorageSettings(budget: budget, encryptedHistory: .evictable)
        _ = try await open.session.surface.commands.submit(try Command(SetStorageSettingsCommand(settings: settings), lane: .independent, origin: .ui))
        _ = await open.scene.rest()
        let unchosen = panes.storageFigures().first { $0.account.key == key }?.retention?.budgetBytes

        // Act
        model.select(SettingsPaneRow.pane(.appearance))
        model.select(SettingsPaneRow.pane(.storage))
        await open.scene.settle { panes.storageFigures().first { $0.account.key == key }?.retention?.budgetBytes == budget.value }
        let after = panes.storageFigures().first { $0.account.key == key }?.retention?.budgetBytes
        await open.close()

        // Assert
        #expect(before == StoreBytes.defaultBudget.value)
        #expect(unchosen == before)
        #expect(after == budget.value)
    }

    /// An old session of this Mac the server no longer lists (a retired account of the same user on this Mac) is offered in
    /// the window's sessions pane; signing it out there (the server answers 200 for a device it already removed, T9)
    /// answers the offer `removed` through the account's inbox, so its owner records `retiredSessionsOffered` done, and the
    /// list loaded after the sign-out no longer shows the old session. The server is a legacy one (no `/auth_metadata`),
    /// so the account policy lets the sign-out go out natively (owner decision 15).
    @Test func signingTheOldSessionOutInThePaneRecordsTheOfferDone() async throws {
        // Arrange
        let open = try await Self.launchWithAnOldSession()
        let transport = open.scene.transport
        transport.answer(.get, Self.authMetadataPath, status: 404, body: Self.noOAuth)
        transport.answer(.get, "/_matrix/client/v3/devices", status: 200, body: Self.devices(["APPROLEDEV"]))
        transport.answer(.post, "/_matrix/client/v3/delete_devices", status: 200, body: "{}")
        open.window.openSettings(.account(open.account.key, tab: .devices))
        let sessions = open.session.settings.sessions
        await open.scene.settle { sessions.state.listing != .loading }
        let offered = sessions.state.listing
        guard case .listed = offered else {
            Issue.record("the sessions were not listed: \(offered)")
            await open.close()
            return
        }

        // Act
        sessions.requestSignOut(of: [try DeviceId("OLDLAPTOP")])
        sessions.confirmSignOut()
        await open.scene.settled { await sessions.settled() }
        let notice = sessions.state.notice
        let listing = sessions.state.listing
        guard notice == .signedOut(count: 1) else {
            Issue.record("the sign-out ended with \(String(describing: notice)), so the offer's answer is not waited for")
            await open.close()
            return
        }
        let item = try await Self.offerState(settledFrom: .pending, in: open)
        await open.close()

        // Assert
        #expect(offered.oldSessions == ["OLDLAPTOP"])
        #expect(notice == .signedOut(count: 1))
        #expect(listing.oldSessions.isEmpty)
        #expect(listing.devices == ["APPROLEDEV"])
        #expect(item == .done)
    }

    /// Not Now in the window's sessions pane answers the offer `declined`: the owner records `retiredSessionsOffered`
    /// declined, nothing is signed out, and the pane stops showing the old session the server no longer lists.
    @Test func notNowInThePaneRecordsTheOfferDeclined() async throws {
        // Arrange
        let open = try await Self.launchWithAnOldSession()
        let transport = open.scene.transport
        transport.answer(.get, "/_matrix/client/v3/devices", status: 200, body: Self.devices(["APPROLEDEV"]))
        open.window.openSettings(.account(open.account.key, tab: .devices))
        let sessions = open.session.settings.sessions
        await open.scene.settle { sessions.state.listing != .loading }
        let offered = sessions.state.listing
        guard case .listed = offered else {
            Issue.record("the sessions were not listed: \(offered)")
            await open.close()
            return
        }

        // Act
        sessions.declineOldSessions()
        await open.scene.settled { await sessions.settled() }
        let notice = sessions.state.notice
        let listing = sessions.state.listing
        guard notice == .oldSessionsKept else {
            Issue.record("Not Now ended with \(String(describing: notice)), so the offer's answer is not waited for")
            await open.close()
            return
        }
        let item = try await Self.offerState(settledFrom: .pending, in: open)
        let deletes = transport.count(.post, "/_matrix/client/v3/delete_devices")
        await open.close()

        // Assert
        #expect(offered.oldSessions == ["OLDLAPTOP"])
        #expect(notice == .oldSessionsKept)
        #expect(listing.oldSessions.isEmpty)
        #expect(item == .declined)
        #expect(deletes == 0)
    }

    /// A security action started while another process holds the account's lease waits for the owner (OwnerAccess)
    /// instead of failing at once: until exactly `OwnerAccess.ownerWait` of the scene's clock passed it is still running
    /// with nothing sent, and at that instant it ends failed because the account is not owned here, still with nothing
    /// sent.
    @Test func securityActionWaitsBehindAHeldAcquisitionAndFailsAfterExactlyOwnerWait() async throws {
        // Arrange
        let held = try await HeldAcquisition.launch()
        let actions = held.actions
        await held.scene.settled { actions.begin(.bootstrapCrossSigning) }
        let lead = try #require(await held.scene.waitForSleeper(labelled: "ownerAccess.bound"))
        await held.scene.time.advance(by: lead - .milliseconds(1))
        let stateJustBefore = actions.state
        let uploadsJustBefore = held.uploads

        // Act
        await held.scene.time.advance(by: .milliseconds(1))
        await held.scene.settle { Self.hasFinished(actions.state) }
        let state = actions.state
        let uploads = held.uploads
        let owned = await held.owned
        await held.close()

        // Assert
        #expect(lead == OwnerAccess.ownerWait)
        #expect(stateJustBefore == .running(.bootstrapCrossSigning))
        #expect(uploadsJustBefore == 0)
        #expect(state == .finished(.bootstrapCrossSigning, .failed(.storage(.ownershipLost))))
        #expect(uploads == 0)
        #expect(owned == false)
    }

    /// A security action started while another process holds the account's lease is held behind the acquisition: at
    /// rest it is still running, nothing reached the server and the account is not owned here; once the holder lets
    /// go, the app owns the account and the identity operation reaches the server, whose password challenge opens the
    /// window's stage sheet, after exactly one upload.
    @Test func securityActionHeldBehindTheAcquisitionReachesItsSheetOnceTheHolderLetsGo() async throws {
        // Arrange
        let held = try await HeldAcquisition.launch()
        let actions = held.actions
        let stages = held.stages
        await held.scene.settled { actions.begin(.bootstrapCrossSigning) }
        let rest = await held.scene.rest()
        let stateWhileHeld = actions.state
        let uploadsWhileHeld = held.uploads
        let ownedWhileHeld = await held.owned

        // Act
        held.releaseHolder()
        await held.scene.settle { Self.showsStageSheet(held.window.form, of: stages) || Self.hasFinished(actions.state) }
        let sheet = held.window.form
        let uploads = held.uploads
        let owned = await held.owned
        stages.cancel()
        await held.scene.settle { Self.hasFinished(actions.state) }
        await held.close()

        // Assert
        #expect(rest == .resting)
        #expect(stateWhileHeld == .running(.bootstrapCrossSigning))
        #expect(uploadsWhileHeld == 0)
        #expect(ownedWhileHeld == false)
        #expect(Self.showsStageSheet(sheet, of: stages))
        #expect(uploads == 1)
        #expect(owned)
    }

    /// Security › creating the identity runs EI's identity operation in the owner: the server's password challenge to the
    /// identity upload opens the window's stage sheet once, and cancelling it ends the action as cancelled by the user
    /// after exactly that one upload, with the composition at rest.
    @Test func creatingTheIdentityShowsTheStageSheetOnceAndItsCancelEndsItAfterOneUpload() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        open.scene.transport.answer(.post, ParkedAuthenticationCompositionTests.uploadPath, status: 401, body: Self.passwordChallenge)
        open.window.openSettings(.privacyAndSecurity)
        let actions = open.session.settings.securityActions
        let stages = open.session.settings.stages
        await open.scene.settled { actions.begin(.bootstrapCrossSigning) }
        await open.scene.settle { Self.showsStageSheet(open.window.form, of: stages) || Self.hasFinished(actions.state) }
        let sheet = open.window.form

        // Act
        stages.cancel()
        await open.scene.settle { Self.hasFinished(actions.state) }
        let rest = await open.scene.rest()
        let state = actions.state
        let uploads = open.scene.transport.count(.post, ParkedAuthenticationCompositionTests.uploadPath)
        let sheets = open.window.statistics.authenticationSheets
        await open.close()

        // Assert
        #expect(Self.showsStageSheet(sheet, of: stages))
        #expect(rest == .resting)
        #expect(state == .finished(.bootstrapCrossSigning, .cancelledByUser))
        #expect(uploads == 1)
        #expect(sheets == 1)
    }

    /// Security › Export Keys runs `e2ee.exportKeys` in the owner and writes the key file the user chose: the action
    /// completes with no session exported (the account has none), and the file is a key export the import's verifier
    /// accepts with the passphrase the user gave.
    @Test func exportingKeysThroughTheOwnersJobWritesAFileTheImportVerifies() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        let destination = try TestScratch.newFolder(named: "keys").appending(path: "fabric-keys.txt")
        let passphrase = Passphrase("an export passphrase")
        open.window.openSettings(.privacyAndSecurity)
        let actions = open.session.settings.securityActions

        // Act
        await open.scene.settled { actions.begin(.exportKeys(destination: destination, passphrase: passphrase)) }
        await open.scene.settle { Self.hasFinished(actions.state) }
        let state = actions.state
        let written = try Array(Data(contentsOf: destination))
        await open.close()

        // Assert
        #expect(state == .finished(.exportKeys(destination: destination, passphrase: passphrase), .completed(.exported(sessions: 0))))
        #expect(written.starts(with: Array("-----BEGIN MEGOLM SESSION DATA-----".utf8)))
        var verifier = KeyExportVerifier(passphrase: passphrase)
        #expect(throws: Never.self) {
            try verifier.consume(written)
            _ = try verifier.finish()
        }
    }

    /// Notifications › "Notifications on this Mac" off is written to the account's ledger by its owner, and the pane
    /// shows the setting it reads back, with notifications on this Mac off for that reason.
    @Test func deviceDeliveryOffIsWrittenToTheLedgerByTheOwnerAndShownByThePane() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        open.window.openSettings(.notifications)
        let settings = open.session.settings
        await open.scene.settle { Self.notificationsRead(settings.notifications) }
        guard case .ready(let model) = settings.notifications else {
            Issue.record("the notification pane did not load: \(settings.notifications)")
            await open.close()
            return
        }

        // Act
        model.apply(.deviceDelivery(.off))
        await open.scene.settled { await model.settled() }
        let rest = await open.scene.rest()
        let stored = try await open.scene.read(open.account.key) { snapshot throws(StoreFailure) in try LedgerPreferences.read(in: snapshot) }
        let snapshot = model.state.snapshot
        await open.close()

        // Assert
        #expect(rest == .resting)
        #expect(stored.delivery == .off)
        #expect(snapshot.deviceDelivery == .off)
        #expect(snapshot.effective == .off(.deviceDeliveryOff))
    }

    /// An account operation the server refuses for good is shown as failed and leaves `.serial(.accountSecurity)`: the
    /// user's next operation (another rename) goes out and succeeds instead of waiting behind the failed head (C54), with
    /// exactly the two renames sent.
    @Test func aRenameRefusedForGoodIsShownFailedAndTheNextRenameGoesOutAndSucceeds() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        let transport = open.scene.transport
        let path = "/_matrix/client/v3/devices/OLDLAPTOP"
        transport.answer(.get, Self.authMetadataPath, status: 404, body: Self.noOAuth)
        transport.answer(.get, "/_matrix/client/v3/devices", status: 200, body: Self.devices(["OLDLAPTOP", "APPROLEDEV"]))
        transport.answer(.put, path, status: 200, body: "{}")
        transport.answer(.get, path, status: 200, body: #"{"device_id":"OLDLAPTOP","display_name":"Old laptop"}"#)
        transport.answerOnce(.put, path, status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"not yours"}"#)
        open.window.openSettings(.account(open.account.key, tab: .devices))
        let sessions = open.session.settings.sessions
        await open.scene.settle { sessions.state.listing != .loading }
        sessions.rename(try DeviceId("OLDLAPTOP"), to: "Old laptop")
        await open.scene.settled { await sessions.settled() }
        let refused = sessions.state.notice

        // Act
        sessions.rename(try DeviceId("OLDLAPTOP"), to: "Old laptop")
        await open.scene.settled { await sessions.settled() }
        let rest = await open.scene.rest()
        let renamed = sessions.state.notice
        let puts = transport.count(.put, path)
        await open.close()

        // Assert
        guard case .failed = refused else {
            Issue.record("the refused rename was not shown as failed: \(String(describing: refused))")
            return
        }
        #expect(rest == .resting)
        #expect(renamed == .renamed)
        #expect(puts == 2)
    }

    /// Signing another session out runs `account.deleteDevices` in the owner: the server's password challenge opens the
    /// window's stage sheet once, the password the user enters is sent, and the session is gone, after exactly two
    /// sign-out requests.
    @Test func signingASessionOutShowsTheStageSheetOnceAndSendsTheEnteredPassword() async throws {
        // Arrange
        let open = try await ParkedAuthenticationCompositionTests.launch()
        let transport = open.scene.transport
        let deletes = ParkedAuthenticationCompositionTests.deleteDevicesPath
        transport.answer(.post, deletes, status: 200, body: "{}")
        transport.answerOnce(.post, deletes, status: 401, body: Self.passwordChallenge)
        let sessions = try await ParkedAuthenticationCompositionTests.sessions(of: open)
        let stages = open.session.settings.stages
        sessions.requestSignOut(of: [ParkedAuthenticationCompositionTests.oldDevice])
        sessions.confirmSignOut()
        await open.scene.settle { Self.showsStageSheet(open.window.form, of: stages) || sessions.state.notice != nil }
        let sheet = open.window.form

        // Act
        stages.submitPassword("correct horse")
        await open.scene.settle { sessions.state.notice != nil }
        let rest = await open.scene.rest()
        let notice = sessions.state.notice
        let bodies = transport.requests(.post, deletes)
        let sheets = open.window.statistics.authenticationSheets
        await open.close()

        // Assert
        #expect(Self.showsStageSheet(sheet, of: stages))
        #expect(rest == .resting)
        #expect(sheets == 1)
        #expect(notice == .signedOut(count: 1))
        #expect(bodies.count == 2)
        guard case .object(let auth)? = ParkedAuthenticationCompositionTests.auth(of: bodies.last) else {
            Issue.record("the second sign-out carried no auth object")
            return
        }
        #expect(auth["type"] == "m.login.password")
        #expect(auth["password"] == "correct horse")
    }

    /// Whether `form` is the window's stage sheet of `stages`.
    static func showsStageSheet(_ form: PresentedForm?, of stages: UIAStageModel) -> Bool {
        guard case .authentication(let shown)? = form?.kind else {
            return false
        }
        return shown === stages
    }

    /// Whether a security action finished.
    static func hasFinished(_ state: SecurityActionState) -> Bool {
        if case .finished = state {
            return true
        }
        return false
    }

    /// Launches the window over an account whose user has a retired account of device `OLDLAPTOP` on this Mac (its store
    /// gone), and waits until the owner's checklist offers it (`retiredSessionsOffered` pending).
    static func launchWithAnOldSession() async throws -> OpenWindow {
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            let registry = try await AccountRegistry.open(scene.paths, writer: .app, profile: .host, signals: LocalOnlySignals())
            let old = try AccountKey(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())
            let row = try await registry.create(NewRegistration(key: old, userId: account.userId, deviceId: try DeviceId("OLDLAPTOP"), homeserver: account.homeserver))
            guard case .applied(let creating) = try await registry.transition(old, from: row.sequence, to: .creating(.creatingStore)),
                case .applied = try await registry.transition(old, from: creating.sequence, to: .active),
                case .retired = try await AccountRetirement(registry: registry).retire(old, reason: .deviceRevoked(.hardLogout))
            else {
                throw OldSessionSetupError.registry
            }
        }
        await open.waitUntilOwned()
        _ = try await offerState(settledFrom: nil, in: open)
        return open
    }

    /// The `retiredSessionsOffered` state of the shown account once it is recorded and differs from `previous`, read
    /// through one reader pool now and at each commit of the window's feed; `nil`, with the issue recorded, when the
    /// scene comes to rest without it.
    static func offerState(settledFrom previous: BootstrapState?, in open: OpenWindow) async throws -> BootstrapState? {
        let readers = try open.scene.readers(of: open.account.key)
        return await open.scene.committed(feed: open.session.surface.feed) { () async -> BootstrapState? in
            let state = try? await readers.read { snapshot throws(StoreFailure) in
                try DeviceBootstrap.rows(in: snapshot).first { $0.item == .retiredSessionsOffered }?.state
            }.value
            guard let state, state != previous else {
                return nil
            }
            return state
        }
    }

    /// A `GET /devices` answer listing `devices`.
    static func devices(_ devices: [String]) -> String {
        let listed = devices.enumerated().map { #"{"device_id":"\#($0.element)","display_name":"\#($0.element)","last_seen_ts":\#(1_700_000_000_000 + $0.offset)}"# }
        return #"{"devices":[\#(listed.joined(separator: ","))]}"#
    }

    /// OAuth metadata with an account-management page.
    static let managedMetadata = [
        #"{"issuer":"https://offline.invalid/","authorization_endpoint":"https://offline.invalid/oauth/authorize","#,
        #""token_endpoint":"https://offline.invalid/oauth/token","registration_endpoint":"https://offline.invalid/oauth/register","#,
        #""response_types_supported":["code"],"grant_types_supported":["authorization_code","refresh_token"],"#,
        #""response_modes_supported":["query","fragment"],"code_challenge_methods_supported":["S256"],"#,
        #""account_management_uri":"https://offline.invalid/manage","account_management_actions_supported":["org.matrix.devices_list"]}"#,
    ].joined()

    /// Whether the notification pane has read the account's facts: ready, or unreadable. A test opens the pane once this
    /// process owns the account (`waitUntilOwned()`), whose custody check published the store's sealing key, so the
    /// pane's first read fails only on the store itself and an unreadable pane is an end, not a wait for the key.
    static func notificationsRead(_ pane: NotificationsPane) -> Bool {
        switch pane {
        case .ready, .unreadable: true
        case .notStarted, .loading: false
        }
    }

    /// The server's interactive-authentication challenge for the password stage.
    static let passwordChallenge = #"{"flows":[{"stages":["m.login.password"]}],"params":{},"session":"uia-session"}"#
}

/// Why the old-session scene could not be set up.
enum OldSessionSetupError: Error {
    /// A registry transition was refused.
    case registry
}

/// The sessions a listing shows.
extension SessionsListing {
    /// The device IDs, in order; none while it is not listed.
    var devices: [String] {
        guard case .listed(let sessions) = self else {
            return []
        }
        return sessions.map(\.id.rawValue)
    }

    /// The device IDs of the old sessions of this Mac it offers.
    var oldSessions: [String] {
        guard case .listed(let sessions) = self else {
            return []
        }
        return sessions.filter { if case .oldSessionOfThisMac = $0.origin { true } else { false } }.map(\.id.rawValue)
    }
}

/// A launched app whose account another process holds the lease of from before the launch, so the app's acquisition
/// waits for that holder (`observing(.waitingForYield)`, a wait only the test ends) until the test lets it go; its
/// window's Settings › Security is open. The server challenges the identity upload for a password.
@MainActor
private struct HeldAcquisition {
    /// The scene.
    let scene: AppScene
    /// The composition.
    let composition: AppComposition
    /// Its run.
    let run: Task<AppRunEnd, Never>
    /// The account.
    let account: AccountKey
    /// The account's ownership coordinator.
    let coordinator: OwnershipCoordinator
    /// The foreign holder of the account's lease, until released.
    private let holder: HeldHolderBox

    /// The window.
    let window: MainWindowController

    /// The security pane's actions.
    var actions: SecurityActionModel {
        window.session!.settings.securityActions
    }

    /// The window's stage sheet model.
    var stages: UIAStageModel {
        window.session!.settings.stages
    }

    /// The identity uploads the server saw.
    var uploads: Int {
        scene.transport.count(.post, ParkedAuthenticationCompositionTests.uploadPath)
    }

    /// Whether this process owns the account now.
    var owned: Bool {
        get async { await coordinator.runtime(of: account) != nil }
    }

    /// Signs in, holds the account's lease as a foreign process, launches, waits until the app waits for that holder,
    /// and opens Settings › Security.
    static func launch() async throws -> HeldAcquisition {
        let scene = try AppScene()
        let registered = try await scene.signIn()
        try await scene.join([SceneRoom(room: try RoomId("!early:fabric.test"), name: "Early")], in: registered.key)
        scene.transport.answer(.post, ParkedAuthenticationCompositionTests.uploadPath, status: 401, body: SettingsCompositionTests.passwordChallenge)
        let holder = try await scene.holdLeaseAsForeignProcess(of: registered.key)
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.milestones.waitFor("runtimeStarted")
        let coordinator = try #require(composition.process?.runtime.coordinator)
        let account = registered.key
        await scene.settle(untilAsync: { await coordinator.state(of: account) == .observing(.waitingForYield) })
        let window = try #require(composition.window)
        _ = try #require(window.session)
        window.openSettings(.privacyAndSecurity)
        return HeldAcquisition(
            scene: scene, composition: composition, run: run, account: account, coordinator: coordinator, holder: HeldHolderBox(holder), window: window)
    }

    /// Lets the foreign holder go: the app's acquisition goes on by itself from now on.
    func releaseHolder() {
        guard let held = holder.take() else {
            return
        }
        scene.release(held)
    }

    /// Lets the holder go if it still holds, then quits the app (its acquisition waits on the holder's lock, which only
    /// the release ends).
    func close() async {
        releaseHolder()
        _ = await scene.quit(composition, run: run)
    }
}

/// The foreign holder of a held acquisition, taken once when released.
@MainActor
private final class HeldHolderBox {
    /// The holder, until taken.
    private var holder: ForeignLeaseHolder?

    /// A box holding `holder`.
    init(_ holder: ForeignLeaseHolder) {
        self.holder = holder
    }

    /// The holder, the first time only.
    func take() -> ForeignLeaseHolder? {
        defer { holder = nil }
        return holder
    }
}

/// The second account's key, once the scene signed it in.
private final class SecondAccountKey: Sendable {
    /// The key, under a lock.
    private let stored = Mutex<AccountKey?>(nil)

    /// The key.
    var key: AccountKey? {
        get { stored.withLock { $0 } }
        set { stored.withLock { $0 = newValue } }
    }
}
