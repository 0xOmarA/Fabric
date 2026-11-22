import AppKit
import FabricComponents
import FabricCore
import FabricUI
import FabricVoIP
import Testing

/// The call window's look and layout (DESIGN.md 3.25.3 to 3.25.5): on and off by disc and glyph, the row's fixed
/// order with End trailing, the window dark in both appearances, the controls that wait for the call's facts, the
/// duration's form, the ring mirror's kinds and its Decline alone, the name capsule and the ended window's Call Back.
@MainActor
@Suite
struct CallWindowLookTests {
    /// Every negotiated control offered and enabled.
    static let offered = NegotiatedControls(hold: .enabled, camera: .enabled, sharing: .enabled)

    /// A call window over `facts` with recording doubles, reporting the name capsule's presses to `opened`.
    private func makeWindow(_ facts: CallFacts, callBack: Bool = false, opened: @escaping (RoomId) -> Void = { _ in }) -> (CallWindowController, RecordingActions) {
        let actions = RecordingActions()
        let controller = CallViewController(
            content: CallWindowContent(facts, callBack: callBack), actions: actions, surfaces: QuietSurfaces(),
            deviceMenu: CallDeviceMenu(listing: FixedCameras(list: []), choice: CallDeviceChoice()), menus: RecordingMenus(), labels: UserIdLabels(),
            showConversation: opened)
        return (CallWindowController(room: facts.room, callViewController: controller) { _ in }, actions)
    }

    /// Remote video stays live when the local device cannot send, even if the call negotiated a local track.
    @Test func unavailableCameraShowsOffWhileRemoteVideoStaysLive() {
        // Arrange
        let streams = CallMediaFacts(negotiated: Self.offered, cameraTrack: true, remoteCamera: true, cameraUnavailable: true)
        var available = streams
        available.cameraUnavailable = false

        // Act
        let unavailable = CallWindowContent(.test(.connected(.good), camera: .unmuted, streams: streams))
        let sendingWithoutPreview = CallWindowContent(.test(.connected(.good), camera: .unmuted, streams: available))

        // Assert
        #expect(unavailable.state(of: .camera)?.availability == .unavailable(.cameraUnavailable))
        #expect(unavailable.state(of: .camera)?.reading == .off)
        #expect(!unavailable.tiles.contains(.selfCamera) && unavailable.stage == .camera)
        #expect(sendingWithoutPreview.state(of: .camera)?.reading == .on)
        #expect(sendingWithoutPreview.tiles.contains(.selfCamera))
    }

    /// On is Slack's near-white `callControlOn` fill under the dark glyph, off is the translucent `callControlOff` fill
    /// under the white glyph; held, each keeps the look of its state, on with its fill dimmed and off with its glyph in
    /// `disabledGlyph`: the microphone live, the camera off, a share running, and then the same row held.
    @Test func callControlsShowOnAndOffByFillAndGlyph() throws {
        // Arrange
        let streams = CallMediaFacts(negotiated: Self.offered, sharing: true, cameraTrack: true)
        let (window, _) = makeWindow(.test(.connected(.good), camera: .muted, streams: streams))
        let controller = window.callViewController
        let controls: [CallControl] = [.microphone, .camera, .screenShare]
        let on = FabricColor.color(.callControlOn).cgColor
        let off = FabricColor.color(.callControlOff).cgColor
        let appearance = DesignAppearance(controller.view.effectiveAppearance)
        let onInk = FabricColor.resolved(.callControlOnGlyph, in: appearance).color
        let primaryInk = FabricColor.resolved(.onPrimary, in: appearance).color
        let disabledInk = FabricColor.resolved(.disabledGlyph, in: appearance).color

        // Act
        let live = controls.map { control in controller.circle(for: control).map { (fill: $0.disc.layer?.backgroundColor, ink: $0.ink) } }
        var heldStreams = streams
        heldStreams.hold = .local
        window.apply(CallWindowContent(.test(.connected(.good), camera: .muted, streams: heldStreams)))
        let held = controls.map { control in controller.circle(for: control).map { (fill: $0.disc.layer?.backgroundColor, ink: $0.ink) } }

        // Assert
        #expect(live.map { $0?.fill } == [on, off, on])
        let appearance = controller.view.effectiveAppearance
        #expect(Self.resolved(live.map { $0?.ink }, in: appearance) == Self.resolved([.callControlOnGlyph, .onPrimary, .callControlOnGlyph], in: appearance))
        #expect(held.map { $0?.fill == on } == [false, false, false])
        #expect(held.map { $0?.fill == off } == [false, true, false])
        #expect(Self.resolved(held.map { $0?.ink }, in: appearance) == Self.resolved([.callControlOnGlyph, .disabledGlyph, .callControlOnGlyph], in: appearance))
    }

