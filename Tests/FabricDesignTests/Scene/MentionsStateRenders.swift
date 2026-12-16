import AppKit
import FabricComponents
import FabricStrings
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Testing

/// Activity's Mentions tab, including the two separate places a retry can appear.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MentionsStateRenders {
    @Test(arguments: [FabricTestHarness.DesignAppearance.light, .dark])
    func mentionsListRendersItsStatesInLightAndDark(appearance: FabricTestHarness.DesignAppearance) throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "mentions-states")
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 540, height: 560), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance == .light ? .aqua : .darkAqua)
        defer { window.close() }
        let header = PageHeaderView(title: L10n.activityInboxTitle())
        header.titleLeading = 16
        header.titleLineTop = 16
        let feed = ActivityFeedPane(style: .fabric(contrast: .standard, textScale: 1), labels: .localized, header: header)
        window.contentView = feed
        let tabs = [
            ActivityFeedTab(id: "all", title: L10n.activityInboxAll()),
            ActivityFeedTab(id: "direct", title: L10n.railDirectMessages(), image: IconOutline.directMessages.image(side: 16)),
            ActivityFeedTab(id: "mentions", title: L10n.railMentions(), image: IconOutline.mentions.image(side: 16)),
            ActivityFeedTab(id: "threads", title: L10n.menuThreads(), image: IconOutline.threads.image(side: 16)),
        ]
        let mention = ActivityFeedRow(id: "1", sender: "Sam Evans", context: L10n.activityInboxMention(room: "design"),
                                      preview: "Are the prints ready?", time: "9:35 AM")
        let states: [(String, ActivityFeedState, [String])] = [
            ("mentions-loading", .init(tabs: tabs, selectedTab: "mentions", rows: [], isLoading: true), [L10n.activityFeedLoading()]),
            ("mentions-empty", .init(tabs: tabs, selectedTab: "mentions", rows: [], emptyTitle: L10n.activityInboxCaughtUp(),
                emptyMessage: L10n.activityInboxEmptyHint(), emptyEmoji: "✅", emptyLink: L10n.activityFeedShowAll()), [L10n.activityInboxCaughtUp()]),
            ("mentions-failed", .init(tabs: tabs, selectedTab: "mentions", rows: [], emptyTitle: L10n.activityInboxLoadFailed(),
                retryTitle: L10n.searchTryAgain()), [L10n.activityInboxLoadFailed(), L10n.searchTryAgain()]),
            ("mentions-older-failed", .init(tabs: tabs, selectedTab: "mentions", rows: [mention], notices: L10n.mentionsOlderFailed(),
                olderMentionsAction: L10n.mentionsOlderRetry()), [L10n.mentionsOlderFailed(), L10n.mentionsOlderRetry()]),
            ("mentions-importing", .init(tabs: tabs, selectedTab: "mentions", rows: [mention], notices: L10n.activityInboxImportingHistory()),
                [L10n.activityInboxImportingHistory()]),
        ]
        var outputs: [(String, RenderOutput, [String])] = []

        // Act
        for (name, state, expected) in states {
            feed.show(state)
            let key = try RenderKey(surface: "mentions", state: name, appearance: appearance, size: DesignSize(width: 540, height: 560))
            outputs.append((name, try WindowRenderer.render(window, RenderRequest(key: key), into: folder), expected))
        }

        // Assert
        for (name, output, expected) in outputs {
            let text = RenderedText.texts(in: output.sidecar) + output.sidecar.views.compactMap { $0.accessibility?.label }
            for word in expected {
                #expect(RenderedText.contains(word, in: text), "\(name) did not show \(word)")
            }
        }
    }
}
