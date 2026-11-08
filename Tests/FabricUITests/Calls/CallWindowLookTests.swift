import AppKit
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

    /// On is the `callControlOn` disc with the dark glyph, off is the bare glass with the label-coloured glyph; held,
    /// each keeps the look of its state, on with its disc dimmed and off with its glyph in `disabledGlyph`: the
    /// microphone live, the camera off, a share running, and then the same row held.
    @Test func callControlsShowOnAndOffByFillAndGlyph() throws {
        // Arrange
        let streams = CallMediaFacts(negotiated: Self.offered, sharing: true, cameraTrack: true)
        let (window, _) = makeWindow(.test(.connected(.good), camera: .muted, streams: streams))
        let controller = window.callViewController
        let controls: [CallControl] = [.microphone, .camera, .screenShare]

        // Act
        let live = controls.map { control in
            controller.circle(for: control).map { (disc: !$0.disc.isHidden, ink: $0.glyph.contentTintColor, full: $0.disc.layer?.backgroundColor == FabricColor.color(.callControlOn).cgColor) }
        }
        var heldStreams = streams
        heldStreams.hold = .local
        window.apply(CallWindowContent(.test(.connected(.good), camera: .muted, streams: heldStreams)))
        let held = controls.map { control in
            controller.circle(for: control).map { (disc: !$0.disc.isHidden, ink: $0.glyph.contentTintColor, full: $0.disc.layer?.backgroundColor == FabricColor.color(.callControlOn).cgColor) }
        }

        // Assert
        #expect(live.map { $0?.disc } == [true, false, true])
        #expect(
            live.map { $0?.ink }
                == [FabricColor.color(.callControlOnGlyph), FabricColor.color(.glassLabel), FabricColor.color(.callControlOnGlyph)])
        #expect(live.map { $0?.full } == [true, true, true])
        #expect(held.map { $0?.disc } == [true, false, true])
        #expect(
            held.map { $0?.ink }
                == [FabricColor.color(.callControlOnGlyph), FabricColor.color(.disabledGlyph), FabricColor.color(.callControlOnGlyph)])
        #expect(held.map { $0?.full } == [false, false, false])
    }

    /// The row keeps microphone, camera, screen share, more and End in that order; End sits 16 pt from the trailing
    /// edge and the row 16 pt above the bottom; the circles are centred on the window at 960 and 1440 pt and slide
    /// leading at 480 pt to keep 16 pt from End; the audio window centres the whole row; a control that is not drawn
    /// leaves the order of the others as it was.
    @Test func callControlRowKeepsOrderAndEndTrailing() throws {
        // Arrange
        let widths: [CGFloat] = [480, 960, 1440]
        let (window, _) = makeWindow(.test(.connected(.good), streams: CallMediaFacts(negotiated: Self.offered, cameraTrack: true)))

        // Act
        let layouts = widths.map { CallWindowLayout(size: CGSize(width: $0, height: 600), layout: .video, circles: 4, titleCentre: 16) }
        let audio = CallWindowLayout(size: CallWindowLayout.audioSize, layout: .audio, circles: 3, titleCentre: 16)
        let drawn = window.callViewController.drawnRow.map(\.control)
        window.apply(CallWindowContent(.test(.connected(.good), streams: CallMediaFacts(cameraTrack: true))))
        let withoutShare = window.callViewController.drawnRow.map(\.control)

        // Assert
        for (width, layout) in zip(widths, layouts) {
            let xs = layout.circles.map(\.minX)
            #expect(xs == xs.sorted() && layout.circles.allSatisfy { $0.minY == 16 && $0.width == 44 })
            #expect(layout.end.maxX == width - 16 && layout.end.minY == 16 && layout.end.size == CGSize(width: 84, height: 44))
            #expect((layout.circles.last?.maxX ?? 0) <= layout.end.minX - 16, "width \(width)")
            if width >= 960 {
                #expect(((layout.circles.first?.minX ?? 0) + (layout.circles.last?.maxX ?? 0)) / 2 == width / 2, "width \(width)")
            }
        }
        #expect((audio.circles.first?.minX ?? 0) == 360 - audio.end.maxX)
        #expect(audio.end.minX - (audio.circles.last?.maxX ?? 0) == 16)
        #expect(drawn == [.microphone, .camera, .screenShare, .more, .hangUp])
        #expect(withoutShare == [.microphone, .camera, .more, .hangUp])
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

    /// The ring mirror names the kind of call, with the called account after a middle dot when there are two, carries
    /// `phone.fill` on Accept for a call placed by sharing, and draws Decline alone in its own place where the room
    /// refuses the user `m.call.answer`.
    @Test func ringMirrorNamesTheKindAndDrawsDeclineAloneWithoutThePowerToAnswer() throws {
        // Arrange
        let video = CallFacts.test(.incoming, session: nil)
        let voice = CallFacts.test(.incoming, media: .voice, session: nil)
        let face = AvatarContent.personMonogram(userID: "@alice:example.org", name: "Alice")

        // Act
        let mirrors = [
            RingMirrorPanel(content: RingMirrorContent(video), name: UserText("Alice"), face: face) { _ in },
            RingMirrorPanel(content: RingMirrorContent(video, kind: .screenSharing), name: UserText("Alice"), face: face) { _ in },
            RingMirrorPanel(content: RingMirrorContent(voice, account: UserText("Work")), name: UserText("Alice"), face: face) { _ in },
            RingMirrorPanel(content: RingMirrorContent(video, answerable: false), name: UserText("Alice"), face: face) { _ in },
        ].map(\.row)
        mirrors.forEach { $0.layoutSubtreeIfNeeded() }

        // Assert
        #expect(mirrors.map(\.kindLabel.stringValue) == ["Video Call", "Screen Sharing", "Voice Call \u{00B7} Work", "Video Call"])
        #expect(mirrors.map(\.text) == [
            "Video call from \u{2068}Alice\u{2069}", "Screen sharing from \u{2068}Alice\u{2069}", "Voice call from \u{2068}Alice\u{2069}",
            "Video call from \u{2068}Alice\u{2069}",
        ])
        #expect(RingKind.screenSharing.acceptSymbol == .phoneFill && RingKind.video.acceptSymbol == .videoFill)
        #expect(mirrors[3].button(for: .answer) == nil)
        #expect(mirrors[3].button(for: .decline)?.frame.minX == 12)
        #expect(mirrors[0].button(for: .answer)?.frame == CGRect(x: 126, y: 12, width: 106, height: 28))
        #expect(mirrors[0].frame.size == CGSize(width: 244, height: 100))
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

    /// The ended window offers Close, then Call Back only where a call can be placed; Call Back asks for a call to
    /// the room again, and the ended window draws no control row.
    @Test func endedWindowOffersCallBackOnlyWhereACallCanBePlaced() async throws {
        // Arrange
        let facts = CallFacts.test(.ended(.remoteHangup(.leftRoom)), media: .voice)
        let (refused, _) = makeWindow(facts)
        let (placing, actions) = makeWindow(facts, callBack: true)

        // Act
        let refusedActions = refused.callViewController.content.endedActions.map(\.control)
        let placingActions = placing.callViewController.content.endedActions.map(\.control)
        let callBack = placing.callViewController.button(for: .callBack)
        callBack?.performClick(nil)
        let requests = callBack == nil ? [] : await actions.next(1)

        // Assert
        #expect(refusedActions == [.close])
        #expect(refused.callViewController.button(for: .callBack)?.isHidden == true)
        #expect(placingActions == [.close, .callBack])
        #expect(requests == [.callBack(facts.room)])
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