    /// `colours` as sRGB components in `appearance`, where a dynamic colour resolves as it draws there.
    static func resolved(_ colours: [NSColor?], in appearance: NSAppearance) -> [[Int]] {
        var values: [[Int]] = []
        appearance.performAsCurrentDrawingAppearance {
            values = colours.map { colour in
                guard let rgb = colour?.usingColorSpace(.sRGB) else { return [] }
                return [rgb.redComponent, rgb.greenComponent, rgb.blueComponent, rgb.alphaComponent].map { Int(($0 * 255).rounded()) }
            }
        }
        return values
    }

    /// The roles' colours in sRGB components in `appearance`.
    static func resolved(_ roles: [ColourRole], in appearance: NSAppearance) -> [[Int]] {
        resolved(roles.map { FabricColor.color($0) }, in: appearance)
    }

    /// The large window's row is Slack's (`huddles/013`): 47 pt rounded squares 9 pt apart in a 60 pt band, 4 pt above
    /// the bottom, the microphone and the camera 77 pt splits whose main segment ends at the divider 42 pt in, centred on
    /// the window at 960 and 1440 pt with Leave 16 pt from the trailing edge. At 480 pt the whole group is centred
    /// with 16 pt before Leave. The small window's row is Slack's current mini row (`huddles/031`): 40 pt rounded squares 8 pt
    /// apart, the two splits 64 pt with their divider 35 pt in, then the 80 x 40 pt rounded Leave, the whole row centred
    /// 8 pt above the bottom. The drawn row keeps microphone, camera (each with its chevron segment), screen share, more
    /// and Leave in that order, and a control that is not drawn leaves the others' order.
    @Test func callControlRowKeepsOrderAndEndTrailing() throws {
        // Arrange
        let widths: [CGFloat] = [480, 960, 1440]
        let controls: [CGFloat] = [77, 77, 47, 47]
        let (window, _) = makeWindow(.test(.connected(.good), streams: CallMediaFacts(negotiated: Self.offered, cameraTrack: true)))

        // Act
        let layouts = widths.map {
            CallWindowLayout(size: CGSize(width: $0, height: 600), window: .large, controls: controls, leave: 74, titleCentre: 16, bands: true)
        }
        let small = CallWindowLayout(size: CallWindowLayout.audioSize, window: .small, controls: [64, 64, 40, 40], leave: 74, titleCentre: 16, bands: true)
        let drawn = window.callViewController.drawnRow
        let camera = try #require(window.callViewController.circle(for: .camera))
        camera.layoutSubtreeIfNeeded()
        let split = (main: camera.button.frame, chevron: camera.chevron?.frame)
        let microphone = try #require(window.callViewController.circle(for: .microphone))
        microphone.layoutSubtreeIfNeeded()
        let micSplit = (main: microphone.button.frame, chevron: microphone.chevron?.frame, label: microphone.chevron?.accessibilityLabel())
        window.apply(CallWindowContent(.test(.connected(.good), streams: CallMediaFacts(cameraTrack: true))))
        let withoutShare = window.callViewController.drawnRow.map(\.control)
        window.callViewController.toggleSize()
        let smallRow = window.callViewController.drawnRow
        camera.layoutSubtreeIfNeeded()
        let smallSplit = (main: camera.button.frame, chevron: camera.chevron?.frame, radius: camera.disc.layer?.cornerRadius)

        // Assert
        for (width, layout) in zip(widths, layouts) {
            let xs = layout.controls.map(\.minX)
            #expect(xs == xs.sorted() && layout.controls.allSatisfy { $0.minY == 4 && $0.height == 47 })
            #expect(zip(layout.controls, layout.controls.dropFirst()).allSatisfy { $1.minX - $0.maxX == 9 }, "width \(width)")
            #expect(layout.controlBand == CGRect(x: 0, y: 0, width: width, height: 60) && layout.titleBand.height == 36)
            #expect(layout.leave.minY == 4 && layout.leave.height == 47)
            #expect((layout.controls.last?.maxX ?? 0) <= layout.leave.minX - 16, "width \(width)")
            if width >= 960 {
                #expect(layout.leave.maxX == width - 16)
                #expect(abs(((layout.controls.first?.minX ?? 0) + (layout.controls.last?.maxX ?? 0)) / 2 - width / 2) <= 0.5, "width \(width)")
            } else {
                #expect(abs((layout.controls.first?.minX ?? 0) - (width - layout.leave.maxX)) <= 1)
                #expect(layout.leave.minX - (layout.controls.last?.maxX ?? 0) == 16)
            }
        }
        #expect(small.controls.map(\.size) == [CGSize(width: 64, height: 40), CGSize(width: 64, height: 40), CGSize(width: 40, height: 40), CGSize(width: 40, height: 40)])
        #expect(small.controls.allSatisfy { $0.minY == 8 })
        #expect(abs((small.controls.first?.minX ?? 0) - (388 - small.leave.maxX)) <= 0.5)
        #expect(small.leave.minX - (small.controls.last?.maxX ?? 0) == 8 && small.leave.size == CGSize(width: 80, height: 40) && small.leave.minY == 8)
        #expect(drawn.map(\.control) == [.microphone, .camera, .screenShare, .more, .hangUp])
        #expect(drawn.map(\.frame.width) == [77, 77, 47, 47, drawn.last?.frame.width ?? 0])
        #expect(split.main == CGRect(x: 0, y: 0, width: 42, height: 47) && split.chevron == CGRect(x: 43, y: 0, width: 34, height: 47))
        #expect(micSplit.main == CGRect(x: 0, y: 0, width: 42, height: 47) && micSplit.chevron == CGRect(x: 43, y: 0, width: 34, height: 47))
        #expect(micSplit.label == "Choose Microphone")
        #expect(withoutShare == [.microphone, .camera, .more, .hangUp])
        #expect(smallRow.map(\.frame.size) == [CGSize(width: 64, height: 40), CGSize(width: 64, height: 40), CGSize(width: 40, height: 40), CGSize(width: 80, height: 40)])
        #expect(smallSplit.main == CGRect(x: 0, y: 0, width: 35, height: 40) && smallSplit.chevron == CGRect(x: 36, y: 0, width: 28, height: 40))
        #expect(smallSplit.radius == CallWindowLayout.controlRadius)
    }

