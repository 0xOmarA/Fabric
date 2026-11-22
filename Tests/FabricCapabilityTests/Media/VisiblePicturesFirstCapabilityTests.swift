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
    /// The sender's newer Lobby is the conversation the first Home visit opens, so no picture is asked for before the
    /// test opens the room.
    @Test func everyPictureOnScreenIsDrawnAfterOpeningAConversationOfFortyPictures() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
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
            let media = Set(sent.values)
            let before = try await app.listener.pending()
            let rule = try await app.listener.addRule(ProxyMatch(method: .get, path: "/media/.*thumbnail/"), .throttle(bytesPerSecond: 60_000))
            let start = app.time.continuous.now

            // Act
            await app.act { session.open(room, origin: .keyboard) }
            var drive = PictureDrive(app: app, timeline: timeline, mark: mark, media: media)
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

            // Assert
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
    let media: Set<String>
    private(set) var seen: Set<EventId> = []
    private(set) var counts = PictureCounts()
    private var reportedMismatch = false

    init(app: CapabilityApp, timeline: TimelineViewController, mark: Int, media: Set<String>) {
        self.app = app
        self.timeline = timeline
        self.mark = mark
        self.media = media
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
    private mutating func drive(until goal: PictureGoal) async throws {
        for _ in 0..<60 {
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
            let step = Duration.milliseconds(100)
            try await app.listener.advanceClock(by: step)
            await app.time.advance(by: step)
        }
        throw CapabilityFailure.rested("forty picture \(goal)", report: "\(counts); \(app.time.report)")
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
