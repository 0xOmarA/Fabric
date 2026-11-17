import AppKit
import FabricCore
import FabricTestTime
import FabricUI
import FabricVoIP
import Testing

/// Hold Call and Resume Call say how they ended (DESIGN.md 3.25.8): the window opened by the call surfaces over the real
/// session registry never reads "On hold" before the other side answered the hold, and a hold or resume that did not
/// work says "Couldn't put the call on hold" or "Couldn't resume the call" in the window, with the call shown as it is.
/// A failed hold resumes every track, so a window still reading "On hold" would let the other side hear someone who
/// believes they are held.
@MainActor
@Suite
struct CallHoldOutcomeTests {
    /// Hold Call whose answer never comes: while the offer waits the window reads "Putting the call on hold…" and the
    /// controls name that; when the negotiation expires the tracks are back, the window says "Couldn't put the call on
    /// hold", the status line shows the call's duration and the microphone works again. "On hold" is never shown, in
    /// the window or in the main window's call item.
    @Test func holdThatFailsSaysSoAndNeverReadsOnHold() async throws {
        // Arrange
        let held = try await HeldWindow.open(in: CallIDs.room("hold-fails"))

        // Act
        let chose = try await held.choose("Hold Call")
        let pending = try #require(await held.next { RegistryCall.purpose(of: $0) == .hold })
        let whilePending = held.reading()
        await held.expireNegotiation()
        let completed = await held.actions.completed(1)
        _ = try #require(await held.next { if case .connected = $0.phase { true } else { false } })
        let after = held.reading()

        // Assert
        #expect(chose)
        #expect(RegistryCall.purpose(of: pending) == .hold)
        #expect(whilePending.status == "Putting the call on hold\u{2026}")
        #expect(whilePending.microphoneHelp == "Putting the call on hold\u{2026}")
        #expect(whilePending.callItem != .onHold)
        #expect(completed == [.setHold(true, held.call.room)])
        #expect(after.title == "Couldn't put the call on hold")
        #expect(!after.status.localizedCaseInsensitiveContains("hold"))
        #expect(after.microphoneEnabled)
        #expect(after.callItem != .onHold)
        #expect(held.call.engine.operations == [.setHold(.hold), .setHold(.resume)])
        #expect(![whilePending.status, whilePending.title, after.status, after.title].contains("On hold"))
    }

    /// Hold Call that the other side answers reads "Putting the call on hold…" until the answer and "On hold" after it,
    /// with no failure text.
    @Test func answeredHoldReadsOnHoldOnlyOnceAnswered() async throws {
        // Arrange
        let held = try await HeldWindow.open(in: CallIDs.room("hold-answered"))
        let name = held.reading().title

        // Act
        _ = try await held.choose("Hold Call")
        _ = try #require(await held.next { RegistryCall.purpose(of: $0) == .hold })
        let whilePending = held.reading()
        await held.call.answerNegotiation()
        let completed = await held.actions.completed(1)
        _ = try #require(await held.next { if case .connected = $0.phase { true } else { false } })
        let after = held.reading()

        // Assert
        #expect(whilePending.status == "Putting the call on hold\u{2026}")
        #expect(completed == [.setHold(true, held.call.room)])
        #expect(after.status == "On hold")
        #expect(after.callItem == .onHold)
        #expect(after.title == name)
        #expect(!after.microphoneEnabled)
    }

    /// Resume Call whose answer never comes: while the offer waits the window reads "Resuming the call…"; when it
    /// expires the call stays on hold, which the window reads again, with "Couldn't resume the call".
    @Test func resumeThatFailsSaysSoAndStaysOnHold() async throws {
        // Arrange
        let held = try await HeldWindow.open(in: CallIDs.room("resume-fails"))
        _ = try await held.choose("Hold Call")
        _ = try #require(await held.next { RegistryCall.purpose(of: $0) == .hold })
        await held.call.answerNegotiation()
        _ = await held.actions.completed(1)
        _ = try #require(await held.next { if case .connected = $0.phase { true } else { false } })

        // Act
        let chose = try await held.choose("Resume Call")
        _ = try #require(await held.next { RegistryCall.purpose(of: $0) == .resume })
        let whilePending = held.reading()
        await held.expireNegotiation()
        let completed = await held.actions.completed(1)
        _ = try #require(await held.next { if case .connected = $0.phase { true } else { false } })
        let after = held.reading()

        // Assert
        #expect(chose)
        #expect(whilePending.status == "Resuming the call\u{2026}")
        #expect(completed == [.setHold(false, held.call.room)])
        #expect(after.title == "Couldn't resume the call")
        #expect(after.status == "On hold")
        #expect(!after.microphoneEnabled)
        #expect(held.call.engine.operations.last == .setHold(.hold))
    }

