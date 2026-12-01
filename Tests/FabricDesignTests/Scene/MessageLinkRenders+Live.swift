import AppKit
import FabricAPI
import FabricAppRole
import FabricComponents
import FabricCore
import FabricJSON
import FabricPresentation
import FabricMedia
import FabricSync
import FabricTestHarness
import Foundation
import Testing

@testable import FabricUI

extension MessageLinkRenders {
    /// The real conversation keeps a resolved card while a retry waits, then clears the height on edit or denial.
    @Test func holdingAndRevokingALinkPreviewRendersFromTheRunningTranscript() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "live-link-previews")
        let run = try await DesignScene.run(seeding: [.row(.glassExperiments)]) { scene, corpus in
            let room = try corpus.room(.glassExperiments)
            let window = try #require(scene.composition.window)
            let timeline = window.timeline
            let host = try #require(scene.window)
            await scene.operate("scene.linkPreviewWindow") {
                host.setFrame(CGRect(origin: host.frame.origin, size: CGSize(width: 1440, height: 900)), display: false)
                timeline.scrollView.scrollerStyle = .overlay
                host.layoutIfNeeded()
            }
            await scene.show(room, at: .liveEnd, in: corpus.session)
            let source = try RenderLinkSource()
            defer { source.release() }
            window.linkPreviewSource.use(source, for: corpus.session.surface.key)
            let post = try await corpus.peerSends("Read \(source.first.text) and \(source.second.text)", from: .ben, in: room)
            let anchor = try await corpus.peerSends("Reading anchor below the link preview", from: .priya, in: room)
            try await scene.settle("the initial link preview and the reading anchor") {
                Self.cards(for: post, in: timeline).count == 1 && Self.isVisible(anchor, in: timeline)
            }
            await scene.advance(by: .seconds(2))
            try await scene.settle("the second preview request is held") { source.isHeld }

            // Act
            var outputs = try await Self.captureLinkState("link-preview-retry-held", in: scene, anchor: anchor, timeline: timeline, into: folder)
            source.release()
            try await scene.settle("the second preview finished") { Self.cards(for: post, in: timeline).count == 2 }
            outputs += try await Self.captureLinkState("link-preview-retry-ready", in: scene, anchor: anchor, timeline: timeline, into: folder)

            let replacement: JSONValue = [
                "msgtype": "m.text", "body": "* Replaced with a message without links.",
                "m.new_content": ["msgtype": "m.text", "body": "Replaced with a message without links."],
                "m.relates_to": ["rel_type": "m.replace", "event_id": .string(post.rawValue)],
            ]
            _ = try await corpus.peerSends(replacement, type: "m.room.message", from: .ben, in: room)
            try await scene.settle("the edited row has no active preview") {
                guard let index = TimelineItem.index(ofRow: .item(.event(post)), in: timeline.displayed),
                      case .message(let message) = timeline.displayed[index].content
                else { return false }
                return message.header.edit != .unedited && Self.cards(for: post, in: timeline).isEmpty
            }
            outputs += try await Self.captureLinkState("link-preview-edited-away", in: scene, anchor: anchor, timeline: timeline, into: folder)

            let denied = try await corpus.peerSends("See \(source.first.text)", from: .ben, in: room)
            try await scene.settle("a later message has a ready card") { Self.cards(for: denied, in: timeline).count == 1 }
            try await corpus.putState(
                as: .maya, in: room, type: "org.matrix.room.preview_urls", content: ["disable": true])
            try await scene.settle("the room now denies link previews") {
                timeline.rowContext.room.previewSetting == .turnedOff && Self.cards(for: denied, in: timeline).isEmpty
            }
            outputs += try await Self.captureLinkState("link-preview-policy-denied", in: scene, anchor: anchor, timeline: timeline, into: folder)
            return outputs
        }

        // Assert
        #expect(run.value.count == 8)
        #expect(run.value.allSatisfy { FileManager.default.fileExists(atPath: $0.png.path) })
        for (held, ready) in zip(run.value.prefix(2), run.value.dropFirst(2).prefix(2)) {
            #expect(held.pixels != ready.pixels)
            #expect(!RenderedText.contains("The updated schedule", in: RenderedText.texts(in: held.sidecar)))
            #expect(RenderedText.contains("The updated schedule", in: RenderedText.texts(in: ready.sidecar)))
        }
    }

    /// Renders a real transcript state in both appearances with the same visible reader's row below it.
    private static func captureLinkState(
        _ state: String, in scene: DesignScene, anchor: EventId, timeline: TimelineViewController, into folder: RenderRunFolder
    ) async throws -> [RenderOutput] {
        var outputs: [RenderOutput] = []
        for appearance in RenderSet.a.appearances {
            let key = try RenderKey(surface: "s8", state: state, appearance: appearance)
            outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
            #expect(isVisible(anchor, in: timeline))
        }
        return outputs
    }

    /// The cards currently committed to this transcript.
    private static func cards(for event: EventId, in timeline: TimelineViewController) -> [LinkPreviewCard] {
        timeline.environment.previews?.cards(for: .item(.event(event))) ?? []
    }

    /// Whether the reader's marker row intersects the real clip view.
    private static func isVisible(_ event: EventId, in timeline: TimelineViewController) -> Bool {
        guard let index = TimelineItem.index(ofRow: .item(.event(event)), in: timeline.displayed) else { return false }
        return timeline.scrollView.contentView.documentVisibleRect.intersects(timeline.table.rect(ofRow: index))
    }
}

/// Two generated links held and answered with the same timeline's preview policy and clock.
@MainActor
private final class RenderLinkSource: LinkPreviewSource {
    /// The link which resolves immediately.
    let first = try! PreviewURL("https://example.com/kept-gallery")
    /// The link which returns a transient failure and then waits for the test's answer.
    let second = try! PreviewURL("https://example.com/retry-gallery")
    /// The first card descriptor.
    private let heldCard: LinkPreview
    /// The second card descriptor.
    private let retryCard: LinkPreview
    /// The number of reads of the second card.
    private var attempts = 0
    /// All retries started while the test holds the response, including across appearance changes.
    private var waiting: [TrackedResumer<LinkPreviewOutcome, Never>] = []
    /// New requests can complete once the test releases the response.
    private var released = false

    /// Generated pages with no network or media demand.
    init() throws {
        heldCard = try #require(LinkPreview(url: first, body: Data(#"{"og:title":"The posted plan","og:site_name":"Example"}"#.utf8)))
        retryCard = try #require(LinkPreview(url: second, body: Data(#"{"og:title":"The updated schedule","og:site_name":"Example"}"#.utf8)))
    }

    /// A screenshot can be taken while this request is parked.
    var isHeld: Bool { !waiting.isEmpty }

    /// Resolves the first link, while the second uses a real timeline retry before it returns its card.
    func preview(_ permit: PreviewPermit) async -> LinkPreviewOutcome {
        switch permit.url {
        case first: return .preview(heldCard)
        case second:
            attempts += 1
            if attempts == 1 { return .unavailable(.network(.serverUnavailable(status: 502))) }
            if released { return .preview(retryCard) }
            return await ExternalWait.wait(on: DesignWire.parkedExchange) { (answer: TrackedResumer<LinkPreviewOutcome, Never>) in
                waiting.append(answer)
            }
        default: return .unavailable(.empty)
        }
    }

    /// These two generated pages have no image attachments.
    func image(of image: PreviewImage) async -> CGImage? { nil }

    /// Resolves the parked retry.
    func release() {
        released = true
        let answers = waiting
        waiting.removeAll()
        for answer in answers {
            _ = answer.resume(returning: .preview(retryCard))
        }
    }
}
