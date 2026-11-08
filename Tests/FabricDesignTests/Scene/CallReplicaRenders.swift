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
    /// The large window at Slack's large huddle window's own size: `huddles/013` is a 1x capture (its traffic lights are
    /// 12 px across), so the window is 1558 x 897 pt. Its title band is 36 pt and its control band 60 pt, the bands'
    /// gradients run as Slack's (the control band dark at its leading end, the title band light), the controls are 47 pt
    /// rounded squares 4 pt above the window's foot (Slack's y 846 to 892 of 897), and the two tiles are equal squares
    /// side by side.
    @Test func callWindowBesideSlacksHuddleWindow() throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "calls-replica")
        let video = CallMediaFacts(negotiated: CallWindowRenders.offered, cameraTrack: true, remoteCamera: true)
        let shown = CallWindowRenders.Shown(name: "replica-huddle-window", facts: CallWindowRenders.facts(.connected(.good), streams: video))
        let controller = CallWindowRenders.window(for: shown)
        let window = try #require(controller.window)
        window.setContentSize(NSSize(width: 1558, height: 897))
        window.contentView?.layoutSubtreeIfNeeded()

        // Act
        let output = try Self.render(window, state: shown.name, appearance: .light, into: folder)
        _ = try CallReplica.sideBySide(output, reference: "huddles/013-huddle-window-large-two-video-tiles-toolbar-light.png")
        let bands = controller.callViewController.drawnBands
        let row = controller.callViewController.drawnRow
        let tiles = controller.callViewController.shownParticipants.compactMap { controller.callViewController.tile($0)?.frame }
        let scale = output.pixels.scale
        let controlEnds = [8, 1550].map { output.pixels.colour(x: $0 * scale, y: output.pixels.height - 4 * scale) }

        // Assert
        #expect(output.sidecar.views.contains { $0.region == .callControls })
        #expect(bands.title.height == 36 && bands.controls.height == 60)
        #expect(row.dropLast().allSatisfy { $0.frame.height == 47 && $0.frame.minY == 4 })
        #expect(tiles.count == 2 && tiles.allSatisfy { $0.width == $0.height && $0.width == tiles.first?.width })
        #expect((controlEnds.first??.red ?? 1) < (controlEnds.last??.red ?? 0), "the control band runs dark to light: \(String(describing: controlEnds))")
    }

    /// The small window beside Slack's mini huddle window (`huddles/037`, a 2x capture of a 388 x 270 pt window), in
    /// 037's own state: the call still rings for the peer, whose tile is veiled under Slack's invited badge
    /// (`replica-mini-window`). The row of a voice call waits for the answer's facts (3.25.5), so the connected window is
    /// rendered beside the same capture too, for its full row (`replica-mini-window-connected`).
    @Test func audioWindowBesideSlacksMiniWindow() throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "calls-replica")
        let ringing = CallWindowRenders.Shown(name: "replica-mini-window", facts: CallWindowRenders.facts(.calling, media: .voice, streams: .none))
        let connected = CallWindowRenders.Shown(
            name: "replica-mini-window-connected",
            facts: CallWindowRenders.facts(.connected(.good), media: .voice, streams: CallMediaFacts(negotiated: CallWindowRenders.offered)))
        let ringingController = CallWindowRenders.window(for: ringing)
        let ringingWindow = try #require(ringingController.window)
        let connectedWindow = try #require(CallWindowRenders.window(for: connected).window)

        // Act
        var outputs: [RenderOutput] = []
        for (shown, window) in [(ringing, ringingWindow), (connected, connectedWindow)] {
            let output = try Self.render(window, state: shown.name, appearance: .light, into: folder)
            _ = try CallReplica.sideBySide(output, reference: "huddles/037-mini-window-two-tiles-2024-light.png")
            outputs.append(output)
        }
        let invited = ringingController.callViewController.tile(.peer)

        // Assert
        #expect(outputs.allSatisfy { output in output.sidecar.views.contains { $0.region == .callAudioControls } })
        #expect([ringingWindow, connectedWindow].allSatisfy { $0.contentView?.frame.size == CGSize(width: 388, height: 270) })
        #expect(invited.map { !$0.badge.isHidden && !$0.invitedDim.isHidden } == true)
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
