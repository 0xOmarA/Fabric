import AppKit
import FabricAPI
import FabricCore
import FabricMedia
import FabricPresentation
import FabricRichText
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricStrings
import FabricTextLayout
import FabricTestTime
import Foundation
import Testing

@testable import FabricUI

/// Link previews in the timeline (ES 1.5.8, DESIGN C42) over a real account store and a scripted preview source: what
/// asks, what shows, what a card does to the reading position, and what the person can do with a card.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct LinkPreviewTimelineTests {
    /// The room.
    static let room = try! RoomId("!previews:example.org")

    /// `count` messages from `start`; the ones in `links` carry a link to `https://example.com/<index>`.
    static func messages(_ count: Int, from start: Int = 0, links: Set<Int>) -> [ListsMessage] {
        (start..<(start + count)).map { index in
            let body = links.contains(index) ? "see https://example.com/\(index) for it" : "message number \(index)"
            return ListsMessage("$m\(index)", in: room, body: body, at: 1_700_000_100_000 + Int64(index) * 1_000)
        }
    }

    /// A card for a message above the viewport arrives without moving what the reader reads: nothing is reserved while
    /// the preview loads (the row keeps its height), the row grows by the card once it arrives, and the first visible
    /// row keeps its offset from the viewport's top to the half point.
    @Test func cardArrivingAboveTheViewportKeepsTheReadingPosition() async throws {
        // Arrange
        let scene = try await PreviewScene.make(Self.messages(40, links: [9]))
        let timeline = scene.window.timeline
        let row = try #require(timeline.index(of: .item(.event(try EventId("$m9")))))
        let restingHeight = timeline.table.rect(ofRow: row).height
        scene.source.holding = true
        scene.scroll(toY: timeline.table.rect(ofRow: row).maxY + 120)
        await scene.source.untilAsked(1)
        let whileLoading = timeline.table.rect(ofRow: row).height
        let before = scene.reading()

        // Act
        scene.source.release()
        await scene.previews.untilSettled()
        scene.window.layout()
        let after = scene.reading()

        // Assert
        #expect(scene.source.asked == ["https://example.com/9"])
        #expect(timeline.statistics.previewUpdates == 1)
        #expect(whileLoading == restingHeight)
        #expect(timeline.table.rect(ofRow: row).height > restingHeight + 40)
        #expect(before.row != nil && after.row == before.row)
        #expect(abs(after.offset - before.offset) < 0.5)
        scene.close()
    }

    /// A list pinned to the newest message stays pinned when that message's card arrives, and the card shows in its row
    /// as one link element named by its title and site, whose press opens the link and whose Hide Preview child removes
    /// the card and shrinks the row back.
    @Test func newestMessagesCardKeepsTheListPinnedAndCanBeOpenedAndHidden() async throws {
        // Arrange
        let scene = try await PreviewScene.make(Self.messages(30, links: [29]))
        let timeline = scene.window.timeline
        let row = try #require(timeline.index(of: .item(.event(try EventId("$m29")))))
        let restingHeight = timeline.table.rect(ofRow: row).height

        // Act
        await scene.previews.untilSettled()
        scene.window.layout()
        let pinned = timeline.isPinnedToLiveEdge
        let card = try #require(scene.window.rowViews()[row]?.previewCards.first { !$0.isHidden })
        let label = card.accessibilityLabel()
        let role = card.accessibilityRole()
        let children = (card.accessibilityChildren() ?? []).compactMap { $0 as? any NSAccessibilityProtocol }
        _ = card.accessibilityPerformPress()
        _ = children.first?.accessibilityPerformPress()
        await Task.yield()
        scene.window.layout()

        // Assert
        #expect(pinned)
        #expect(role == .link)
        #expect(label == L10n.linkPreviewLabelWithDescription(title: "Page 29", site: "Example", description: "A page about 29."))
        #expect(timeline.statistics.previewUpdates == 2)
        #expect(children.map { $0.accessibilityLabel() } == ["Hide Preview"])
        #expect(scene.window.actions.opened.map(Self.url) == ["https://example.com/29"])
        #expect(timeline.table.rect(ofRow: row).height == restingHeight)
        #expect(scene.window.rowViews()[row]?.previewCards.allSatisfy(\.isHidden) ?? true)
        #expect(timeline.isPinnedToLiveEdge)
        scene.close()
    }

    /// A hidden preview stays hidden: a timeline built again over the same hidden store (a relaunch) neither shows the
    /// card nor asks the server for it.
    @Test func hiddenPreviewStaysHiddenAfterARelaunch() async throws {
        // Arrange
        let store = MemoryHiddenLinkPreviewStore()
        let first = try await PreviewScene.make(Self.messages(10, links: [9]), hidden: store)
        await first.previews.untilSettled()
        first.window.timeline.hidePreview(try PreviewURL("https://example.com/9"), on: try #require(first.window.timeline.displayed.last))
        first.close()

        // Act
        let second = try await PreviewScene.make(Self.messages(10, links: [9]), hidden: store, release: first.store)
        await second.previews.untilSettled()

        // Assert
        #expect(first.window.timeline.statistics.previewUpdates == 2)
        #expect(second.window.timeline.previewsAsked == 1)
        #expect(store.hiddenLinkPreviewKeys.count == 1)
        #expect(!store.hiddenLinkPreviewKeys[0].contains("example"))
        #expect(second.source.asked.isEmpty)
        #expect(second.window.timeline.statistics.previewUpdates == 0)
        second.close()
    }

    /// A preview the server cannot give (it has previews turned off, answers nothing useful or fails) shows nothing:
    /// no card, no change of the row's height, no update.
    @Test func previewWithNothingToShowLeavesTheRowAsItWas() async throws {
        // Arrange
        let scene = try await PreviewScene.make(Self.messages(10, links: [7, 8, 9]), answers: [
            "https://example.com/7": .unavailable(.network(.rejected(.forbidden, status: 403))),
            "https://example.com/8": .unavailable(.empty),
            "https://example.com/9": .unavailable(.network(.connectivity(.noPath))),
        ])
        let timeline = scene.window.timeline
        let heights = (0..<timeline.displayed.count).map { timeline.table.rect(ofRow: $0).height }

        // Act
        await scene.previews.untilSettled()

        // Assert
        #expect(scene.source.asked.count == 3)
        #expect(timeline.statistics.previewUpdates == 0)
        #expect((0..<timeline.displayed.count).map { timeline.table.rect(ofRow: $0).height } == heights)
        #expect(scene.window.rowViews().values.allSatisfy { $0.previewCards.allSatisfy(\.isHidden) })
        scene.close()
    }

    /// In an encrypted room no preview is asked for, with "Show link previews" on, however the viewport moves (DESIGN
    /// 3.24.7, fourth audit S-C4): a preview request would hand the server an address out of an encrypted message. (The
    /// same message in an unencrypted room asks: `cardArrivingAboveTheViewportKeepsTheReadingPosition`.)
    @Test func anEncryptedRoomNeverAsksForAPreview() async throws {
        // Arrange
        let encryption = ListsMessage(
            "$enc", in: Self.room, from: ListsStore.alice, type: "m.room.encryption", content: #"{"algorithm":"m.megolm.v1.aes-sha2"}"#,
            at: 1_700_000_000_000, stateKey: "")
        let encrypted = try await PreviewScene.make(Self.messages(10, links: [9]), state: [encryption])
        let encryptedTimeline = encrypted.window.timeline
        await encrypted.window.run { encryptedTimeline.rowContext.room.encryption == .encrypted }
        encrypted.settings.settings = LinkPreviewSettings(shown: .on)

        // Act
        encryptedTimeline.linkPreviewSettingsChanged()
        encryptedTimeline.viewportChanged()
        await encrypted.previews.untilSettled()

        // Assert
        #expect(encrypted.source.asked.isEmpty)
        #expect(encrypted.window.rowViews().values.allSatisfy { $0.previewCards.allSatisfy(\.isHidden) })
        encrypted.close()
    }

    /// A room whose state turns link previews off (`org.matrix.room.preview_urls` with `disable: true`) asks for no
    /// preview, the room's administrators having said no (fourth audit S-C3, the lead's decision of 2026-11-17): off
    /// means nothing is asked, not only that nothing shows. The same event with `disable: false` leaves the room asking,
    /// so the silence is the event's.
    @Test(arguments: [true, false])
    func aRoomThatTurnedPreviewsOffAsksForNone(disabled: Bool) async throws {
        // Arrange
        let setting = ListsMessage(
            "$previews", in: Self.room, from: ListsStore.alice, type: "org.matrix.room.preview_urls", content: #"{"disable":\#(disabled)}"#,
            at: 1_700_000_000_000, stateKey: "")
        let scene = try await PreviewScene.make(Self.messages(10, links: [9]), state: [setting])
        let timeline = scene.window.timeline

        // Act
        timeline.viewportChanged()
        await scene.previews.untilSettled()
        let asked = scene.source.asked
        let read = timeline.rowContext.room.previewSetting
        scene.close()

        // Assert
        #expect(read == (disabled ? .turnedOff : .allowed))
        #expect(asked == (disabled ? [] : ["https://example.com/9"]))
    }

    /// Revocation is visible in the real table's next frame while an older preview reply is still in flight.
    @Test(arguments: [false, true])
    func removingTheLastLinkOrRevokingRoomPolicyClearsTheCards(revokeWithRoomState: Bool) async throws {
        // Arrange
        let first = "https://example.com/kept"
        let late = "https://example.com/late"
        let rowID = TimelineRowID.item(.event(try EventId("$m9")))
        let message = ListsMessage("$m9", in: Self.room, body: "\(first) \(late)", at: 1_700_000_109_000)
        let messages = Self.messages(9, links: []) + [message] + Self.messages(70, from: 10, links: [])
        let scene = try await PreviewScene.make(messages) {
            $0.fail(late, times: 1, with: .unavailable(.network(.serverUnavailable(status: 502))))
        }
        defer { scene.source.release(); scene.close() }
        let timeline = scene.window.timeline
        let index = try #require(timeline.index(of: rowID))
        scene.scroll(toY: timeline.table.rect(ofRow: index).minY)
        await scene.previews.untilSettled()
        scene.window.layout()
        let card = try #require(scene.window.rowViews()[index]?.previewCards.first { !$0.isHidden })
        let shownHeight = timeline.table.rect(ofRow: index).height
        try #require(scene.previews.cards(for: rowID).map { $0.url.text } == [first])
        try #require(scene.previews.retriesWaiting == 1)
        await scene.time.continuous.sleepers(atLeast: 1)
        scene.source.holding = true
        await scene.time.continuous.advance(by: .seconds(2))
        await scene.source.untilAsked(3)
        scene.scroll(toY: timeline.table.rect(ofRow: index).maxY + 120)
        let before = scene.reading()

        // Act
        if revokeWithRoomState {
            let setting = ListsMessage(
                "$denied", in: Self.room, from: ListsStore.alice, type: "org.matrix.room.preview_urls", content: #"{"disable":true}"#,
                at: 1_700_000_500_000, stateKey: "")
            try await scene.store.sync([], state: [setting])
            await scene.window.run { timeline.rowContext.room.previewSetting == .turnedOff }
        } else {
            let replacement = ListsMessage(
                "$removed-link", in: Self.room, from: ListsStore.alice, type: "m.room.message",
                content: #"{"msgtype":"m.text","body":"* Link removed","m.new_content":{"msgtype":"m.text","body":"Link removed"},"m.relates_to":{"rel_type":"m.replace","event_id":"$m9"}}"#,
                at: 1_700_000_500_000)
            try await scene.store.sync([replacement])
            await scene.window.run {
                guard let index = timeline.index(of: rowID), case .message(let message) = timeline.displayed[index].content else { return false }
                return VisibleText.shown(of: message.document) == "Link removed"
            }
        }
        let changed = try #require(timeline.index(of: rowID))
        let after = scene.reading()
        let revokedHeight = timeline.table.rect(ofRow: changed).height
        let revoked = timeline.configuration(at: changed)?.previews.isEmpty
        scene.source.release()
        await scene.previews.untilSettled()
        scene.window.layout()

        // Assert
        #expect(revoked == true && revokedHeight < shownHeight)
        #expect(scene.previews.cards(for: rowID).isEmpty)
        #expect(timeline.table.rect(ofRow: changed).height == revokedHeight)
        #expect(scene.source.asked == [first, late, late])
        #expect(before.row != nil && before.row == after.row && abs(before.offset - after.offset) < 0.5)
        scene.scroll(toY: timeline.table.rect(ofRow: changed).minY)
        let current = try #require(scene.window.rowViews()[changed])
        let allPreviewsHidden = current.previewCards.allSatisfy { $0.isHidden }
        #expect(allPreviewsHidden)
        #expect(!card.accessibilityPerformPress())
        #expect(card.accessibilityChildren()?.isEmpty == true)
        #expect(scene.window.actions.opened.isEmpty)
    }

    /// Messages far from the viewport never ask: in a long room pinned to its newest message, only links within a screen
    /// of what is visible are asked for.
    @Test func messagesFarFromTheViewportNeverAsk() async throws {
        // Arrange
        let scene = try await PreviewScene.make(Self.messages(120, links: Set(0..<120)), answers: [:])

        let timeline = scene.window.timeline
        let viewport = timeline.scrollView.contentView.documentVisibleRect
        let near = timeline.table.rows(in: viewport.insetBy(dx: 0, dy: -viewport.height * TimelineLinkPreviews.nearScreens))

        // Act
        await scene.previews.untilSettled()

        // Assert
        #expect(!scene.source.asked.contains("https://example.com/0"))
        #expect(scene.source.asked.contains("https://example.com/119"))
        #expect(scene.source.asked.count <= near.length)
        #expect(scene.source.asked.count < 120 / 2)
        scene.close()
    }

    /// The URL of an opened link.
    static func url(_ target: RegionTarget) -> String? {
        guard case .link(let link) = target else {
            return nil
        }
        return link.url.rawValue
    }
}

