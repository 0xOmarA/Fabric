import AppKit
import FabricComponents
import FabricCore
import FabricProtocol
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import FabricVoIP
import Foundation
import Testing

/// The call windows and the ring mirror of [S25] (DESIGN.md 3.25.4 to 3.25.12) rendered in light and dark system
/// appearance, with still pictures in place of video. Each window is the production `CallWindowController` over
/// `CallFacts` that state the call; the window is dark in both appearances.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct CallWindowRenders {
    /// One state the renders show.
    struct Shown {
        /// The render's state name.
        let name: String
        /// The call.
        let facts: CallFacts
        /// Whether the video window's controls show.
        var controls = true
        /// Whether the ended window offers Call Back.
        var callBack = false
        /// The duration the status line reads.
        var connectedFor: Duration? = .seconds(724)
        /// An optional measured content size for an offscreen resize state.
        var contentSize: CGSize?
    }

    /// Every state of 3.25.12's list that the call window draws.
    static var states: [Shown] {
        let video = CallMediaFacts(negotiated: Self.offered, cameraTrack: true, remoteCamera: true)
        return [
            Shown(name: "video-calling", facts: facts(.calling, streams: CallMediaFacts(cameraTrack: true))),
            Shown(name: "shared-calling", facts: facts(.calling, streams: CallMediaFacts(placedBySharing: true, sharing: true))),
            Shown(name: "video-connected", facts: facts(.connected(.good), streams: video)),
            Shown(name: "video-controls-hidden", facts: facts(.connected(.good), streams: video), controls: false),
            Shown(name: "video-muted", facts: facts(.connected(.good), microphone: .muted, camera: .muted, streams: video)),
            Shown(name: "sharing-with-camera", facts: facts(.connected(.good), streams: with(video) { $0.sharing = true })),
            Shown(
                name: "sharing-with-camera-minimum", facts: facts(.connected(.good), streams: with(video) {
                    $0.sharing = true
                    $0.remoteScreen = true
                }), contentSize: CallWindowLayout.videoMinimum),
            Shown(
                name: "voice-sharing",
                facts: facts(.connected(.good), media: .voice, streams: CallMediaFacts(negotiated: Self.offered, sharing: true))),
            Shown(name: "held-here", facts: facts(.connected(.good), streams: with(video) { $0.hold = .local })),
            Shown(name: "held-by-peer", facts: facts(.connected(.good), streams: with(video) { $0.hold = .remote })),
            Shown(
                name: "held-camera-off",
                facts: facts(.connected(.good), streams: with(video) {
                    $0.hold = .local
                    $0.remoteCamera = false
                })),
            Shown(name: "remote-camera-off", facts: facts(.connected(.good), streams: with(video) { $0.remoteCamera = false })),
            Shown(name: "remote-share", facts: facts(.connected(.good), streams: with(video) { $0.remoteScreen = true })),
            Shown(name: "audio-calling", facts: facts(.calling, media: .voice, streams: .none)),
            Shown(name: "audio-connected", facts: facts(.connected(.good), media: .voice, streams: CallMediaFacts(negotiated: Self.offered))),
            Shown(
                name: "audio-held", facts: facts(.connected(.good), media: .voice, streams: CallMediaFacts(hold: .remote, negotiated: Self.offered))),
            Shown(name: "ended-call-back", facts: facts(.ended(.remoteHangup(.leftRoom)), media: .voice, streams: .none), callBack: true),
            Shown(name: "ended", facts: facts(.ended(.remoteHangup(.leftRoom)), media: .voice, streams: .none)),
            Shown(
                name: "audio-reconnecting", facts: facts(.reconnecting(.poor), media: .voice, streams: CallMediaFacts(negotiated: Self.offered))),
            Shown(name: "ended-connection-failed", facts: facts(.ended(.remoteHangup(.hangup(.iceTimeout))), media: .voice, streams: .none)),
            Shown(name: "ended-peer-media-failed", facts: facts(.ended(.remoteHangup(.hangup(.userMediaFailed))), media: .voice, streams: .none)),
            Shown(name: "ended-server-refused", facts: facts(.ended(.signallingRefused), media: .voice, streams: .none)),
            Shown(name: "ended-slept-through", facts: facts(.ended(.asleep), media: .voice, streams: .none)),
            Shown(name: "ended-identity-changed", facts: facts(.ended(.identityUnconfirmed), media: .voice, streams: .none)),
        ]
    }

    /// Every negotiated control offered and enabled.
    static let offered = NegotiatedControls(hold: .enabled, camera: .enabled, sharing: .enabled)

    /// Each call window state renders in light and dark: the window is dark in both (the stage reads near-black at its
    /// centre in the light render too), the video window's controls sit in `call-controls`, the audio window's in
    /// `call-audio-controls` and the ended window's in `call-ended-actions`, and the critic packet lists every render.
    @Test func callWindowRendersEachStateInLightAndDark() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "calls")
        let references = ReferenceLibrary.open(ReferenceLibrary.defaultRoot(repository: DesignRepository.root, environment: ProcessInfo.processInfo.environment))
        var outputs: [RenderOutput] = []

        // Act
        for shown in Self.states {
            let controller = Self.window(for: shown)
            let window = try #require(controller.window)
            if let contentSize = shown.contentSize {
                window.setContentSize(contentSize)
            }
            let size = window.frame.size
            for appearance in RenderSet.a.appearances {
                let key = try RenderKey(
                    surface: "s25", state: shown.name, appearance: appearance, size: DesignSize(width: Int(size.width), height: Int(size.height)))
                outputs.append(try WindowRenderer.render(window, RenderRequest(key: key), into: folder))
            }
        }
        let findings = try DesignAudits.write(outputs, surface: "s25-call-window", context: .other, into: folder)
        let packet = try CriticPacketBuilder.build(
            CriticPacketRequest(
                surface: "s25", subjects: ["s25"], specSections: ["DESIGN.md 3.25"], run: folder, references: references, repository: DesignRepository.root,
                findings: findings))

        // Assert
        #expect(outputs.count == Self.states.count * 2)
        for output in outputs {
            let regions = Set(output.sidecar.views.filter { $0.visibility == .shown }.compactMap(\.region))
            let state = output.sidecar.render.state
            let expected: DesignRegion = state.hasPrefix("ended") ? .callEndedActions : state.hasPrefix("audio") ? .callAudioControls : .callControls
            if state.contains("controls-hidden") {
                #expect(!regions.contains(.callControls), "\(output.sidecar.render) draws \(regions)")
            } else {
                #expect(regions.contains(expected), "\(output.sidecar.render) draws \(regions)")
            }
            let dark = ["calling", "camera-off", "audio", "ended"].contains { state.contains($0) }
            let corner = output.pixels.colour(x: 4 * output.pixels.scale, y: output.pixels.height / 2)
            #expect(!dark || corner.map { max($0.red, $0.green, $0.blue) < 0.3 } == true, "\(output.sidecar.render) is not dark at its leading edge: \(String(describing: corner))")
        }
        #expect(Set(packet.renders.map(\.png.lastPathComponent)).isSuperset(of: outputs.map(\.png.lastPathComponent)))
    }

    /// The ring mirror renders over a list pane's foot in light and dark for a video call, a call placed by sharing, a
    /// ring whose room refuses the answer (Decline alone) and with two accounts; it sits in `ring-mirror`.
    @Test func ringMirrorRendersAtTheListPaneFoot() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "calls")
        let ringing = Self.facts(.incoming, streams: .none)
        let mirrors: [(String, RingMirrorContent)] = [
            ("ring-video", RingMirrorContent(ringing)),
            ("ring-screen-sharing", RingMirrorContent(ringing, kind: .screenSharing)),
            ("ring-decline-alone", RingMirrorContent(ringing, answerable: false)),
            ("ring-two-accounts", RingMirrorContent(Self.facts(.incoming, media: .voice, streams: .none), account: UserText("Noor at Work"))),
        ]
        var outputs: [RenderOutput] = []

        // Act
        for (name, content) in mirrors {
            let window = RingMirrorBackdrop.window(showing: content)
            for appearance in RenderSet.a.appearances {
                let key = try RenderKey(surface: "s25", state: name, appearance: appearance, size: RingMirrorBackdrop.size)
                outputs.append(try WindowRenderer.render(window, RenderRequest(key: key), into: folder))
            }
        }
        _ = try DesignAudits.write(outputs, surface: "s25-ring-mirror", context: .other, into: folder)

        // Assert
        #expect(outputs.count == mirrors.count * 2)
        for output in outputs {
            #expect(output.sidecar.views.contains { $0.region == .ringMirror }, "\(output.sidecar.render)")
        }
    }

    /// Two production invitation panels share the first list-pane anchor and keep the lower invitation visible.
    @Test func simultaneousMirrorsRenderWithSeparateResponses() throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "simultaneous-rings")
        let size = DesignSize(width: 360, height: 320)
        let window = FixtureWindows.make(size: size)
        let backdrop = ListPaneSwatch(frame: CGRect(x: 0, y: 0, width: size.width, height: size.height))
        window.contentView = backdrop
        let facts = Self.facts(.incoming, streams: .none)
        let invitations = [
            RingMirrorContent(facts, account: UserText("Work")),
            RingMirrorContent(facts, account: UserText("Personal")),
        ]
        let anchor = CGPoint(x: 80, y: 8)

        // Act
        let frames = invitations.enumerated().map { index, content in
            let panel = RingMirrorPanel(content: content, name: UserText("Ava Chen"), face: .person("@ava:example.org")) { _ in }
            panel.place(.window(window, origin: anchor), slot: index, display: .held)
            let frame = CGRect(origin: window.convertPoint(fromScreen: panel.panel.frame.origin), size: panel.panel.frame.size)
            panel.panel.contentView = nil
            panel.row.appearance = NSAppearance(named: .darkAqua)
            panel.row.frame = frame
            backdrop.addSubview(panel.row)
            return frame
        }
        let outputs = try RenderSet.a.appearances.map { appearance in
            let key = try RenderKey(surface: "s25", state: "ring-simultaneous", appearance: appearance, size: size)
            return try WindowRenderer.render(window, RenderRequest(key: key), into: folder)
        }

        // Assert
        let primary = try #require(frames.first)
        let secondary = try #require(frames.last)
        #expect(primary.origin == CGPoint(x: backdrop.bounds.maxX - primary.width, y: anchor.y))
        #expect(secondary.minY - primary.maxY == 8)
        #expect(frames.allSatisfy(backdrop.bounds.contains))
        for output in outputs {
            #expect(output.sidecar.views.filter { $0.region == .ringMirror && $0.visibility == .shown }.count == 2)
        }
    }

    /// A refused camera change is rendered over the live video stage at entry, after its fade and after dismissal.
    @Test func aLiveFailureRevealsControlsAndPreservesTheCallIdentity() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "call-live-failure")
        let time = ManualTimeSource()
        let streams = CallMediaFacts(negotiated: Self.offered, cameraTrack: true, remoteCamera: true)
        let shown = Shown(name: "video-connecting", facts: Self.facts(.connected(.good), streams: streams), controls: false)
        let call = Self.window(for: shown, time: time.timeSource)
        let controller = call.callViewController
        let window = try #require(call.window)
        defer { window.close() }
        let text = "Camera access denied. Audio continues."
        let states: [(name: String, advance: Duration, showingFailure: Bool)] = [
            ("live-failure-entry", .zero, true),
            ("live-failure-resting", .milliseconds(150), true),
            ("live-failure-dismissed", .seconds(3), false),
        ]
        controller.loadViewIfNeeded()
        let identity = controller.nameCapsuleText
        var outputs: [RenderOutput] = []

        // Act
        controller.showFailure(text)
        for state in states {
            if state.advance > .zero {
                await time.advance(by: state.advance)
            }
            #expect((controller.statusText == text) == state.showingFailure)
            #expect(controller.nameCapsuleText == identity)
            if state.showingFailure {
                #expect(controller.titleShown && controller.controlsShown)
            }
            for appearance in RenderSet.a.appearances {
                let size = DesignSize(width: Int(window.frame.width), height: Int(window.frame.height))
                let key = try RenderKey(surface: "s25", state: state.name, appearance: appearance, size: size)
                outputs.append(try WindowRenderer.render(window, RenderRequest(key: key), into: folder))
            }
        }

        // Assert
        #expect(outputs.count == states.count * 2)
        #expect(outputs.prefix(4).allSatisfy { output in
            output.sidecar.views.contains { $0.region == .callControls && $0.visibility == .shown }
        })
    }

    /// Shows the actual miniature call controls beside each of the four surfaces they open.
    @Test func miniCallKeypadAndDeviceMenuAnchorsRenderTogether() throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "call-popovers")
        let facts = Self.facts(.connected(.good), media: .voice, streams: CallMediaFacts(negotiated: Self.offered, keypad: .available))
        let devices = CallDeviceMenu(listing: NoCameras(), choice: CallDeviceChoice())
        let call = CallViewController(
            content: CallWindowContent(facts), actions: InertCallActions(), surfaces: StillCallSurfaces(),
            deviceMenu: devices, menus: NoMenus(), labels: StillCallLabels())
        let stage = call.view
        let stageSize = CallWindowLayout.audioSize
        stage.appearance = NSAppearance(named: .darkAqua)
        stage.frame.size = stageSize
        stage.layoutSubtreeIfNeeded()
        let more = try #require(call.circle(for: .more))
        let microphone = try #require(call.circle(for: .microphone))
        let camera = try #require(call.circle(for: .camera))
        let micChevron = try #require(microphone.chevron)
        let cameraChevron = try #require(camera.chevron)
        let keypad = CallKeypadController { _ in }
        let keypadView = keypad.view
        keypadView.frame.size = keypadView.fittingSize
        let menuCases: [(name: String, circle: CallControlCircle, anchor: NSView, segment: CallSplitControl.Segment, menu: NSMenu)] = [
            ("more", more, more.button, .main, call.makeMoreMenu()),
            ("microphone", microphone, micChevron, .chevron, devices.makeMicrophoneMenu()),
            ("camera", camera, cameraChevron, .chevron, devices.makeMenu()),
        ]
        var outputs: [RenderOutput] = []

        // Act
        for example in menuCases {
            let picture = MenuPicture(menu: example.menu)
            picture.appearance = stage.appearance
            let inAnchor = stage.convert(stage.bounds, to: example.anchor)
            let origin = CallMenuPlacement.origin(anchor: example.anchor.bounds, stage: inAnchor, flipped: example.anchor.isFlipped)
            let menuTop = stage.convert(origin, from: example.anchor)
            let bottomSpace = picture.frame.height - menuTop.y
            let width = max(stageSize.width, menuTop.x + picture.frame.width)
            let size = DesignSize(width: Int(width.rounded(.up)), height: Int((stageSize.height + bottomSpace).rounded(.up)))
            let window = FixtureWindows.make(size: size, styleMask: [.borderless])
            defer { window.close() }
            let sheet = try #require(window.contentView)
            stage.frame.origin = CGPoint(x: 0, y: bottomSpace)
            sheet.addSubview(stage)
            picture.frame.origin = CGPoint(x: menuTop.x, y: 0)
            sheet.addSubview(picture)
            example.circle.setOpen(true, example.segment)
            for appearance in RenderSet.a.appearances {
                let key = try RenderKey(surface: "s25", state: "mini-\(example.name)-menu-anchor", appearance: appearance, size: size)
                outputs.append(try WindowRenderer.render(window, RenderRequest(key: key, menus: [example.menu]), into: folder))
            }
            example.circle.setOpen(false, example.segment)
            stage.removeFromSuperview()
        }

        let button = more.button
        let anchor = button.convert(button.bounds, to: stage)
        let stageInButton = stage.convert(stage.bounds, to: button)
        let edge = CallMenuPlacement.origin(anchor: button.bounds, stage: stageInButton, flipped: button.isFlipped)
        let keypadTop = stage.convert(edge, from: button).y
        let bottomSpace = keypadView.frame.height - keypadTop
        let keypadOrigin = CGPoint(x: anchor.midX - keypadView.frame.width / 2, y: 0)
        let size = DesignSize(
            width: Int(max(stageSize.width, keypadOrigin.x + keypadView.frame.width).rounded(.up)),
            height: Int((stageSize.height + bottomSpace).rounded(.up)))
        let window = FixtureWindows.make(size: size, styleMask: [.borderless])
        defer { window.close() }
        let sheet = try #require(window.contentView)
        stage.frame.origin = CGPoint(x: 0, y: bottomSpace)
        sheet.addSubview(stage)
        keypadView.appearance = stage.appearance
        keypadView.frame.origin = keypadOrigin
        sheet.addSubview(keypadView)
        more.setOpen(true, .main)
        for appearance in RenderSet.a.appearances {
            let key = try RenderKey(surface: "s25", state: "mini-keypad-anchor", appearance: appearance, size: size)
            outputs.append(try WindowRenderer.render(window, RenderRequest(key: key), into: folder))
        }

        // Assert
        #expect(outputs.count == 8)
        #expect(menuCases[0].menu.items.contains { $0.title == "Show Keypad" })
        #expect(DialTone.keypad.allSatisfy { keypad.key(for: $0) != nil })
        #expect(keypadView.frame.midX == anchor.midX)
        #expect(stage.frame.minY - keypadView.frame.maxY > 0)
    }

    /// The production call window of `shown`, never shown on screen.
    static func window(for shown: Shown, time: TimeSource? = nil) -> CallWindowController {
        let content = CallWindowContent(shown.facts, connectedFor: shown.connectedFor, callBack: shown.callBack)
        let controller = CallViewController(
            content: content, actions: InertCallActions(), surfaces: StillCallSurfaces(),
            deviceMenu: CallDeviceMenu(listing: NoCameras(), choice: CallDeviceChoice()), menus: NoMenus(), labels: StillCallLabels(), time: time)
        let window = CallWindowController(room: shown.facts.room, callViewController: controller) { _ in }
        window.window?.isReleasedWhenClosed = false
        controller.setControlsShown(shown.controls)
        return window
    }

    /// The facts of Ava Chen's call in her conversation.
    static func facts(
        _ stage: CallStage, media: FabricVoIP.CallMedia = .video, microphone: MuteState = .unmuted, camera: MuteState = .unmuted, streams: CallMediaFacts
    ) -> CallFacts {
        CallFacts(
            room: (try? RoomId("!ava-dm:example.org"))!, call: (try? CallID("ava-call"))!, stage: stage, media: media,
            counterpart: .user((try? UserId("@ava:example.org"))!), microphone: microphone, camera: camera, session: MediaSessionID(1), streams: streams)
    }

    /// `streams` changed by `change`.
    static func with(_ streams: CallMediaFacts, _ change: (inout CallMediaFacts) -> Void) -> CallMediaFacts {
        var changed = streams
        change(&changed)
        return changed
    }
}

