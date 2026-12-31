import AppKit
import FabricComponents
import FabricCore
import FabricProtocol
import FabricStrings
import FabricTestViews
import FabricUI
import FabricVoIP
import Testing

/// The call window's controls (ES 1.6.7): every control is labelled for screen readers, carries its identifier,
/// and a press asks the call machinery for exactly the change it names.
@MainActor
@Suite
struct CallWindowTests {
    /// A call window over `facts` with recording doubles.
    private func makeWindow(
        _ facts: CallFacts, cameras: [CameraDescription] = [], choice: CallDeviceChoice = CallDeviceChoice()
    ) -> CallWindowFixture {
        let actions = RecordingActions()
        let surfaces = QuietSurfaces()
        let menus = RecordingMenus()
        let controller = CallViewController(
            content: CallWindowContent(facts), actions: actions, surfaces: surfaces,
            deviceMenu: CallDeviceMenu(listing: FixedCameras(list: cameras), choice: choice), menus: menus, labels: UserIdLabels())
        return CallWindowFixture(controller: controller, actions: actions, surfaces: surfaces, menus: menus)
    }

    /// Every negotiated control offered and enabled.
    static let offered = NegotiatedControls(hold: .enabled, camera: .enabled, sharing: .enabled)

    @Test func addingVideoToAnExistingVoiceCallShowsOnlyTheLivePreview() throws {
        let voice = CallFacts.test(.connected(.good), media: .voice)
        let fixture = makeWindow(voice)
        let controller = fixture.controller
        _ = controller.view
        let tile = try #require(controller.tile(.me))
        let preview = CALayer()
        fixture.surfaces.camera = preview
        let live = CallMediaFacts(negotiated: Self.offered, cameraTrack: true)
        controller.apply(CallWindowContent(.test(.connected(.good), media: .voice, streams: live)))
        #expect(tile.showsPicture && preview.superlayer === tile.layer)
        controller.apply(CallWindowContent(.test(.connected(.good), media: .voice, camera: .muted, streams: live)))
        #expect(!tile.showsPicture && preview.superlayer == nil)
        fixture.surfaces.camera = CALayer()
        controller.apply(CallWindowContent(.test(.connected(.good), media: .voice, streams: live)))
        #expect(preview.superlayer == nil && fixture.surfaces.camera?.superlayer === tile.layer)
    }

    @Test func sharedContentFollowsTheActiveShareOnly() throws {
        let fixture = makeWindow(.test(.connected(.good)))
        let controller = fixture.controller
        _ = controller.view
        var facts = CallMediaFacts(negotiated: Self.offered, sharing: true, cameraTrack: true)
        func update() {
            controller.apply(CallWindowContent(.test(.connected(.good), streams: facts)))
        }
        let screen = CALayer()
        fixture.surfaces.share = screen
        update()
        let tile = try #require(controller.tile(.share))
        #expect(tile.showsPicture && screen.superlayer === tile.layer)
        facts.hold = .local
        update()
        #expect(!tile.showsPicture && screen.superlayer == nil)
        facts.hold = .none
        update()
        #expect(screen.superlayer === tile.layer)
        facts.sharing = false
        update()
        #expect(screen.superlayer == nil)
        facts.sharing = true
        fixture.surfaces.share = CALayer()
        update()
        #expect(screen.superlayer == nil && fixture.surfaces.share?.superlayer === tile.layer)
    }