/// One timeline window with previews over a scripted source.
@MainActor
struct PreviewScene {
    /// The store.
    let store: ListsStore
    /// The window.
    let window: TimelineWindow
    /// The preview source.
    let source: ScriptedLinkPreviews
    /// The settings the timeline reads.
    let settings: LinkPreviewSettingsSource
    /// The timeline's previews.
    let previews: TimelineLinkPreviews
    /// The clock a failed link's retry waits on, which only the test moves.
    let time: ManualTimeSource

    /// A window showing `messages` (after `state`) in `LinkPreviewTimelineTests.room`, whose links are answered from
    /// `answers` (a page titled "Page <n>" of the site "Example" for each link not in it, unless `answers` is given),
    /// with hidden previews kept in `hidden`; `release` is an earlier scene's store, released first; `script` adjusts the
    /// source before the window first asks.
    static func make(
        _ messages: [ListsMessage], state: [ListsMessage] = [], answers: [String: LinkPreviewOutcome]? = nil,
        hidden: MemoryHiddenLinkPreviewStore = MemoryHiddenLinkPreviewStore(), release earlier: ListsStore? = nil,
        before script: (ScriptedLinkPreviews) -> Void = { _ in }
    ) async throws -> PreviewScene {
        if let earlier {
            await earlier.release()
        }
        let store = try await ListsStore.make()
        try await store.join(LinkPreviewTimelineTests.room, name: "Previews", members: [ListsStore.alice])
        if state.isEmpty {
            try await store.sync(messages)
        } else {
            try await store.sync(messages, state: state)
        }
        let time = ManualTimeSource()
        let source = ScriptedLinkPreviews(answers: answers, time: time)
        script(source)
        let settings = LinkPreviewSettingsSource()
        let previews = TimelineLinkPreviews(
            source: source, settings: settings, hidden: HiddenLinkPreviews(store: hidden), clock: time.timeSource.continuous)
        let window = TimelineWindow(store: store, previews: previews)
        _ = await window.show(LinkPreviewTimelineTests.room)
        // The rows ask for previews only once the room's encryption is known, from a read of the room's rules of its own
        // that lands after the rows (RoomCapabilitiesModel); until then `previews.untilSettled()` finds no fetch and
        // returns. Frames run until the rows were configured with the rules read, so the fetches a test waits for started.
        await window.run { window.timeline.roomRulesRead }
        return PreviewScene(store: store, window: window, source: source, settings: settings, previews: previews, time: time)
    }

