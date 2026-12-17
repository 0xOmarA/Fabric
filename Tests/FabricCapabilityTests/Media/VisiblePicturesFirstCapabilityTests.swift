import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Testing

/// The real transcript and media lane over tuwunel, on a paced connection.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct VisiblePicturesFirstCapabilityTests {
    /// An open room draws every visible picture, and scrolling back brings every one of its forty pictures into view.
    /// The launch opens no conversation, so no picture is asked for before the test opens the room.
    @Test func everyPictureOnScreenIsDrawnAfterOpeningAConversationOfFortyPictures() async throws {
        try await CapabilityScenario.run { scenario in
            let sender = try await scenario.server.counterpart(prefix: "picture-sender", extensions: CapabilityServer.mediaExtensions)
            let reader = try await scenario.server.registerUser(prefix: "picture-reader")
            let room = try await sender.createRoom(named: "Forty pictures", members: [reader])
            let sent = try await Self.sendPictures(using: sender, in: room)
            let lobby = try await sender.createRoom(named: "Lobby", members: [reader])
            _ = try await sender.sendText("Welcome", to: lobby)
            let app = try await scenario.launchApp()
            let session = try await app.signIn(reader)
            try await app.settle("the picture room in the list") { session.listModel.content.items.contains { $0.id == room } }
            let timeline = try app.window.timeline
            let mark = try await app.listener.logMark()
            let before = try await app.listener.pending()
            let rule = try await app.listener.addRule(ProxyMatch(method: .get, path: "/media/.*thumbnail/"), .throttle(bytesPerSecond: 60_000))
            let start = app.time.continuous.now

            await app.act { session.open(room, origin: .keyboard) }
            var drive = PictureDrive(app: app, timeline: timeline, mark: mark, sent: sent, cache: app.system.paths.account(session.surface.key).mediaCache)
            try await drive.drawViewport()
            print("FORTY pictures initial viewport after \(app.time.continuous.now.offset - start.offset): \(drive.counts)")

            for _ in 0..<sent.count {
                guard let index = timeline.displayed.lastIndex(where: { item in
                    guard case .item(.event(let event)) = item.id else { return false }
                    return sent[event] != nil && !drive.seen.contains(event)
                }) else {
                    break
                }
                await app.act { timeline.table.scrollRowToVisible(index) }
                try await drive.drawViewport()
            }
            try await drive.flushAnswers()
            try await app.listener.removeRule(rule)

            let after = drive.counts
            print("FORTY pictures complete: \(after); starting listener open=\(before.inFlight)")
            let sentEvents = Set(sent.keys)
            guard drive.seen == sentEvents, after.requested == sent.count, after.answered == sent.count, after.successful == sent.count else {
                throw CapabilityFailure.rested("all forty pictures requested, answered and drawn", report: after.description)
            }
        }
    }

    /// Each picture has its own server resource, so a cache hit for another row cannot satisfy this test.
    private static func sendPictures(using sender: CapabilityCounterpart, in room: RoomId) async throws -> [EventId: String] {
        var sent: [EventId: String] = [:]
        for index in 0..<40 {
            let height = 100 + index % 3
            let picture = PictureLimitCapabilityTests.noisePNG(width: 150, height: height)
            let file = try MediaCapabilityTests.write(picture, named: "p\(index).png")
            let uri = try await sender.uploadMedia(at: file, contentType: "image/png")
            let event = try await sender.sendMedia(
                CapabilityMediaMessage(
                    messageType: "m.image", name: "p\(index).png", url: uri, mimeType: "image/png",
                    size: Int64(picture.count), width: 150, height: Int64(height)), to: room)
            sent[event] = uri.split(separator: "/").last.map(String.init) ?? uri
        }
        return sent
    }
}