    /// In a connected video call whose facts offer every control, the row holds microphone, camera, screen share,
    /// more and End with their spoken labels, identifiers and the button role, all enabled. Pressing the microphone,
    /// the camera, the screen share control and End sends those four requests in order, and more opens Hold Call, a
    /// separator, then the device menu with the system default checked.
    @Test func callWindowControlsAreLabelledAndActionable() async throws {
        let facts = CallFacts.test(.connected(.good), streams: CallMediaFacts(negotiated: Self.offered, cameraTrack: true))
        let cameras = [CameraDescription(uniqueID: "cam-1", name: "Studio Display Camera")]
        let window = makeWindow(facts, cameras: cameras)
        let controls: [CallControl] = [.microphone, .camera, .screenShare, .more, .hangUp]
        let buttons = controls.map { window.controller.button(for: $0) }

        let described = buttons.map(ControlReading.init(reading:))
        let pressed = [CallControl.microphone, .camera, .screenShare, .hangUp].compactMap { window.controller.button(for: $0) }.filter(\.isEnabled)
        pressed.forEach { $0.performClick(nil) }
        window.controller.button(for: .more)?.performClick(nil)
        _ = await window.menus.next()
        let requests = await window.actions.next(pressed.count)

        #expect(
            described == [
                ControlReading(identifier: "microphone", label: "Mute", role: .button, enabled: true, tooltip: "Mute"),
                ControlReading(identifier: "camera", label: "Turn Off Camera", role: .button, enabled: true, tooltip: "Turn Off Camera"),
                ControlReading(identifier: "screenShare", label: "Share My Screen", role: .button, enabled: true, tooltip: "Share My Screen"),
                ControlReading(identifier: "more", label: "More", role: .button, enabled: true, tooltip: "More"),
                ControlReading(identifier: "hangUp", label: "Leave", role: .button, enabled: true, tooltip: "Leave Call"),
            ])
        #expect(
            requests == [
                .setMute(.microphone, .muted, facts.room), .setMute(.camera, .muted, facts.room), .setSharing(true, facts.room), .hangUp(facts.room),
            ])
        #expect(
            window.menus.shown == [
                [
                    MenuEntry(title: "Hold Call", isChecked: false, isEnabled: true),
                    MenuEntry(title: "", isChecked: false, isEnabled: false),
                    MenuEntry(title: "Microphone", isChecked: false, isEnabled: false),
                    MenuEntry(title: "System default microphone", isChecked: true, isEnabled: false),
                    MenuEntry(title: "Speaker", isChecked: false, isEnabled: false),
                    MenuEntry(title: "System default speaker", isChecked: true, isEnabled: false),
                    MenuEntry(title: "Change audio devices in System Settings → Sound", isChecked: false, isEnabled: false),
                    MenuEntry(title: "", isChecked: false, isEnabled: false),
                    MenuEntry(title: "Camera for Your Next Call", isChecked: false, isEnabled: false),
                    MenuEntry(title: "System default camera", isChecked: true, isEnabled: true),
                    MenuEntry(title: "Studio Display Camera", isChecked: false, isEnabled: true),
                ]
            ])
    }

    /// While the share the control asked for is under way, the control waits (3.25.5, 3.25.6): starting, it is disabled
    /// with "Starting screen sharing…"; stopping, it reads off at once and is disabled with "Stopping screen sharing…".
    /// Each press asks for exactly its one change.
    @Test func shareControlWaitsForTheShareItAskedFor() async throws {
        let idle = CallFacts.test(.connected(.good), streams: CallMediaFacts(negotiated: Self.offered, cameraTrack: true))
        let sharing = CallFacts.test(.connected(.good), streams: CallMediaFacts(negotiated: Self.offered, sharing: true, cameraTrack: true))
        let starting = makeWindow(idle)
        let stopping = makeWindow(sharing)
        let start = try #require(starting.controller.button(for: .screenShare))
        let stop = try #require(stopping.controller.button(for: .screenShare))
        let stopBefore = stop.accessibilityLabel()

        start.performClick(nil)
        let whileStarting = ControlReading(reading: start)
        stop.performClick(nil)
        let whileStopping = ControlReading(reading: stop)
        let startRequests = await starting.actions.next(1)
        let stopRequests = await stopping.actions.next(1)

        #expect(whileStarting == ControlReading(identifier: "screenShare", label: "Share My Screen", role: .button, enabled: false, tooltip: "Starting screen sharing\u{2026}"))
        #expect(stopBefore == "Stop Sharing")
        #expect(whileStopping == ControlReading(identifier: "screenShare", label: "Share My Screen", role: .button, enabled: false, tooltip: "Stopping screen sharing\u{2026}"))
        #expect(startRequests == [.setSharing(true, idle.room)])
        #expect(stopRequests == [.setSharing(false, sharing.room)])
    }

    /// A failure appears in the status of both call layouts with the title and controls visible.
    @Test func failureTextKeepsCallIdentityAndControlsVisible() async throws {
        let video = makeWindow(CallFacts.test(.connected(.good), media: .video, streams: CallMediaFacts(negotiated: Self.offered, cameraTrack: true)))
        let audio = makeWindow(CallFacts.test(.connected(.good), media: .voice, streams: CallMediaFacts(negotiated: Self.offered)))
        video.controller.loadViewIfNeeded()
        audio.controller.loadViewIfNeeded()
        video.controller.setControlsShown(false)

        video.controller.showFailure("Couldn't share your screen")
        audio.controller.showFailure("Couldn't share your screen")

        #expect(video.controller.nameCapsuleText.hasPrefix("Call with") && video.controller.titleShown)
        #expect(video.controller.statusText == "Couldn't share your screen" && video.controller.controlsShown)
        #expect(audio.controller.statusText == "Couldn't share your screen")
        #expect(audio.controller.nameCapsuleText.hasPrefix("Call with"))
        #expect(audio.controller.content.layout == .audio && video.controller.content.layout == .video)
    }

    /// A failure's words cross-fade into the status, including when the video controls were hidden: the caption's
    /// layer takes the quick fade the moment the failure shows. Fails if the words cut in outside any transition.
    @Test func aFailureCrossFadesIntoTheStatus() async throws {
        let video = makeWindow(CallFacts.test(.connected(.good), media: .video, streams: CallMediaFacts(negotiated: Self.offered, cameraTrack: true)))
        video.controller.loadViewIfNeeded()
        let overlays = ([video.controller.view] + TestViews.descendants(of: video.controller.view)).compactMap { $0 as? CallOverlayView }
        let layers = overlays.map { overlay in
            let layer = AnimationRecordingLayer()
            overlay.layer = layer
            return layer
        }
        video.controller.setControlsShown(false)
        let before = layers.compactMap { $0.added[CallOverlayView.captionFadeKey] }

        video.controller.showFailure("Couldn't share your screen")
        let after = layers.compactMap { $0.added[CallOverlayView.captionFadeKey] as? CATransition }

        #expect(before.isEmpty)
        #expect(after.count == 1, "\(after.count) caption fades over \(overlays.count) overlays")
        #expect(after.allSatisfy { $0.type == .fade && $0.duration == MotionToken.quick.seconds })
        #expect(video.controller.statusText == "Couldn't share your screen")
    }

    /// A muted microphone reads "Unmute", and pressing it asks for the microphone to send again.
    @Test func mutedMicrophoneOffersUnmuteAndAsksForSending() async throws {
        let facts = CallFacts.test(.connected(.good), microphone: .muted)
        let window = makeWindow(facts)

        let label = window.controller.button(for: .microphone)?.accessibilityLabel()
        window.controller.button(for: .microphone)?.performClick(nil)
        let requests = await window.actions.next(1)

        #expect(label == "Unmute")
        #expect(requests == [.setMute(.microphone, .unmuted, facts.room)])
    }

    /// The call panel forwards the new microphone chord to its visible control.
    @Test func reassignedMicrophoneChordUsesTheCallPanelsControl() async throws {
        let facts = CallFacts.test(.connected(.good), microphone: .muted)
        let fixture = makeWindow(facts)
        let bindings = ShortcutBindings()
        let dispatcher = ShortcutDispatcher(bindings: bindings)
        let host = CallWindowController(room: facts.room, callViewController: fixture.controller, shortcuts: dispatcher) { _ in }
        let window = try #require(host.window)
        let command = SearchCallFileShortcuts.toggleMicrophone
        let old = try #require(command.defaultKeys.first)
        let new = MenuKeyEquivalent("k", [.control, .option, .shift])
        let oldEvent = try Self.shortcutEvent(old, in: window)
        let newEvent = try Self.shortcutEvent(new, in: window)

        let assigned = bindings.set([new], for: command)
        let oldTaken = window.performKeyEquivalent(with: oldEvent)
        let newTaken = window.performKeyEquivalent(with: newEvent)
        let label = fixture.controller.button(for: .microphone)?.accessibilityLabel()
        let requests = newTaken && label == "Mute" ? await fixture.actions.next(1) : []

        #expect(assigned == .available && !oldTaken && newTaken)
        #expect(label == "Mute")
        #expect(requests == [.setMute(.microphone, .unmuted, facts.room)])
    }

    /// Reassigned call controls use their real window action and each produces its own call request.
    @Test(.serialized, arguments: [
        SearchCallFileShortcuts.toggleCamera.id, SearchCallFileShortcuts.toggleScreenShare.id,
        SearchCallFileShortcuts.endCall.id, SearchCallFileShortcuts.toggleCall.id,
    ])
    func customCallControlUsesItsWindowAction(_ id: String) async throws {
        let facts = CallFacts.test(.connected(.good), streams: CallMediaFacts(negotiated: Self.offered, cameraTrack: true))
        let fixture = makeWindow(facts)
        let bindings = ShortcutBindings()
        let shortcuts = ShortcutDispatcher(bindings: bindings)
        let host = CallWindowController(room: facts.room, callViewController: fixture.controller, shortcuts: shortcuts) { _ in }
        let window = try #require(host.window)
        let command = try #require(ShortcutRegistry.commands.first { $0.id == id })
        let changed = MenuKeyEquivalent("j", [.command, .control, .option])
        let newEvent = try Self.shortcutEvent(changed, in: window)
        let oldEvents = try command.defaultKeys.map { try Self.shortcutEvent($0, in: window) }
        let expected: RecordedAction = switch id {
        case SearchCallFileShortcuts.toggleCamera.id: .setMute(.camera, .muted, facts.room)
        case SearchCallFileShortcuts.toggleScreenShare.id: .setSharing(true, facts.room)
        default: .hangUp(facts.room)
        }

        let assigned = bindings.set([changed], for: command)
        let stale = oldEvents.contains { window.performKeyEquivalent(with: $0) }
        let enabled = shortcuts.canPerform(id)
        let taken = window.performKeyEquivalent(with: newEvent)
        let requests = enabled && taken ? await fixture.actions.next(1) : []
        bindings.set([], for: command)
        let afterClear = window.performKeyEquivalent(with: newEvent)
        bindings.set(command.defaultKeys, for: command)
        let afterReset = window.performKeyEquivalent(with: newEvent)

        #expect(assigned == .available, "\(id)")
        #expect(enabled, "\(id)")
        #expect(taken && !stale, "\(id)")
        #expect(requests == [expected], "\(id)")
        #expect(!afterClear && !afterReset && !bindings.hasOverride(for: command), "\(id)")
    }

    /// Creates a key event inside the test's call panel.
    private static func shortcutEvent(_ key: MenuKeyEquivalent, in window: NSWindow) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: key.modifiers.mask, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: key.key, charactersIgnoringModifiers: key.key,
            isARepeat: false, keyCode: 0))
    }

    /// A quick second press of the microphone or the camera, before the call's next snapshot reached the window (held
    /// here: the window gets no new content at all), reverses the first instead of repeating it: muted, the presses ask
    /// to unmute and then to mute again, and the control reads what the press before it asked for. The camera is the
    /// same. Without it, both presses asked to unmute and the microphone stayed on although the person pressed it last to
    /// mute.
    @Test func aQuickSecondPressReversesTheFirstBeforeTheSnapshotArrives() async throws {
        let facts = CallFacts.test(
            .connected(.good), microphone: .muted, streams: CallMediaFacts(negotiated: Self.offered, cameraTrack: true))
        let window = makeWindow(facts)
        let microphone = try #require(window.controller.button(for: .microphone))
        let camera = try #require(window.controller.button(for: .camera))

        microphone.performClick(nil)
        let afterFirst = microphone.accessibilityLabel()
        microphone.performClick(nil)
        let afterSecond = microphone.accessibilityLabel()
        camera.performClick(nil)
        camera.performClick(nil)
        let requests = await window.actions.next(4)

        #expect(afterFirst == "Mute")
        #expect(afterSecond == "Unmute")
        #expect(
            requests == [
                .setMute(.microphone, .unmuted, facts.room), .setMute(.microphone, .muted, facts.room),
                .setMute(.camera, .muted, facts.room), .setMute(.camera, .unmuted, facts.room),
            ])
    }

    /// New content changes the same buttons in place: a hold disables the microphone with its reason as help text,
    /// a resume enables it again, and the button object the user may have focused stays the same.
    @Test func holdDisablesTheMuteButtonWithItsReasonWithoutReplacingIt() throws {
        let window = makeWindow(.test(.connected(.good), streams: CallMediaFacts(negotiated: Self.offered, cameraTrack: true)))
        let before = window.controller.button(for: .microphone)

        window.controller.apply(
            CallWindowContent(.test(.connected(.good), streams: CallMediaFacts(hold: .local, negotiated: Self.offered, cameraTrack: true))))
        let held = window.controller.button(for: .microphone)
        let heldReading = (enabled: held?.isEnabled, help: held?.accessibilityHelp(), tooltip: held?.toolTip)
        window.controller.apply(CallWindowContent(.test(.connected(.good), streams: CallMediaFacts(negotiated: Self.offered, cameraTrack: true))))
        let after = window.controller.button(for: .microphone)

        #expect(heldReading.enabled == false)
        #expect(heldReading.help == "The call is on hold")
        #expect(heldReading.tooltip == "The call is on hold")
        #expect(after?.isEnabled == true)
        #expect(after === before)
    }

    /// Choosing Hold Call in the more menu asks for the hold, and once the call is held here the same menu offers Resume
    /// Call, which asks to resume.
    @Test func holdItemOfTheMoreMenuHoldsAndResumes() async throws {
        let window = makeWindow(.test(.connected(.good), streams: CallMediaFacts(negotiated: Self.offered, cameraTrack: true)))
        let held = CallWindowContent(.test(.connected(.good), streams: CallMediaFacts(hold: .local, negotiated: Self.offered, cameraTrack: true)))

        window.controller.button(for: .more)?.performClick(nil)
        _ = await window.menus.next()
        let chose = window.menus.choose("Hold Call")
        window.menus.close()
        let holding = chose ? await window.actions.next(1) : []
        window.controller.apply(held)
        window.controller.button(for: .more)?.performClick(nil)
        _ = await window.menus.next()
        let choseResume = window.menus.choose("Resume Call")
        window.menus.close()
        let resuming = choseResume ? await window.actions.next(1) : []

        #expect(chose && choseResume)
        #expect(holding == [.setHold(true, window.controller.content.facts.room)])
        #expect(resuming == [.setHold(false, window.controller.content.facts.room)])
    }

    /// A tone the call could not take is not dropped without a word: the window shows "Couldn't send the keypad tone",
    /// and the tones pressed after it are not sent, since without the missing digit they would enter a wrong number.
    @Test func aToneTheCallCouldNotTakeIsShownAndTheTonesAfterItAreNotSent() async throws {
        let facts = CallFacts.test(.connected(.good), streams: CallMediaFacts(negotiated: Self.offered, keypad: .available))
        let actions = RecordingActions()
        let poster = StreamingPoster()
        let controller = CallViewController(
            content: CallWindowContent(facts), actions: actions, surfaces: QuietSurfaces(),
            deviceMenu: CallDeviceMenu(listing: FixedCameras(list: []), choice: CallDeviceChoice()), menus: RecordingMenus(), labels: UserIdLabels(),
            poster: poster)
        let room = facts.room
        actions.toneOutcomes = [.taken, .notSent]
        controller.showKeypad()
        let keypad = try #require(controller.keypad)

        for tone in [DialTone.seven, .star, .zero] {
            keypad.key(for: tone)?.performClick(nil)
        }
        let sent = await actions.next(2)
        let announced = await poster.next()
        let failure = controller.failureText
        keypad.key(for: .one)?.performClick(nil)
        let next = await actions.next(1)

        #expect(sent == [.sendTone(.seven, room), .sendTone(.star, room)])
        #expect(failure == "Couldn't send the keypad tone")
        #expect(announced == "Couldn't send the keypad tone")
        #expect(next == [.sendTone(.one, room)], "the tone pressed after the refused one was sent: \(next)")
    }

    /// Tones the call took but its audio did not carry (WebRTC refused one or kept one too long) come back from the call's
    /// session as its media facts: the window says "Couldn't send the keypad tone" once, as for a tone the call could not
    /// take, a later report of the same count says nothing more, and a tone pressed after it is sent.
    @Test func tonesTheAudioDidNotCarryAreShown() async throws {
        let facts = CallFacts.test(.connected(.good), streams: CallMediaFacts(negotiated: Self.offered, keypad: .available))
        let refused = CallFacts.test(.connected(.good), streams: CallMediaFacts(negotiated: Self.offered, keypad: .available, toneRefusals: 1))
        let actions = RecordingActions()
        let poster = StreamingPoster()
        let controller = CallViewController(
            content: CallWindowContent(facts), actions: actions, surfaces: QuietSurfaces(),
            deviceMenu: CallDeviceMenu(listing: FixedCameras(list: []), choice: CallDeviceChoice()), menus: RecordingMenus(), labels: UserIdLabels(),
            poster: poster)
        let room = facts.room
        controller.showKeypad()
        let keypad = try #require(controller.keypad)
        keypad.key(for: .seven)?.performClick(nil)
        let sent = await actions.next(1)
        let before = controller.failureText

        controller.apply(CallWindowContent(refused))
        let failure = controller.failureText
        let announcedOnce = poster.pending
        controller.apply(CallWindowContent(refused))
        let announcedAfterRepeat = poster.pending
        let announced = announcedOnce > 0 ? await poster.next() : nil
        keypad.key(for: .one)?.performClick(nil)
        let next = await actions.next(1)

        #expect(sent == [.sendTone(.seven, room)])
        #expect(before == nil)
        #expect(failure == "Couldn't send the keypad tone")
        #expect(announcedOnce == 1)
        #expect(announced == "Couldn't send the keypad tone")
        #expect(announcedAfterRepeat == 1, "a second report of the same count was announced again")
        #expect(next == [.sendTone(.one, room)])
    }

    /// While the call's audio carries telephone tones the more menu offers Show Keypad after Hold Call; the keypad's keys
    /// ask for their tones in the order pressed, and the keypad closes and leaves the menu when the peer holds the call.
    @Test func keypadOfTheMoreMenuSendsTonesUntilTheCallIsHeld() async throws {
        let window = makeWindow(.test(.connected(.good), streams: CallMediaFacts(negotiated: Self.offered, keypad: .available)))
        let room = window.controller.content.facts.room

        window.controller.button(for: .more)?.performClick(nil)
        _ = await window.menus.next()
        let offered = window.menus.shown.last?.map(\.title).prefix(2)
        let chose = window.menus.choose("Show Keypad")
        window.menus.close()
        let keypad = try #require(window.controller.keypad)
        for tone in [DialTone.seven, .star, .zero] {
            keypad.key(for: tone)?.performClick(nil)
        }
        let sent = await window.actions.next(3)
        window.controller.apply(
            CallWindowContent(.test(.connected(.good), streams: CallMediaFacts(hold: .remote, negotiated: Self.offered, keypad: .available))))
        window.controller.button(for: .more)?.performClick(nil)
        _ = await window.menus.next()
        let heldTitles = window.menus.shown.last?.map(\.title) ?? []

        #expect(offered.map(Array.init) == ["Hold Call", "Show Keypad"])
        #expect(chose)
        #expect(sent == [.sendTone(.seven, room), .sendTone(.star, room), .sendTone(.zero, room)])
        #expect(keypad.key(for: .pound)?.accessibilityIdentifier() == "keypad.#")
        #expect(window.controller.keypad == nil)
        #expect(!heldTitles.contains("Show Keypad"))
    }

    /// The keypad passes the accessibility audit (DESIGN.md 3.32): every key is reached, named and has a role, in the
    /// group named Keypad. It is audited in a window of its own, as the test never puts its popover on screen.
    @Test func keypadPassesTheAccessibilityAudit() {
        let keypad = CallKeypadController { _ in }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 240, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentViewController = keypad

        window.layoutIfNeeded()
        let report = AccessibilityAudit.audit(window.contentView)
        let keys = report.elements.filter { $0.role == .button }.map(\.label)

        #expect(report.findings.isEmpty, "\(report.findings)")
        #expect(keys.count == 12, "\(keys)")
        #expect(keys.allSatisfy { !$0.isEmpty }, "\(keys)")
        window.close()
    }

    /// The media can start carrying tones a moment after the description that negotiated them was applied, with nothing
    /// reporting it (G5 on Synapse): the more menu asks the media as it opens, offers Show Keypad after Hold Call, and the
    /// keypad opens, although the last report said the audio carried no tones.
    @Test func moreOffersTheKeypadWhenTheMediaCarriesTonesSinceItsLastReport() async throws {
        let window = makeWindow(.test(.connected(.good), streams: CallMediaFacts(negotiated: Self.offered, keypad: .unavailable)))
        window.actions.keypadNow = .available

        window.controller.button(for: .more)?.performClick(nil)
        let offered = await window.menus.next().map(\.title)
        let chose = window.menus.choose("Show Keypad")

        #expect(Array(offered.prefix(2)) == ["Hold Call", "Show Keypad"], "\(offered)")
        #expect(chose)
        #expect(window.controller.keypad != nil)
    }

    /// The other way round: the last report said the audio carried tones, the media says it no longer does; the more
    /// menu offers no keypad, and Show Keypad opens nothing.
    @Test func moreNeverOffersTheKeypadWhenTheMediaCannotCarryTones() async {
        let window = makeWindow(.test(.connected(.good), streams: CallMediaFacts(negotiated: Self.offered, keypad: .available)))
        window.actions.keypadNow = .unavailable

        window.controller.button(for: .more)?.performClick(nil)
        let offered = await window.menus.next().map(\.title)
        window.controller.showKeypad()

        #expect(!offered.contains("Show Keypad"), "\(offered)")
        #expect(window.controller.keypad == nil)
    }

    @Test func escapeAfterClosingTheKeypadKeepsTheCallOpen() {
        let window = makeWindow(.test(.connected(.good), streams: CallMediaFacts(negotiated: Self.offered, keypad: .available)))
        window.controller.showKeypad()
        #expect(window.controller.keypad != nil)
        window.controller.cancelOperation(nil)
        window.controller.cancelOperation(nil)
        #expect(window.controller.keypad == nil)
    }

    /// A connected call whose audio carries no tones offers no keypad, and Show Keypad opens nothing.
    @Test func keypadIsNotOfferedWithoutTones() async {
        let window = makeWindow(.test(.connected(.good), streams: CallMediaFacts(negotiated: Self.offered)))

        window.controller.button(for: .more)?.performClick(nil)
        _ = await window.menus.next()
        window.controller.showKeypad()

        #expect(window.menus.shown.last?.contains { $0.title == "Show Keypad" } == false)
        #expect(window.controller.keypad == nil)
    }

    /// The status line follows the stage, the name shown is the other side's, a connected call reads its duration,
    /// a held one who holds it, and an ended call says how it ended: the other side ending its call because the
    /// connection failed is a failed connection, not the other person ending it, and a refusal, the other side's
    /// microphone or camera, a sleep through the call and the other side's unconfirmed identity each have their own
    /// words, the last naming the other side.
    @Test func statusLineNamesTheStageAndHowACallEnded() throws {
        let window = makeWindow(.test(.calling, media: .voice))

        let calling = window.controller.statusText
        window.controller.apply(CallWindowContent(.test(.connected(.good), media: .voice), connectedFor: .seconds(724)))
        let connected = window.controller.statusText
        window.controller.apply(
            CallWindowContent(.test(.connected(.good), media: .voice, streams: CallMediaFacts(hold: .both, negotiated: Self.offered))))
        let held = window.controller.statusText
        window.controller.apply(CallWindowContent(.test(.ended(.iceTimeout))))
        let ended = window.controller.statusText
        var endings: [String] = []
        for reason: CallEndReason in [
            .remoteHangup(.hangup(.iceTimeout)), .remoteHangup(.hangup(.iceFailed)), .remoteHangup(.hangup(.userHangup)),
            .remoteHangup(.leftRoom), .remoteHangup(.hangup(.userMediaFailed)), .signallingFailed, .signallingRefused, .asleep,
            .identityUnconfirmed,
        ] {
            window.controller.apply(CallWindowContent(.test(.ended(reason))))
            endings.append(window.controller.statusText)
        }

        #expect(calling == "Calling\u{2026}")
        #expect(connected == "12:04")
        #expect(held == "\u{2068}@alice:example.org\u{2069} put the call on hold")
        #expect(ended == "The connection failed")
        #expect(
            endings == [
                "The connection failed", "The connection failed", "The other person ended the call", "The other person ended the call",
                "The other person's microphone or camera stopped working", "Fabric could not reach the server",
                "The server didn't allow this call", "The call ended while your Mac was asleep",
                "\u{2068}@alice:example.org\u{2069}'s identity changed, so Fabric stopped the call. Make sure it's really them, then call again.",
            ])
        #expect(window.controller.nameText == "@alice:example.org")
    }

    /// Statistics are sampled only while the window is on screen: the engine is told when the window appears and
    /// when it goes away, and never about a call with no media session.
    @Test func qualitySamplingFollowsTheWindowsVisibility() throws {
        let window = makeWindow(.test(.connected(.good), session: 7))
        window.controller.loadViewIfNeeded()

        window.controller.viewDidAppear()
        window.controller.viewDidDisappear()
        let requests = window.surfaces.sampling

        #expect(requests.last == SamplingRequest(visibility: .hidden, session: MediaSessionID(7)))
        #expect(requests.contains(SamplingRequest(visibility: .visible, session: MediaSessionID(7))))
    }

    /// Choosing a camera in the device menu pins it for the next call, and the menu then shows it checked.
    @Test func choosingACameraPinsItForTheNextCall() throws {
        let choice = CallDeviceChoice()
        let first = CameraDescription(uniqueID: "cam-4", name: "Desk Camera")
        let second = CameraDescription(uniqueID: "cam-9", name: "Desk Camera")
        let menu = CallDeviceMenu(listing: FixedCameras(list: [second, first]), choice: choice)
        let second2 = L10n.callNumberedCamera(name: UserText("Desk Camera"), number: 2)
        let first1 = L10n.callNumberedCamera(name: UserText("Desk Camera"), number: 1)
        let item = menu.makeMenu().items.first { $0.title == second2 }

        if let item, let action = item.action {
            _ = NSApplication.shared.sendAction(action, to: item.target, from: item)
        }
        let reopened = menu.makeMenu().items.map { MenuEntry(title: $0.title, isChecked: $0.state == .on, isEnabled: $0.isEnabled) }

        #expect(choice.camera == .pinned(uniqueID: "cam-9"))
        #expect(reopened.first { $0.title == second2 }?.isChecked == true)
        #expect(reopened.first { $0.title == first1 }?.isChecked == false)
        #expect(reopened.first { $0.title == "System default camera" }?.isChecked == false)
    }

    /// A pinned camera that is no longer connected (C-255): the menu checks System Default, the camera the call falls
    /// back to, and says the saved camera is disconnected, so the user sees which camera applies. Fails if no item is
    /// checked, a connected camera is, or the menu says nothing of the missing one.
    @Test func aPinnedCameraThatIsGoneChecksSystemDefault() throws {
        let choice = CallDeviceChoice()
        choice.select(.pinned(uniqueID: "cam-gone"))
        let desk = CameraDescription(uniqueID: "cam-4", name: "Desk Camera")
        let menu = CallDeviceMenu(listing: FixedCameras(list: [desk]), choice: choice)

        let entries = menu.makeMenu().items.map { MenuEntry(title: $0.title, isChecked: $0.state == .on, isEnabled: $0.isEnabled) }

        #expect(entries.filter(\.isChecked).map(\.title) == ["System default camera"], "\(entries)")
        #expect(entries.contains { $0.title == L10n.callSavedCameraDisconnected() })
        #expect(choice.camera == .pinned(uniqueID: "cam-gone"), "the saved choice stays for when the camera returns")
    }
}

