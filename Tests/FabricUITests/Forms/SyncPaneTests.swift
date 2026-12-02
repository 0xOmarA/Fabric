import AppKit
import FabricCore
import FabricPresentation
import FabricUI
import SwiftUI
import Testing

/// Settings › Sync drawn from an overview with every state, and the sidebar's sync line.
@MainActor
struct SyncPaneTests {
    /// The pane draws every group of an overview with two failed conversations, one in progress, one not started and
    /// one done, at the Settings measure, at the height the rows need; the picture goes to `FABRIC_SYNC_GALLERY` when it
    /// is set. The failed rows' "Failed" draws in the failure colour.
    @Test(arguments: DesignAppearance.allCases)
    func thePaneDrawsEveryGroup(appearance: DesignAppearance) throws {
        // Arrange
        let overview = try Self.overview(activity: .running)
        let rows = SyncOverviewRows(overview: overview) { _ in }.frame(width: 496, alignment: .leading)
            .environment(\.fabricContrast, ContrastSetting(appearance))
        let host = NSHostingView(rootView: rows)
        let size = CGSize(width: 496, height: host.fittingSize.height)
        let probe = LabelProbe(appearance: appearance, size: size)
        defer { probe.close() }
        host.frame = probe.sheet.bounds
        probe.sheet.addSubview(host)

        // Act
        let bitmap = try GalleryRenderer.bitmap(of: probe.laidOut())
        if let directory = ProcessInfo.processInfo.environment["FABRIC_SYNC_GALLERY"] {
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: URL(filePath: directory, directoryHint: .isDirectory).appending(path: "sync-pane-\(appearance.rawValue).png"))
        }
        let grid = try PixelGrid(bitmap)
        let failure = FabricColor.resolved(.fixed(.failure), in: appearance)
        let failureInk = (0..<grid.height).contains { y in (grid.width * 3 / 4..<grid.width).contains { x in grid[x: x, y: y].deltaE(to: failure) < 12 } }

