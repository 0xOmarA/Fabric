import AppKit
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricSync
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

/// How long a person waits for the pictures on screen when a conversation of forty pictures opens on a slow connection
/// (the owner's report of 2026-11-16: pictures came late, a minute into the process, while older pages were placed
/// above): Alice's app as it ships opens a conversation in which Bob sent forty pictures, every thumbnail answered through
/// the app's listener at 60 kB a second (a slow connection; each picture's thumbnail about 60 kB), and the test reads the
/// virtual time from the open until every picture on screen is drawn, and how many thumbnails were asked for before that.
/// It prints one `VISIBLE FIRST` line with the numbers; the comparison before and after is in the hand-in.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct VisiblePicturesFirstCapabilityTests {
    /// Every picture on screen is drawn after the conversation opens; the time it took and the requests before it are
    /// printed.
    @Test func everyPictureOnScreenIsDrawnAfterOpeningAConversationOfFortyPictures() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob", extensions: CapabilityServer.mediaExtensions)
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Forty pictures", members: [alice])
            var sent: [EventId] = []
            for index in 0..<40 {
                let picture = PictureLimitCapabilityTests.noisePNG(width: 150, height: 100 + index % 3)
                let file = try MediaCapabilityTests.write(picture, named: "p\(index).png")
                let url = try await bob.uploadMedia(at: file, contentType: "image/png")
                sent.append(
                    try await bob.sendMedia(
                        CapabilityMediaMessage(
                            messageType: "m.image", name: "p\(index).png", url: url, mimeType: "image/png", size: Int64(picture.count),
                            width: 150, height: Int64(100 + index % 3)),
                        to: room))
            }
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            _ = try await app.listener.addRule(ProxyMatch(method: .get, path: "/media/.*thumbnail/"), .throttle(bytesPerSecond: 60_000))
            let mark = try await app.listener.logMark()
            let start = app.time.continuous.now

            // Act
            try await app.open(room)
            try await app.settle("every picture on screen drawn") {
                let shown = Self.onScreen(in: app)
                return !shown.isEmpty && shown.allSatisfy { if case .picture = $0.tile { true } else { false } }
            }
            let waited = app.time.continuous.now.offset - start.offset

            // Assert
            let shown = Self.onScreen(in: app)
            let thumbnails = try await app.listener.log(since: mark).filter { $0.method == "GET" && $0.path.contains("thumbnail") }
            print("VISIBLE FIRST: \(shown.count) pictures on screen drawn \(waited) after the open; \(thumbnails.count) thumbnails asked by then")
            #expect(shown.count > 0)
            #expect(Set(shown.map(\.event)).isSubset(of: Set(sent)))
        }
    }

    /// The picture rows the timeline shows on screen now, with what their tiles show.
    static func onScreen(in app: CapabilityApp) -> [(event: EventId, tile: MediaTileShown)] {
        guard let timeline = try? app.window.timeline else {
            return []
        }
        let visible = timeline.scrollView.contentView.documentVisibleRect
        var rows: [(event: EventId, tile: MediaTileShown)] = []
        for (index, item) in timeline.displayed.enumerated() {
            guard case .media = item.content, case .item(.event(let event)) = item.id, timeline.table.rect(ofRow: index).intersects(visible),
                let row = timeline.table.rowView(atRow: index, makeIfNecessary: true) as? TimelineRowView
            else {
                continue
            }
            rows.append((event, row.mediaBox.shown))
        }
        return rows
    }
}