    /// Scrolls the timeline so `y` is the viewport's top.
    func scroll(toY y: CGFloat) {
        let clip = window.timeline.scrollView.contentView
        clip.scroll(to: NSPoint(x: 0, y: y))
        window.timeline.scrollView.reflectScrolledClipView(clip)
        window.layout()
    }

    /// The first visible row and its offset from the viewport's top.
    func reading() -> (row: TimelineRowID?, offset: CGFloat) {
        let timeline = window.timeline
        let visible = timeline.scrollView.contentView.documentVisibleRect
        let first = timeline.table.rows(in: visible).location
        return (timeline.displayed.indices.contains(first) ? timeline.displayed[first].id : nil, timeline.table.rect(ofRow: first).minY - visible.minY)
    }

    /// Closes the window and releases the store.
    func close() {
        window.close()
        let store = store
        Task { await store.release() }
    }
}

/// A preview source that answers from a script and records what it was asked and when, optionally holding every answer
/// until the test releases them, and optionally failing a link's first asks.
@MainActor
final class ScriptedLinkPreviews: LinkPreviewSource {
    /// The answers by URL; nil answers every link with a page titled after its last path component.
    private let answers: [String: LinkPreviewOutcome]?
    /// The clock asks are stamped on.
    private let time: ManualTimeSource
    /// The URLs asked for, in order.
    private(set) var asked: [String] = []
    /// When each ask came, in order.
    private(set) var askedAt: [ContinuousClock.Instant] = []
    /// Failures still to answer per URL before the script answers, with the failure.
    private var failing: [String: (count: Int, outcome: LinkPreviewOutcome)] = [:]
    /// Whether answers wait for `release()`.
    var holding = false
    /// The asks waiting.
    private var waiting: [CheckedContinuation<Void, Never>] = []
    /// The test waiting for a number of asks, with that number.
    private var askWaiter: (count: Int, continuation: CheckedContinuation<Void, Never>)?