    /// A hold the call no longer offers by the time it is asked (the other side's change won the race) changes nothing,
    /// and the window says it did not hold; a call that ended first says nothing more, since the ended window says why.
    @Test func holdThatTheCallNoLongerOffersSaysSo() async throws {
        // Arrange
        let offered = NegotiatedControls(hold: .enabled, camera: .enabled, sharing: .enabled)
        let facts = CallFacts.test(.connected(.good), streams: CallMediaFacts(negotiated: offered))
        let refused = HoldPress(facts, answer: .unavailable)
        let ended = HoldPress(facts, answer: .failed(.callEnded))

        let name = ended.controller.nameCapsuleText

        // Act
        let refusedTitle = try await refused.holdAndRead()
        let endedTitle = try await ended.holdAndRead()

        // Assert
        #expect(refusedTitle == "Couldn't put the call on hold")
        #expect(endedTitle == name)
    }
}

/// What the call window and the main window's call item read at one moment.
private struct HeldReading: Equatable {
    /// The status line.
    let status: String
    /// The title (the name capsule), which a failure text takes for 3 s.
    let title: String
    /// Whether the microphone can be pressed.
    let microphoneEnabled: Bool
    /// The microphone's help, the reason it cannot be pressed.
    let microphoneHelp: String?
    /// What the main window's in-call item reads.
    let callItem: InCallLabel?
}

/// A connected call's window, opened by the call surfaces over the real registry, with every snapshot of the registry
/// applied as it is published.
@MainActor
private struct HeldWindow {
    /// The call.
    let call: RegistryCall
    /// The surfaces.
    let coordinator: CallSurfaceCoordinator
    /// The actions, which record each request once the registry returned from it.
    let actions: CompletingActions
    /// The menus, which the more control's menu goes to.
    let menus: RecordingMenus
    /// The registry's snapshots, in order.
    let updates: TrackedStream<CallSessionSnapshot>

    /// A voice call to Bob in `room`, connected, with its window open.
    static func open(in room: RoomId) async throws -> HeldWindow {
        let call = try await RegistryCall.connected(in: room)
        let actions = CompletingActions(RegistryCallActions(registry: call.registry, devices: CallDeviceChoice()))
        let menus = RecordingMenus()
        let dependencies = CallSurfaceDependencies(
            actions: actions, surfaces: QuietSurfaces(),
            deviceMenu: CallDeviceMenu(listing: FixedCameras(list: []), choice: CallDeviceChoice()), menus: menus,
            labels: UserIdLabels(), activity: ManualActivity(.active), display: .held)
        let coordinator = CallSurfaceCoordinator(dependencies)
        let updates = await call.registry.updates()
        for snapshot in await call.registry.sessions() {
            coordinator.apply(snapshot)
        }
        return HeldWindow(call: call, coordinator: coordinator, actions: actions, menus: menus, updates: updates)
    }

    /// The window's controller.
    var controller: CallViewController {
        get throws {
            try #require(coordinator.window(for: call.room)?.callViewController)
        }
    }

    /// Opens the more menu and chooses `title`, as a click on it does.
    func choose(_ title: String) async throws -> Bool {
        try controller.button(for: .more)?.performClick(nil)
        _ = await menus.next()
        let chose = menus.choose(title)
        menus.close()
        return chose
    }

    /// Applies the registry's snapshots to the surfaces until one `matches`, and returns it; nil when the updates end.
    func next(_ matches: (CallSessionSnapshot) -> Bool) async -> CallSessionSnapshot? {
        for await snapshot in updates {
            coordinator.apply(snapshot)
            if matches(snapshot) {
                return snapshot
            }
        }
        return nil
    }

    /// Moves the registry's clock past a negotiation's lifetime, so an unanswered offer expires and is undone.
    func expireNegotiation() async {
        await call.time.advance(by: .seconds(91))
        await call.registry.fireDueTimers()
    }

    /// What the windows read now.
    func reading() -> HeldReading {
        let controller = coordinator.window(for: call.room)?.callViewController
        let microphone = controller?.button(for: .microphone)
        return HeldReading(
            status: controller?.statusText ?? "", title: controller?.nameCapsuleText ?? "",
            microphoneEnabled: microphone?.isEnabled ?? false, microphoneHelp: microphone?.accessibilityHelp(),
            callItem: coordinator.inCallItem?.label)
    }
}

/// A call window over fixed facts whose hold answers `answer`.
@MainActor
private struct HoldPress {
    /// The controller.
    let controller: CallViewController
    /// The actions, answering every hold with the outcome given.
    let actions: RecordingActions
    /// The menus.
    let menus: RecordingMenus

    /// A window over `facts` whose hold ends with `answer`.
    init(_ facts: CallFacts, answer: MediaChangeOutcome) {
        actions = RecordingActions()
        actions.holdAnswer = answer
        menus = RecordingMenus()
        controller = CallViewController(
            content: CallWindowContent(facts), actions: actions, surfaces: QuietSurfaces(),
            deviceMenu: CallDeviceMenu(listing: FixedCameras(list: []), choice: CallDeviceChoice()), menus: menus,
            labels: UserIdLabels())
    }

    /// Chooses Hold Call, waits for the request and the window's answer to it, and returns the title.
    func holdAndRead() async throws -> String {
        controller.loadViewIfNeeded()
        controller.button(for: .more)?.performClick(nil)
        _ = await menus.next()
        try #require(menus.choose("Hold Call"))
        menus.close()
        _ = await actions.next(1)
        await controller.pressesSettled()
        return controller.nameCapsuleText
    }
}