    /// A compact connecting call only fills the camera slot after the facts arrive.
    @Test func theCameraSlotKeepsTheOtherMiniControlsInPlace() throws {
        // Arrange
        let (window, _) = makeWindow(.test(.calling, media: .voice, streams: CallMediaFacts.none))
        let controller = window.callViewController
        let camera = try #require(controller.circle(for: .camera))
        let prior = controller.drawnRow
        let wasHidden = camera.isHidden
        let negotiating = NegotiatedControls(hold: .absent, camera: .disabled, sharing: .absent)

        // Act
        window.apply(CallWindowContent(.test(.connecting, media: .voice, streams: CallMediaFacts(negotiated: negotiating))))
        let current = controller.drawnRow
        let retained = current.filter { $0.control != .camera }

        // Assert
        #expect(wasHidden && !camera.isHidden && !camera.button.isEnabled)
        #expect(prior.map(\.control) == [.microphone, .more, .hangUp])
        #expect(current.map(\.control) == [.microphone, .camera, .more, .hangUp])
        #expect(retained.map(\.frame) == prior.map(\.frame))
    }

    /// The call window is dark whatever appearance it is given: Aqua and the high-contrast light appearance both become
    /// a dark appearance.
    @Test func callWindowsAreDarkInBothAppearances() throws {
        // Arrange
        let (window, _) = makeWindow(.test(.connected(.good)))
        let panel = try #require(window.window)

        // Act
        let initial = panel.appearance?.name
        panel.appearance = NSAppearance(named: .aqua)
        let light = panel.appearance?.name
        panel.appearance = NSAppearance(named: .accessibilityHighContrastAqua)
        let highContrast = panel.appearance?.bestMatch(from: [.aqua, .darkAqua])

        // Assert
        #expect(initial == .darkAqua)
        #expect(light == .darkAqua)
        #expect(highContrast == .darkAqua)
    }