/// A list pane's foot with the ring mirror over it, as the mirror's child panel sits over the main window (3.25.3):
/// the list pane's aubergine, a few conversation rows' names, and the mirror 8 pt above the bottom and 8 pt in from the
/// leading edge, dark as its panel is over the list pane in both appearances.
@MainActor
enum RingMirrorBackdrop {
    /// The render's size.
    static let size = DesignSize(width: 300, height: 220)

    /// A window holding the backdrop and the production mirror view.
    static func window(showing content: RingMirrorContent) -> NSWindow {
        let window = FixtureWindows.make(size: size)
        let root = ListPaneSwatch(frame: NSRect(x: 0, y: 0, width: size.width, height: size.height))
        window.contentView = root
        let mirror = RingMirrorView(
            content: content, name: UserText("Ava Chen"), face: .person("@ava:example.org")) { _ in }
        mirror.frame = NSRect(origin: NSPoint(x: 8, y: 8), size: RingMirrorView.size)
        mirror.appearance = NSAppearance(named: .darkAqua)
        root.addSubview(mirror)
        return window
    }
}

/// The list pane's colour, resolved in the view's appearance, with a few rows' worth of names above the mirror.
final class ListPaneSwatch: NSView {
    /// A layer-backed swatch.
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for (index, name) in ["# design-review", "# announcements", "Ben Okafor", "Priya Raman"].enumerated() {
            let label = NSTextField(labelWithString: name)
            label.font = FabricFont.font(.listRow)
            label.frame = NSRect(x: 20, y: frame.height - 44 - CGFloat(index) * 28, width: frame.width - 40, height: 18)
            addSubview(label)
        }
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Draws through `updateLayer`.
    override var wantsUpdateLayer: Bool { true }

    /// The pane's fill and the rows' ink in the current appearance.
    override func updateLayer() {
        layer?.backgroundColor = FabricColor.color(.listWashOpaque).cgColor
        for case let label as NSTextField in subviews {
            label.textColor = FabricColor.color(.listText)
        }
    }
}

/// No camera.
struct NoCameras: CameraListing {
    /// None.
    func cameras() -> [CameraDescription] {
        []
    }
}

/// Menus a render never opens.
struct NoMenus: MenuPresenting {
    /// Nothing: no menu opens, so none closes.
    func show(_ menu: NSMenu, below anchor: NSView, closed: @escaping @MainActor () -> Void) {}
}
