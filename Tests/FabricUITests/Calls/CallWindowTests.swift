import AppKit
import FabricCore
import FabricUI
import FabricVoIP
import Testing

/// The call window's controls (ES 1.6.7): every control is labelled for screen readers, carries its identifier,
/// and a press asks the call machinery for exactly the change it names.
@MainActor
@Suite(.timeLimit(.minutes(1)))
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

    /// In a connected video call the five controls exist with their spoken labels, identifiers and the button role;
    /// the four that act are enabled, and screen share, which the session machine cannot start mid-call, is labelled
    /// and disabled. Pressing mute, camera and hang up sends those three requests in order, and the device button
    /// opens the camera menu with the system default checked.
    @Test func callWindowControlsAreLabelledAndActionable() async throws {
        // Arrange
        let facts = CallFacts.test(.connected(.good))
        let cameras = [CameraDescription(uniqueID: "cam-1", name: "Studio Display Camera")]
        let window = makeWindow(facts, cameras: cameras)
        let controls = CallControl.allCases.filter { $0 != .answer && $0 != .decline }
        let buttons = controls.compactMap { window.controller.button(for: $0) }

        // Act
        let described = buttons.map(ControlReading.init(reading:))
        for control in [CallControl.microphone, .camera, .hangUp, .devices] {
            window.controller.button(for: control)?.performClick(nil)
        }
        let requests = await window.actions.next(3)

        // Assert
        #expect(buttons.count == 5)
        #expect(
            described == [
                ControlReading(identifier: "microphone", label: "Mute microphone", role: .button, enabled: true, tooltip: "Mute microphone"),
                ControlReading(identifier: "camera", label: "Turn camera off", role: .button, enabled: true, tooltip: "Turn camera off"),
                ControlReading(identifier: "screenShare", label: "Share screen", role: .button, enabled: false, tooltip: "Share screen"),
                ControlReading(identifier: "devices", label: "Call devices", role: .button, enabled: true, tooltip: "Call devices"),
                ControlReading(identifier: "hangUp", label: "Hang up", role: .button, enabled: true, tooltip: "Hang up"),
            ])
        #expect(
            requests == [
                .setMute(.microphone, .muted, facts.room), .setMute(.camera, .muted, facts.room), .hangUp(facts.room),
            ])
        #expect(
            window.menus.shown == [
                [
                    MenuEntry(title: "Camera", isChecked: false, isEnabled: false),
                    MenuEntry(title: "System default camera", isChecked: true, isEnabled: true),
                    MenuEntry(title: "Studio Display Camera", isChecked: false, isEnabled: true),
                ]
            ])
    }

    /// A muted microphone reads "Unmute microphone", and pressing it asks for the microphone to send again.
    @Test func mutedMicrophoneOffersUnmuteAndAsksForSending() async throws {
        // Arrange
        let facts = CallFacts.test(.connected(.good), microphone: .muted)
        let window = makeWindow(facts)

        // Act
        let label = window.controller.button(for: .microphone)?.accessibilityLabel()
        window.controller.button(for: .microphone)?.performClick(nil)
        let requests = await window.actions.next(1)

        // Assert
        #expect(label == "Unmute microphone")
        #expect(requests == [.setMute(.microphone, .unmuted, facts.room)])
    }

    /// New content changes the same buttons in place: a call that connects enables the mute button, and the button
    /// object the user may have focused stays the same.
    @Test func connectingEnablesTheMuteButtonWithoutReplacingIt() throws {
        // Arrange
        let window = makeWindow(.test(.calling))
        let before = window.controller.button(for: .microphone)
        let enabledBefore = before?.isEnabled

        // Act
        window.controller.apply(CallWindowContent(.test(.connected(.good))), waiting: [])
        let after = window.controller.button(for: .microphone)

        // Assert
        #expect(enabledBefore == false)
        #expect(after?.isEnabled == true)
        #expect(after === before)
    }

    /// The status line follows the stage, the name shown is the other side's, and an ended call says how it ended.
    @Test func statusLineNamesTheStageAndHowACallEnded() throws {
        // Arrange
        let window = makeWindow(.test(.calling))

        // Act
        let calling = window.controller.statusText
        window.controller.apply(CallWindowContent(.test(.connected(.degraded))), waiting: [])
        let degraded = window.controller.statusText
        window.controller.apply(CallWindowContent(.test(.ended(.iceTimeout))), waiting: [])
        let ended = window.controller.statusText

        // Assert
        #expect(calling == "Calling")
        #expect(degraded == "Connected, poor connection")
        #expect(ended == "The connection failed")
        #expect(window.controller.nameText == "@alice:example.org")
    }

    /// Statistics are sampled only while the window is on screen: the engine is told when the window appears and
    /// when it goes away, and never about a call with no media session.
    @Test func qualitySamplingFollowsTheWindowsVisibility() throws {
        // Arrange
        let window = makeWindow(.test(.connected(.good), session: 7))
        window.controller.loadViewIfNeeded()

        // Act
        window.controller.viewDidAppear()
        window.controller.viewDidDisappear()
        let requests = window.surfaces.sampling

        // Assert
        #expect(requests.last == SamplingRequest(visibility: .hidden, session: MediaSessionID(7)))
        #expect(requests.contains(SamplingRequest(visibility: .visible, session: MediaSessionID(7))))
    }

    /// Choosing a camera in the device menu pins it for the next call, and the menu then shows it checked.
    @Test func choosingACameraPinsItForTheNextCall() throws {
        // Arrange
        let choice = CallDeviceChoice()
        let menu = CallDeviceMenu(
            listing: FixedCameras(list: [CameraDescription(uniqueID: "cam-9", name: "Desk Camera")]), choice: choice)
        let item = menu.makeMenu().items.first { $0.title == "Desk Camera" }

        // Act
        if let item, let action = item.action {
            _ = NSApplication.shared.sendAction(action, to: item.target, from: item)
        }
        let reopened = menu.makeMenu().items.map { MenuEntry(title: $0.title, isChecked: $0.state == .on, isEnabled: $0.isEnabled) }

        // Assert
        #expect(choice.camera == .pinned(uniqueID: "cam-9"))
        #expect(reopened.first { $0.title == "Desk Camera" }?.isChecked == true)
        #expect(reopened.first { $0.title == "System default camera" }?.isChecked == false)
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
    /// The accessibility role.
    let role: NSAccessibility.Role?
    /// Whether a press does anything.
    let enabled: Bool
    /// The tooltip.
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

    /// A reading from its parts.
    init(identifier: String, label: String, role: NSAccessibility.Role?, enabled: Bool, tooltip: String) {
        self.identifier = identifier
        self.label = label
        self.role = role
        self.enabled = enabled
        self.tooltip = tooltip
    }
}