        // Assert
        #expect(size.height > 300 && size.height < 560, "height \(size.height)")
        #expect(failureInk)
    }

    /// The page draws one bar, the overall line's, and no conversation in progress draws its own (A126: each of 43 rows
    /// carried a bar). Fails if a row draws a bar again or the page's bar goes.
    @Test func thePageDrawsOneBarAndNoRowItsOwn() throws {
        // Arrange
        let overview = try Self.overview(activity: .running)
        let inProgress = overview.conversations.filter { SyncPageGroup($0.state) == .inProgress }.count
        let rows = SyncOverviewRows(overview: overview) { _ in }.frame(width: 496, alignment: .leading)
            .environment(\.fabricContrast, ContrastSetting(.light))
        let host = NSHostingView(rootView: rows)
        let size = CGSize(width: 496, height: host.fittingSize.height)
        let probe = LabelProbe(appearance: .light, size: size)
        defer { probe.close() }
        host.frame = probe.sheet.bounds
        probe.sheet.addSubview(host)

        // Act
        let grid = try PixelGrid(try GalleryRenderer.bitmap(of: probe.laidOut()))
        let accent = FabricColor.resolved(.fixed(.accent), in: .light)
        let filled = (0..<grid.height).map { y in
            var run = 0
            var longest = 0
            for x in 0..<grid.width {
                run = grid[x: x, y: y].deltaE(to: accent) < 12 ? run + 1 : 0
                longest = max(longest, run)
            }
            return longest >= 40
        }
        let bars = zip(filled, [false] + filled).filter { $0 && !$1 }.count

        // Assert
        #expect(inProgress >= 1)
        #expect(bars == 1)
    }

    /// The words: the overall line counts the conversations and the share, a paused sync says why, an in-progress row
    /// says what is on this Mac and about what is left, a failed one why it failed.
    @Test func theWordsSayWhatIsLeftAndWhy() throws {
        // Arrange
        let running = try Self.overview(activity: .running)
        let paused = try Self.overview(activity: .paused(.offline))
        let row = try #require(running.conversations.first { $0.name == "Design reviews" })

        // Act
        let overall = SyncPageCopy.overall(running)
        let pausedLine = SyncPageCopy.overall(paused)

        // Assert
        #expect(overall == "Downloading message history. 28% of your messages are on this Mac. 1 of 5 conversations are complete.")
        #expect(
            pausedLine
                == "Paused: no connection to the server. 28% of your messages are on this Mac. 1 of 5 conversations are complete. Fabric continues when the connection is back.")
        #expect(SyncPageCopy.status(row) == "42%")
        #expect(SyncPageCopy.detail(row) == "1,200 messages on this Mac, about 1,650 left.")
        #expect(SyncPageCopy.failure(.connection) == "Fabric couldn't reach the server.")
        #expect(SyncPageCopy.group(.failed, count: 2) == "Failed (2)")
        #expect(SyncPageCopy.overall(SyncPageOverview(activity: .off, conversations: [])) == "This copy of Fabric doesn't download history.")
        #expect(SyncPageCopy.overall(try Self.finished()) == "Search includes all downloaded history: 68 conversations, 13,600 messages.")
    }

    /// An in-progress row with no estimate of what is left says how far back its history reaches and that its percentage
    /// is that span's share of the conversation's time, so rows holding the same count at different shares read apart
    /// (N28M-8); a reach within today names its time of day, so two that began today read apart too, and a year other
    /// than this one is named.
    @Test func aRowWithoutAnEstimateSaysHowFarBackItReaches() throws {
        // Arrange
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let locale = Locale(identifier: "en_US")
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 15)))
        let thisMorning = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 9, minute: 40)))
        let thisYear = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 3)))
        let lastYear = try #require(calendar.date(from: DateComponents(year: 2025, month: 7, day: 14)))
        let row = { (back: Date?) in
            SyncPageConversation(
                room: try RoomId("!a:example.org"), name: "Archive 39", messagesOnDevice: 251, estimatedRemaining: nil, state: .inProgress(fraction: 0.56),
                coveredBack: back)
        }

        // Act
        let recent = SyncPageCopy.detail(try row(thisYear), now: now, locale: locale, calendar: calendar)
        let older = SyncPageCopy.detail(try row(lastYear), now: now, locale: locale, calendar: calendar)
        let unknown = SyncPageCopy.detail(try row(nil), now: now, locale: locale, calendar: calendar)
        let today = SyncPageCopy.detail(try row(thisMorning), now: now, locale: locale, calendar: calendar)

        // Assert
        #expect(recent == "251 messages on this Mac, back to November 3: 56% of the conversation's time.")
        #expect(older == "251 messages on this Mac, back to July 14, 2025: 56% of the conversation's time.")
        #expect(today == "251 messages on this Mac, back to 9:40\u{202F}AM today: 56% of the conversation's time.", "\(today)")
        #expect(unknown == "251 messages on this Mac.")
    }

    /// The sidebar shows "Syncing history 42%" as one link to Settings › Sync, pinned against the fold, while the sync runs,
    /// "paused" while it waits, and nothing once every conversation is done or in a copy whose sync is off.
    @Test func theSidebarLineShowsOnlyWhileConversationsAreLeft() throws {
        // Arrange
        let running = try Self.overview(activity: .running)
        let paused = try Self.overview(activity: .paused(.offline))
        let done = SyncPageOverview(
            activity: .complete,
            conversations: [SyncPageConversation(room: try RoomId("!d:example.org"), name: "Done", messagesOnDevice: 4, estimatedRemaining: nil, state: .done)])

        // Act
        let line = HealthLine.historySync(running)
        let pausedLine = HealthLine.historySync(paused)

        // Assert
        #expect(line?.text == "Syncing history \(running.percent)%")
        #expect(line?.button?.title == line?.text && line?.linkOnly == true)
        #expect(line?.pinned == true)
        #expect(line?.button?.action == .fix(.showSettings(.sync)))
        #expect(pausedLine?.text == "History sync paused \(paused.percent)%")
        #expect(HealthLine.historySync(done) == nil)
        #expect(HealthLine.historySync(SyncPageOverview(activity: .off, conversations: [])) == nil)
        #expect(HealthLine.historySync(nil) == nil)
    }

    /// While the sync runs its share is never folded: with two notices already shown (notifications off, no recovery) the
    /// footer's two rows are the share and "2 more…", never the two notices with the share folded; once the sync is done
    /// the two notices show again. Fails if the sync's line can fold.
    @Test func theSyncLineLeadsTheFooterOverTheAccountsNotices() throws {
        // Arrange
        let wording = HealthWording(server: "example.org", user: "@you:example.org")
        let notices = [HealthLine.of(.offline, wording: wording), HealthLine.of(.ownershipBlocked, wording: wording)]
        let running = try Self.overview(activity: .running)
        let footer = HealthLinesView(actions: QuietFooterActions())
        footer.show(notices)
        let before = footer.rows.map { $0.line?.text ?? $0.button?.title ?? "" }

        // Act
        footer.show(HealthLine.withHistorySync(notices, running))
        let syncing = footer.rows.map { $0.line?.text ?? $0.button?.title ?? "" }
        let installed = footer.rows.allSatisfy { row in footer.subviews.contains { $0 === row } } && footer.subviews.filter { $0 is HealthLineRowView }.count == 2
        footer.show(HealthLine.withHistorySync(notices, SyncPageOverview(activity: .complete, conversations: [])))
        let after = footer.rows.map { $0.line?.text ?? $0.button?.title ?? "" }

        // Assert
        #expect(before == notices.map(\.text))
        #expect(syncing == ["Syncing history \(running.percent)%", "2 more…"])
        #expect(installed)
        #expect(after == before)
    }

    /// The footer's fold rule: what needs the person now and a running sync's share are never folded and come first, in
    /// that order, at any limit; the reminders take the rows left and fold into "N more…"; with nothing pinned the first
    /// reminder shows above "N more…" as before. Fails if a pinned line folds or a reminder outranks it.
    @Test func theFooterNeverFoldsWhatNeedsYouNowOrARunningSync() {
        // Arrange
        let unverified = HealthLine(glyph: .attention, text: "Verify this Mac", pinned: true)
        let sync = HealthLine(glyph: .syncing, text: "Syncing history, 42%", progress: 0.42, pinned: true)
        let reminders = [HealthLine(glyph: .attention, text: "Notifications are off"), HealthLine(glyph: .attention, text: "No recovery key")]

        // Act
        let all = HealthLine.footerRows(reminders + [unverified, sync], limit: 2)
        let shortPane = HealthLine.footerRows(reminders + [sync], limit: 1)
        let syncAndOne = HealthLine.footerRows([reminders[0], sync], limit: 2)
        let remindersOnly = HealthLine.footerRows(reminders + [reminders[0]], limit: 2)
        let fits = HealthLine.footerRows(reminders, limit: 2)

        // Assert
        #expect(all.shown == [unverified, sync] && all.folded == 2)
        #expect(shortPane.shown == [sync] && shortPane.folded == 2)
        #expect(syncAndOne.shown == [sync, reminders[0]] && syncAndOne.folded == 0)
        #expect(remindersOnly.shown == [reminders[0]] && remindersOnly.folded == 2)
        #expect(fits.shown == reminders && fits.folded == 0)
    }

    /// A finished page is its summary and a fold: 68 complete conversations draw one line and the disclosure, never 68
    /// rows of the same word (A127); opened, the fold lists them. Fails if the complete rows showed unasked.
    @Test func aFinishedPageFoldsItsCompleteConversations() throws {
        // Arrange
        let finished = try Self.finished()
        let folded = NSHostingView(rootView: SyncOverviewRows(overview: finished) { _ in }.frame(width: 496, alignment: .leading))
        let open = NSHostingView(rootView: SyncOverviewRows(overview: finished, retry: { _ in }, showsComplete: true).frame(width: 496, alignment: .leading))

        // Act
        let foldedHeight = folded.fittingSize.height
        let openHeight = open.fittingSize.height

        // Assert
        #expect(foldedHeight < 90, "folded \(foldedHeight)")
        #expect(openHeight > 68 * 20, "open \(openHeight)")
        #expect(SyncPageCopy.showComplete(68) == "Show complete conversations (68)")
    }

    /// 68 complete conversations of 200 messages each.
    static func finished() throws -> SyncPageOverview {
        SyncPageOverview(
            activity: .complete,
            conversations: try (1...68).map { index in
                SyncPageConversation(
                    room: try RoomId("!room\(index):example.org"), name: "Archive \(index)", messagesOnDevice: 200, estimatedRemaining: 0, state: .done)
            })
    }

    /// An overview with two failed conversations, one in progress at 42%, one not started and one done.
    static func overview(activity: SyncPageActivity) throws -> SyncPageOverview {
        SyncPageOverview(
            activity: activity,
            conversations: [
                SyncPageConversation(room: try RoomId("!a:example.org"), name: "Design reviews", messagesOnDevice: 1_200, estimatedRemaining: 1_650,
                                     state: .inProgress(fraction: 0.42)),
                SyncPageConversation(room: try RoomId("!b:example.org"), name: "Ava Chen", messagesOnDevice: 20, estimatedRemaining: nil, state: .notStarted),
                SyncPageConversation(room: try RoomId("!c:example.org"), name: "Release planning", messagesOnDevice: 80, estimatedRemaining: nil,
                                     state: .failed(.connection)),
                SyncPageConversation(room: try RoomId("!d:example.org"), name: "Announcements", messagesOnDevice: 400, estimatedRemaining: nil, state: .done),
                SyncPageConversation(room: try RoomId("!e:example.org"), name: "Old archive", messagesOnDevice: 20, estimatedRemaining: nil,
                                     state: .failed(.refused)),
            ])
    }
}

/// Footer actions that do nothing.
private struct QuietFooterActions: BannerActions {
    /// Does nothing.
    func perform(_ button: BannerButton) {}
}