/// Drives the two clocks explicitly while the proxy throttles a body. The proxy keeps the response open for one
/// interval after writing its last Content-Length byte. URLSession can finish in that interval, so Timeline's
/// exchange-count equality would wait for a clock step the test cannot reach.
@MainActor
private struct PictureDrive {
    let app: CapabilityApp
    let timeline: TimelineViewController
    let mark: Int
    /// Each seeded picture's media name, by its event.
    let sent: [EventId: String]
    let media: Set<String>
    private(set) var seen: Set<EventId> = []
    private(set) var counts = PictureCounts()
    private var reportedMismatch = false

    /// The clock steps one wait may take: 6 s of 100 ms throttle intervals.
    static let turns = 60
    /// The most rounds one wait reads both sides again while an answer is in transit: an answer in a socket arrives
    /// without any clock moving, so this bounds a fault (an exchange the listener never had), not a slow Mac.
    static let transitRounds = 10_000

    private let cache: URL
    private let cachedAtStart: Int

    init(app: CapabilityApp, timeline: TimelineViewController, mark: Int, sent: [EventId: String], cache: URL) {
        self.cache = cache
        cachedAtStart = Self.downloaded(in: cache)
        self.app = app
        self.timeline = timeline
        self.mark = mark
        self.sent = sent
        media = Set(sent.values)
    }