    /// Before an answer is selected the window offers no screen share control, no Turn On Camera and no Hold Call; with
    /// the facts known they are drawn disabled with "Available when the call connects" while the call connects and
    /// enabled once it is connected; a call placed by sharing shows its control in the sharing state from the start.
    @Test func controlsWaitForTheFactsBeforeTheAnswer() throws {
        // Arrange
        let settling = NegotiatedControls(hold: .disabled, camera: .disabled, sharing: .disabled)

        // Act
        let calling = CallWindowContent(.test(.calling, media: .voice, streams: CallMediaFacts.none))
        let connecting = CallWindowContent(.test(.connecting, media: .voice, streams: CallMediaFacts(negotiated: settling)))
        let connected = CallWindowContent(.test(.connected(.good), media: .voice, streams: CallMediaFacts(negotiated: Self.offered)))
        let byShare = CallWindowContent(.test(.calling, streams: CallMediaFacts(placedBySharing: true, sharing: true)))

        // Assert
        #expect(calling.controls.map(\.control) == [.microphone, .more, .hangUp])
        #expect(calling.holdItem == nil)
        #expect(connecting.controls.map(\.control) == [.microphone, .camera, .screenShare, .more, .hangUp])
        #expect(connecting.state(of: .camera)?.help == "Available when the call connects")
        #expect(connecting.state(of: .screenShare)?.isEnabled == false)
        #expect(connecting.holdItem == HoldItem(resumes: false, enabled: false))
        #expect(connected.state(of: .camera)?.label == "Turn On Camera")
        #expect(connected.state(of: .screenShare)?.isEnabled == true)
        #expect(connected.holdItem == HoldItem(resumes: false, enabled: true))
        #expect(byShare.state(of: .screenShare).map { ($0.isEnabled, $0.isOn, $0.label) } ?? (false, false, "") == (true, true, "Stop Sharing"))
    }

    /// The duration reads minutes and seconds under an hour, then hours, minutes and seconds.
    @Test func callDurationReadsMinutesThenHours() {
        // Arrange
        let seconds: [Int64] = [42, 59, 60, 724, 3599, 3600, 3729]

        // Act
        let texts = seconds.map { CallDurationText.text(.seconds($0)) }

        // Assert
        #expect(texts == ["0:42", "0:59", "1:00", "12:04", "59:59", "1:00:00", "1:02:09"])
    }