    /// A source answering from `answers`, stamping asks on `time`.
    init(answers: [String: LinkPreviewOutcome]?, time: ManualTimeSource) {
        self.answers = answers
        self.time = time
    }

    /// Answers the next `count` asks of `url` with `outcome` before the script answers.
    func fail(_ url: String, times count: Int, with outcome: LinkPreviewOutcome) {
        failing[url] = (count, outcome)
    }

    /// Answers `permit`'s link, after `release()` while holding.
    func preview(_ permit: PreviewPermit) async -> LinkPreviewOutcome {
        asked.append(permit.url.text)
        askedAt.append(time.timeSource.continuousNow)
        if let askWaiter, asked.count >= askWaiter.count {
            self.askWaiter = nil
            askWaiter.continuation.resume()
        }
        if holding {
            await withCheckedContinuation { waiting.append($0) }
        }
        if let failure = failing[permit.url.text], failure.count > 0 {
            failing[permit.url.text] = (failure.count - 1, failure.outcome)
            return failure.outcome
        }
        if let answers {
            return answers[permit.url.text] ?? .unavailable(.empty)
        }
        let name = permit.url.text.split(separator: "/").last.map(String.init) ?? ""
        let body = Data(#"{"og:title":"Page \#(name)","og:site_name":"Example","og:description":"A page about \#(name)."}"#.utf8)
        return LinkPreview(url: permit.url, body: body).map(LinkPreviewOutcome.preview) ?? .unavailable(.empty)
    }

    /// Returns once at least `count` links were asked for.
    func untilAsked(_ count: Int) async {
        guard asked.count < count else {
            return
        }
        await withCheckedContinuation { askWaiter = (count, $0) }
    }

    /// The image every page's `og:image` decodes to; none unless a test gives one.
    var picture: CGImage?

    /// The test's picture, or none.
    func image(of image: PreviewImage) async -> CGImage? {
        picture
    }

    /// Lets every held answer go.
    func release() {
        holding = false
        let held = waiting
        waiting.removeAll()
        held.forEach { $0.resume() }
    }
}

extension TimelineViewController {
    /// The rows the previews were asked for (tests).
    var previewsAsked: Int {
        environment.previews?.statistics.asks ?? 0
    }
}