    /// Count completed files in this account’s isolated cache. Partials are dotfiles and imports are in tmp/.
    private static func downloaded(in cache: URL) -> Int {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: cache.path(percentEncoded: false))) ?? []
        return names.count { $0.utf8.count == 64 && $0.allSatisfy(\.isHexDigit) }
    }

    /// Each visible picture row not drawn: its event, whether its thumbnail was asked for at the listener, the tile the
    /// timeline's media interest holds for it and the interest's counts, for a wait's failure.
    private func undrawnVisibleRows(asked entries: [ProxyLogEntry]) -> String {
        let viewport = timeline.scrollView.contentView.documentVisibleRect
        var rows: [String] = []
        for (index, item) in timeline.displayed.enumerated() {
            guard case .media = item.content, case .item(.event(let event)) = item.id, timeline.table.rect(ofRow: index).intersects(viewport),
                !seen.contains(event)
            else {
                continue
            }
            let name = sent[event] ?? "not seeded"
            let asked = entries.contains { $0.path.hasSuffix("/\(name)") }
            let tile = timeline.environment.media.map { "\($0.tile(for: item.id))" } ?? "no media interest"
            rows.append("\(event.rawValue.suffix(8)): asked \(asked), tile \(tile)")
        }
        let interest = timeline.environment.media.map { "\($0.statistics)" } ?? "none"
        return "undrawn visible rows: [\(rows.joined(separator: "; "))], interest \(interest)"
    }

    /// Reads what the current viewport actually drew, without counting its blurred placeholders.
    private func visiblePictures() -> (rows: Int, drawn: Set<EventId>) {
        let viewport = timeline.scrollView.contentView.documentVisibleRect
        var rows = 0
        var drawn: Set<EventId> = []
        for (index, item) in timeline.displayed.enumerated() {
            guard case .media = item.content, case .item(.event(let event)) = item.id, timeline.table.rect(ofRow: index).intersects(viewport) else {
                continue
            }
            rows += 1
            if let row = timeline.table.rowView(atRow: index, makeIfNecessary: true) as? TimelineRowView, row.mediaBox.showsImage {
                drawn.insert(event)
            }
        }
        return (rows, drawn)
    }

    /// Waits for every picture in the viewport. Each turn has one explicit 100 ms throttle interval at most.
    mutating func drawViewport() async throws {
        try await drive(until: .viewport)
    }

    /// Lets the proxy finish the trailing interval so its counts are final at teardown.
    mutating func flushAnswers() async throws {
        try await drive(until: .answers)
    }

    /// Steps past proxy sleeps and then lets the app process its frames. A missing draw reports the last counts.
    ///
    /// A turn moves the clocks only once the app has taken in every picture the listener finished: while the media cache
    /// holds fewer new entries than the listener has answered thumbnails with 200, an answer is on its way to the app (in
    /// a socket, or being read and stored), and the turn reads both sides again without moving a clock. Moving on instead
    /// let a busy Mac spend the turns while answers were still arriving, and the download gate kept the visible rows
    /// waiting behind them (a whole check failed so twice on 22 and 23 November). The app's exchange count cannot tell
    /// this: it counts a download the gate holds back before it reaches the listener. The other way round is no wait: the
    /// listener keeps a throttled answer open one interval after its last byte, and the app may have stored it already.
    private mutating func drive(until goal: PictureGoal) async throws {
        var turns = 0
        var transits = 0
        var lastStores = (stored: 0, answered: 0)
        while turns < Self.turns {
            let parked = try await app.listener.awaitParked(.everyOpenRequest)
            let host = try await app.host.settle()
            let current = try await app.listener.pending()
            let entries = try await app.listener.log(since: mark).filter { entry in
                guard entry.method == "GET", let name = entry.path.split(separator: "/").last else { return false }
                return media.contains(String(name))
            }
            let visible = visiblePictures()
            seen.formUnion(visible.drawn)
            counts = PictureCounts(entries: entries, drawn: seen.count, visible: visible.rows, visibleDrawn: visible.drawn.count)
            let connected = current.inFlight - current.abandoned
            let stored = Self.downloaded(in: cache) - cachedAtStart
            lastStores = (stored, counts.successful)
            if !reportedMismatch, parked == current, host.exchangesInFlight < connected,
                counts.requested > counts.answered, !current.waitingMilliseconds.isEmpty
            {
                reportedMismatch = true
                print("FORTY pictures old settle would stall: \(counts); app exchanges=\(host.exchangesInFlight), proxy connected=\(connected), proxy sleeps ms=\(current.waitingMilliseconds)")
            }
            switch goal {
            case .viewport where visible.rows > 0 && visible.drawn.count == visible.rows:
                return
            case .answers where counts.answered == counts.requested:
                return
            case .viewport, .answers:
                break
            }
            if stored < counts.successful {
                transits += 1
                guard transits <= Self.transitRounds else {
                    break
                }
                continue
            }
            let step = Duration.milliseconds(100)
            try await app.listener.advanceClock(by: step)
            await app.time.advance(by: step)
            turns += 1
        }
        let entries = try await app.listener.log(since: mark).filter { $0.method == "GET" }
        let exchanges = "pictures stored \(lastStores.stored) of \(lastStores.answered) answered, turns \(turns), "
            + "rounds an answer was in transit \(transits)"
        let found = "\(counts); \(undrawnVisibleRows(asked: entries)); \(exchanges)"
        throw CapabilityFailure.rested("forty picture \(goal)", report: "\(found); \(app.time.report)")
    }
}

/// The wait's success condition.
private enum PictureGoal {
    case viewport
    case answers
}

/// The app's draws and the actual HTTP requests and responses for the forty seeded resources.
private struct PictureCounts: CustomStringConvertible {
    var requested = 0
    var answered = 0
    var successful = 0
    var drawn = 0
    var visible = 0
    var visibleDrawn = 0
    var openBytes = 0

    init() {}

    init(entries: [ProxyLogEntry], drawn: Int, visible: Int, visibleDrawn: Int) {
        requested = entries.count
        let finished = entries.filter { $0.progress == .finished }
        answered = finished.count
        successful = finished.filter { $0.status == 200 }.count
        openBytes = entries.filter { $0.progress == .inFlight }.map(\.bytesOut).reduce(0, +)
        self.drawn = drawn
        self.visible = visible
        self.visibleDrawn = visibleDrawn
    }

    var description: String {
        "requested=\(requested) answered=\(answered) HTTP200=\(successful) drawn=\(drawn) visible=\(visibleDrawn)/\(visible) bytes on open requests=\(openBytes)"
    }
}