/// A call window and the doubles it was built over.
@MainActor
struct CallWindowFixture {
    /// The controller under test.
    let controller: CallViewController
    /// The recorded requests.
    let actions: RecordingActions
    /// The recorded engine-facing calls.
    let surfaces: QuietSurfaces
    /// The recorded menus.
    let menus: RecordingMenus
}

/// What a button says about itself to assistive technology.
struct ControlReading: Equatable {
    /// The accessibility identifier.
    let identifier: String
    /// The accessibility label.
    let label: String
    let role: NSAccessibility.Role?
    /// Whether a press does anything.
    let enabled: Bool
    let tooltip: String

    /// What `button` says about itself; a missing button reads as an empty, disabled one, which no expectation
    /// accepts.
    @MainActor
    init(reading button: NSButton?) {
        identifier = button?.accessibilityIdentifier() ?? ""
        label = button?.accessibilityLabel() ?? ""
        role = button?.accessibilityRole()
        enabled = button?.isEnabled ?? false
        tooltip = button?.toolTip ?? ""
    }

    init(identifier: String, label: String, role: NSAccessibility.Role?, enabled: Bool, tooltip: String) {
        self.identifier = identifier
        self.label = label
        self.role = role
        self.enabled = enabled
        self.tooltip = tooltip
    }
}

