import AppKit
import FabricCore
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import FabricVoIP
import Foundation
import Testing

/// Fabric's call surfaces beside the Slack captures they replay (the owner's bar: "identical with the exception of the
/// liquid glass and the modern look"): the call window beside Slack's large huddle window (`huddles/013`), the audio window
/// beside the mini huddle window (`huddles/037`), and the ring mirror beside the incoming huddle invitation
/// (`huddles/049`). Each Fabric render takes the capture's aspect, and each is written with a side-by-side PNG beside it,
/// the capture on the left and Fabric on the right at the same height, when the capture is on this Mac (the captures live
/// outside git, DESIGN.md 5.6). Slack's huddle features Fabric does not have (AI notes, themes, raised hands, reactions,
/// add people, the thread) are not drawn (3.25).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct CallReplicaRenders {
    /// The video window in Slack's large huddle window's aspect (1558 x 897 pixels at 1.5 pixels a point), dark in both
    /// appearances: the picture sits between a title band and a control band in Slack's huddle aubergine.
    @Test func callWindowBesideSlacksHuddleWindow() throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "calls-replica")
        let video = CallMediaFacts(negotiated: CallWindowRenders.offered, cameraTrack: true, remoteCamera: true)
        let shown = CallWindowRenders.Shown(name: "replica-huddle-window", facts: CallWindowRenders.facts(.connected(.good), streams: video))
        let window = try #require(CallWindowRenders.window(for: shown).window)
        window.setContentSize(NSSize(width: 1039, height: 598))
        window.contentView?.layoutSubtreeIfNeeded()

        // Act
        let output = try Self.render(window, state: shown.name, appearance: .light, into: folder)
        let pair = try CallReplica.sideBySide(output, reference: "huddles/013-huddle-window-large-two-video-tiles-toolbar-light.png")
        let scale = output.pixels.scale
        let bands = [8 * scale, output.pixels.height - 8 * scale].map { output.pixels.colour(x: 120 * scale, y: $0) }

        // Assert
        #expect(output.sidecar.views.contains { $0.region == .callControls })
        for band in bands {
            #expect(band.map { $0.red > 2 * $0.green && $0.blue > 2 * $0.green } == true, "a band reads \(String(describing: band)), not Slack's aubergine")
        }
        _ = pair
    }

    /// The audio window beside Slack's mini huddle window (`huddles/037`).
    @Test func audioWindowBesideSlacksMiniWindow() throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "calls-replica")
        let facts = CallWindowRenders.facts(.connected(.good), media: .voice, streams: CallMediaFacts(negotiated: CallWindowRenders.offered))
        let shown = CallWindowRenders.Shown(name: "replica-mini-window", facts: facts)
        let window = try #require(CallWindowRenders.window(for: shown).window)

        // Act
        let output = try Self.render(window, state: shown.name, appearance: .light, into: folder)
        _ = try CallReplica.sideBySide(output, reference: "huddles/037-mini-window-two-tiles-2024-light.png")

        // Assert
        #expect(output.sidecar.views.contains { $0.region == .callAudioControls })
    }

    /// The ring mirror at the list pane's foot beside Slack's incoming huddle invitation (`huddles/049`, dark).
    @Test func ringMirrorBesideSlacksInvitation() throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "calls-replica")
        let window = RingMirrorBackdrop.window(showing: RingMirrorContent(CallWindowRenders.facts(.incoming, streams: .none)))

        // Act
        let output = try Self.render(window, state: "replica-invitation", appearance: .dark, into: folder)
        _ = try CallReplica.sideBySide(output, reference: "huddles/049-invitation-incoming-huddle-invite-card-dark.png")

        // Assert
        #expect(output.sidecar.views.contains { $0.region == .ringMirror })
    }

    /// Renders `window` as `state` in `appearance` into `folder`.
    private static func render(_ window: NSWindow, state: String, appearance: FabricTestHarness.DesignAppearance, into folder: RenderRunFolder) throws -> RenderOutput {
        let size = DesignSize(width: Int(window.frame.width), height: Int(window.frame.height))
        let key = try RenderKey(surface: "replica", state: state, appearance: appearance, size: size)
        return try WindowRenderer.render(window, RenderRequest(key: key), into: folder)
    }
}

/// The side-by-side PNGs of the call replicas.
enum CallReplica {
    /// Writes the side-by-side of `output` and the capture at `reference` (relative to the Slack references) next to the
    /// render; the PNG's URL, or nil when the capture is not on this Mac.
    @discardableResult
    static func sideBySide(_ output: RenderOutput, reference: String) throws -> URL? {
        let capture = DesignPaths.mainCheckout(of: DesignRepository.root).appending(path: ".build/design-refs/slack/\(reference)")
        guard FileManager.default.fileExists(atPath: capture.path(percentEncoded: false)) else {
            return nil
        }
        let name = "\(output.sidecar.render.state).\(output.sidecar.render.appearance.rawValue).side-by-side.png"
        let pair = output.png.deletingLastPathComponent().appending(path: name)
        try SideBySide.write(reference: capture, render: output.png, to: pair)
        return pair
    }
}