    /// The ring mirror reads Slack's invitation sentence for each kind of call, with the called account after a middle
    /// dot when there are two, carries Slack's headphones on Accept, sits its buttons right-aligned 16 pt in along the
    /// bottom of a 244 x 124 pt card as 34 pt rectangles, and draws Decline alone in Accept's place where the room refuses
    /// the user `m.call.answer`.
    @Test func ringMirrorNamesTheKindAndDrawsDeclineAloneWithoutThePowerToAnswer() throws {
        // Arrange
        let video = CallFacts.test(.incoming, session: nil)
        let voice = CallFacts.test(.incoming, media: .voice, session: nil)
        let face = AvatarContent.person("@alice:example.org")

        // Act
        let mirrors = [
            RingMirrorPanel(content: RingMirrorContent(video), name: UserText("Alice"), face: face) { _ in },
            RingMirrorPanel(content: RingMirrorContent(video, kind: .screenSharing), name: UserText("Alice"), face: face) { _ in },
            RingMirrorPanel(content: RingMirrorContent(voice, account: UserText("Work")), name: UserText("Alice"), face: face) { _ in },
            RingMirrorPanel(content: RingMirrorContent(video, answerable: false), name: UserText("Alice"), face: face) { _ in },
        ].map(\.row)
        mirrors.forEach { $0.layoutSubtreeIfNeeded() }

        // Assert
        #expect(mirrors.map(\.sentence.stringValue) == [
            "\u{2068}Alice\u{2069} is inviting you to a video call", "\u{2068}Alice\u{2069} is inviting you to see their screen",
            "\u{2068}Alice\u{2069} is inviting you to a voice call \u{00B7} Work", "\u{2068}Alice\u{2069} is inviting you to a video call",
        ])
        #expect(mirrors.map(\.text) == [
            "Video call from \u{2068}Alice\u{2069}", "Screen sharing from \u{2068}Alice\u{2069}", "Voice call from \u{2068}Alice\u{2069} \u{00B7} Work",
            "Video call from \u{2068}Alice\u{2069}",
        ])
        #expect(RingKind.screenSharing.acceptSymbol == .headphones && RingKind.video.acceptSymbol == .headphones)
        #expect(mirrors[3].button(for: .answer) == nil)
        #expect(mirrors[3].button(for: .decline)?.frame.maxX == 228)
        let accept = try #require(mirrors[0].button(for: .answer)?.frame)
        let decline = try #require(mirrors[0].button(for: .decline)?.frame)
        #expect(accept.maxX == 228 && accept.minY == 16 && accept.height == 34)
        #expect(decline.maxX == accept.minX - 8 && decline.minY == 16 && decline.height == 34)
        #expect(mirrors[0].button(for: .answer)?.look == .ringJoin && mirrors[0].button(for: .decline)?.look == .ringDecline)
        #expect(mirrors[0].frame.size == CGSize(width: 244, height: 124))
    }

    /// A long caller and account both keep an identifying prefix alongside the call kind.
    @Test func ringMirrorKeepsTheCallKindAndAccountWhenNamesAreLong() throws {
        // Arrange
        let facts = CallFacts.test(.incoming, media: .voice, session: nil)
        let account = UserText("Work " + String(repeating: "ABCDEFGHIJKLMNOPQRSTUVWXYZ ", count: 3))
        let caller = UserText("Aster " + String(repeating: "abcdefghijklmnopqrstuvwxyz ", count: 4))
        let card = RingMirrorContent(facts, account: account)

        // Act
        let mirrors = [NSAppearance.Name.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua].map { appearance in
            let mirror = RingMirrorPanel(content: card, name: caller, face: .person("@aster:example.org")) { _ in }.row
            mirror.appearance = NSAppearance(named: appearance)
            mirror.layoutSubtreeIfNeeded()
            return mirror
        }

        // Assert
        for mirror in mirrors {
            let text = mirror.sentence.stringValue
            #expect(text.hasPrefix("\u{2068}A"))
            #expect(text.contains(" is inviting you to a voice call"))
            #expect(text.contains(" · W"))
            #expect(text.contains("…"))
            #expect(!text.contains(caller.revealForDisplay()))
            #expect(mirror.sentence.frame.maxY == 112)
            #expect(mirror.sentence.frame.minY > (mirror.button(for: .answer)?.frame.maxY ?? 0))
        }
    }

    /// The ring mirror's sentence hangs past the inline avatar as Slack's invitation does (`huddles/049`, `huddles/050`):
    /// "Ben Ortiz is inviting you to a voice call" wraps onto a second line in the 244 pt card, and both lines start 26 pt
    /// in, past the 20 pt avatar and its 6 pt gap, so the second line never starts under the avatar.
    @Test func ringMirrorSentenceHangsPastTheAvatar() throws {
        // Arrange
        let voice = CallFacts.test(.incoming, media: .voice, session: nil)
        let face = AvatarContent.person("@ben:example.org")
        let mirror = RingMirrorPanel(content: RingMirrorContent(voice), name: UserText("Ben Ortiz"), face: face) { _ in }.row
        mirror.layoutSubtreeIfNeeded()
        let storage = NSTextStorage(attributedString: mirror.sentence.attributedStringValue)
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: mirror.sentence.frame.width, height: 1_000))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)

        // Act
        manager.ensureLayout(for: container)
        let glyphs = (0..<manager.numberOfGlyphs).map { manager.boundingRect(forGlyphRange: NSRange(location: $0, length: 1), in: container) }
        let lines = Dictionary(grouping: glyphs.filter { $0.width > 0 }, by: \.minY)
        let starts = lines.keys.sorted().compactMap { lines[$0]?.map(\.minX).min() }

        // Assert
        #expect(starts.count == 2, "\(starts)")
        #expect(starts.allSatisfy { $0 == 26 }, "\(starts)")
    }

    /// The docked bar's Show Call Window draws Slack's pop-out (`huddles/038`): two stacked squares, the front one holding
    /// an arrow, their ink 21 pt across, where a single square glyph is 15 pt; it stays a template, so the bar's white
    /// tint colours it.
    @Test func dockedBarDrawsSlacksPopOut() {
        // Arrange
        let bar = CallCapsuleView(
            name: UserText("Ava Chen"), face: .person("@ava:example.org"), duration: "1:02") { _ in }

        // Act
        let ink = GlyphInk.size(of: bar.showWindowButton.image)
        let single = GlyphInk.size(of: FabricSymbol.image(SymbolUse(.arrowUpForwardSquare, 17.5)))

        // Assert
        #expect(abs(ink.width - 21) <= 1.5 && abs(ink.height - 21) <= 1.5, "\(ink)")
        #expect(ink.width - single.width >= 5, "\(ink) against \(single)")
        #expect(bar.showWindowButton.image?.isTemplate == true)
    }

    /// The name capsule opens the call's conversation and moves no call state.
    @Test func nameCapsuleOpensTheConversation() async throws {
        // Arrange
        var opened: [RoomId] = []
        let facts = CallFacts.test(.connected(.good))
        let (window, _) = makeWindow(facts) { opened.append($0) }
        window.callViewController.loadViewIfNeeded()
        let capsule = try #require(Self.button(identified: "nameCapsule", in: window.callViewController.view))

        // Act
        capsule.performClick(nil)

        // Assert
        #expect(opened == [facts.room])
        #expect(capsule.toolTip == "Show Conversation")
    }

    /// The ended window offers Close, then Call Back only where a call can be placed; Call Back draws Slack's outlined
    /// headphones, as every call surface does, and asks for a call to the room again; the ended window draws no control
    /// row.
    @Test func endedWindowOffersCallBackOnlyWhereACallCanBePlaced() async throws {
        // Arrange
        let facts = CallFacts.test(.ended(.remoteHangup(.leftRoom)), media: .voice)
        let (refused, _) = makeWindow(facts)
        let (placing, actions) = makeWindow(facts, callBack: true)

        // Act
        let refusedActions = refused.callViewController.content.endedActions.map(\.control)
        let placingActions = placing.callViewController.content.endedActions.map(\.control)
        let callBack = placing.callViewController.button(for: .callBack)
        let glyph = (callBack as? CallFlatButton)?.glyphName
        callBack?.performClick(nil)
        let requests = callBack == nil ? [] : await actions.next(1)

        // Assert
        #expect(refusedActions == [.close])
        #expect(refused.callViewController.button(for: .callBack)?.isHidden == true)
        #expect(placingActions == [.close, .callBack])
        #expect(requests == [.callBack(facts.room)])
        #expect(glyph == .headphones, "Call Back draws \(String(describing: glyph))")
        #expect(placing.callViewController.drawnRow.isEmpty)
    }

    /// The button under `view` whose identifier is `identifier`.
    static func button(identified identifier: String, in view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.identifier?.rawValue == identifier {
            return button
        }
        for subview in view.subviews {
            if let found = button(identified: identifier, in: subview) {
                return found
            }
        }
        return nil
    }
}