/// Announcements as they are made, for a test that waits for the next one instead of yielding until it comes.
@MainActor
private final class StreamingPoster: AccessibilityPosting {
    /// The announcements, as they are made.
    private let announcements: AsyncStream<String>
    /// The producing side.
    private let sink: AsyncStream<String>.Continuation
    /// Announcements made, less those taken.
    private var made = 0

    /// A poster with nothing announced.
    init() {
        (announcements, sink) = AsyncStream.makeStream(of: String.self)
    }

    /// Notifications are not followed here.
    func post(_ notification: NSAccessibility.Notification, for element: any NSAccessibilityElementProtocol) {}

    /// Passes the announcement on.
    func announce(_ text: String, priority: VoiceOverPriority, from element: any NSAccessibilityElementProtocol) {
        made += 1
        sink.yield(text)
    }

    /// The next announcement, waiting for it.
    func next() async -> String? {
        for await text in announcements {
            made -= 1
            return text
        }
        return nil
    }

    /// Announcements made and not yet taken by `next()`.
    var pending: Int {
        made
    }
}

/// A layer that keeps every animation added to it by key, as the call window's caption overlay submits its fades.
private final class AnimationRecordingLayer: CALayer {
    /// The animations added, by key.
    private(set) var added: [String: CAAnimation] = [:]

    /// Records the animation where the view submits it.
    override func add(_ anim: CAAnimation, forKey key: String?) {
        if let key {
            added[key] = anim
        }
        super.add(anim, forKey: key)
    }
}
