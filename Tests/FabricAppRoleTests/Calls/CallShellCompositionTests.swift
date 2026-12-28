import AppKit
import FabricAccount
import FabricAppRole
import FabricComponents
import FabricCore
import FabricPresentation
import FabricProtocol
import FabricRuntime
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import FabricVoIP
import Testing

/// What the main window draws for the account's calls, through the production composition and window (DESIGN.md 3.25.1
/// to 3.25.3, 3.25.6): the call window's Share My Screen opening the system's picker, the in-call item following the
/// call on the scene's clock, the docked call bar while the call window is hidden, the ring mirror at the foot of the
/// list pane, and the header's Join under the answering fact. The scene's scripted engine and picker stand in for WebRTC and
/// `SCContentSharingPicker`; no device is opened and nothing asks for access.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct CallShellCompositionTests {
    /// The call window's Share My Screen in a connected version 1 call whose peer describes its streams shows the system's
    /// picker: closing it changes nothing, and choosing a window adds it as the call's `m.screenshare` stream.
    @Test func shareMyScreenInTheCallWindowShowsThePickerAndShares() async throws {
        let open = try await OpenWindow.launch(rooms: 1)
        let calls = open.session.calls
        let room = open.rooms[0]
        let engine = open.scene.callMedia.engine
        let picker = open.scene.callMedia.picker
        try await Self.connect(in: open)
        await open.scene.settle { calls.coordinator.window(for: room)?.callViewController.content.state(of: .screenShare)?.isEnabled == true }
        let control = try #require(calls.coordinator.window(for: room)?.callViewController.button(for: .screenShare))
        picker.choice = nil

        control.performClick(nil)
        await open.scene.settle { picker.shown == 1 }
        let afterCancel = engine.addedVideos
        picker.choice = "window-7"
        control.performClick(nil)
        await open.scene.settle { !engine.addedVideos.isEmpty }
        let added = engine.addedVideos
        await calls.registry.hangUp(in: room)
        await open.close()

        #expect(afterCancel.isEmpty)
        #expect(picker.shown == 2)
        #expect(added == [AddedVideo(stream: LocalStream.screenShareID, source: .screen(ScreenShareSelection(contentID: "window-7")))])
    }

    /// A share in the call window that fails says so (3.25.5, 3.25.6): with the picker unable to show, and with the
    /// chosen window's capture failing, the audio status line reads "Couldn't share your screen" for 3 s on the scene's
    /// clock, then its call duration again; VoiceOver hears each failure once through the window's poster; no alert is asked
    /// for, and the control is enabled again. The failure text comes as the share ends and the control's availability
    /// follows the call's negotiation, which reports apart from it, so the wait after the second share covers both. After
    /// the second share the failure is read where the layout then up draws it, the status line in the audio layout and the
    /// title in any other (UNSTABLE-6: which layout is up then varies with timing, and the words must show in either).
    @Test func failedShareSaysCouldntShareYourScreen() async throws {
        let open = try await OpenWindow.launch(rooms: 1)
        let calls = open.session.calls
        let room = open.rooms[0]
        let picker = open.scene.callMedia.picker
        try await Self.connect(in: open)
        await open.scene.settle { calls.coordinator.window(for: room)?.callViewController.content.state(of: .screenShare)?.isEnabled == true }
        let controller = try #require(calls.coordinator.window(for: room)?.callViewController)
        let control = try #require(controller.button(for: .screenShare))
        let alerts = try #require(calls.coordinator.alerts as? RecordedCallAlerts)
        picker.unavailable = true

        control.performClick(nil)
        await open.scene.settle { controller.failureText != nil }
        let unavailable = controller.statusText
        let firstSpoken = open.scene.announcements.spoken.filter { $0 == "Couldn't share your screen" }.count
        picker.unavailable = false
        await open.scene.time.advance(by: .seconds(3))
        await open.scene.settle { controller.failureText == nil }
        let afterThree = controller.statusText
        control.performClick(nil)
        let enabledAgain = { controller.content.state(of: .screenShare)?.isEnabled == true && control.isEnabled }
        await open.scene.settle { controller.failureText != nil && enabledAgain() }
        let captureFailed = (
            text: controller.statusText, layout: controller.content.layout,
            enabled: enabledAgain())
        let spoken = open.scene.announcements.spoken.filter { $0 == "Couldn't share your screen" }.count
        await calls.registry.hangUp(in: room)
        await open.close()

        #expect(unavailable == "Couldn't share your screen")
        #expect(firstSpoken == 1 && spoken == 2)
        #expect(afterThree != unavailable && afterThree.contains(":"))
        #expect(captureFailed.text == "Couldn't share your screen", "\(captureFailed.layout)")
        #expect(captureFailed.enabled)
        #expect(alerts.screenAccessRefusals == 0)
    }

    /// When the system's privacy setting refuses the capture (ScreenCaptureKit's user-declined error), the call window
    /// asks for the System Settings alert once and shows no failure text (3.25.6); the call goes on as it was.
    @Test func refusedScreenCaptureShowsSystemSettingsAlert() async throws {
        let open = try await OpenWindow.launch(rooms: 1)
        let calls = open.session.calls
        let room = open.rooms[0]
        try await Self.connect(in: open)
        await open.scene.settle { calls.coordinator.window(for: room)?.callViewController.content.state(of: .screenShare)?.isEnabled == true }
        let controller = try #require(calls.coordinator.window(for: room)?.callViewController)
        let control = try #require(controller.button(for: .screenShare))
        let alerts = try #require(calls.coordinator.alerts as? RecordedCallAlerts)
        open.scene.callMedia.engine.screenRefusal = .permissionDenied(.screen)

        control.performClick(nil)
        await open.scene.settle { alerts.screenAccessRefusals == 1 && controller.shareProgress == nil }
        let failure = controller.failureText
        let live = calls.live[room] != nil
        await calls.registry.hangUp(in: room)
        await open.close()

        #expect(alerts.screenAccessRefusals == 1)
        #expect(failure == nil)
        #expect(live)
    }

    /// Conversation › Share My Screen… is enabled in a one-to-one conversation with no call and places a call sharing
    /// the picked window (3.25.6, CR-W14-24). Before the invite, a picker that cannot be shown tells the user "Couldn't
    /// share your screen" and the privacy setting's refusal asks to open System Settings; neither places a call, and a
    /// closed picker asks nothing. The refused attempt's call record leaves on its own turn after the prompt, so whether
    /// a call stays placed is read once the scene is at rest.
    @Test func shareMyScreenPlacesACallSharingThePickedWindow() async throws {
        let open = try await OpenWindow.launch(rooms: 1)
        let calls = open.session.calls
        let room = open.rooms[0]
        let picker = open.scene.callMedia.picker
        let engine = open.scene.callMedia.engine
        let prompts = open.scene.prompts
        open.session.open(room, origin: .keyboard)
        await open.scene.settle { open.window.canPerform(.shareMyScreen) }
        prompts.confirmation = .cancelled

        picker.choice = nil
        open.window.perform(.shareMyScreen)
        await open.scene.settle { picker.shown == 1 }
        picker.unavailable = true
        open.window.perform(.shareMyScreen)
        await open.scene.settle { prompts.informations.count == 1 }
        picker.unavailable = false
        picker.choice = "window-3"
        engine.prepareRefusal = .permissionDenied(.screen)
        open.window.perform(.shareMyScreen)
        await open.scene.settle { prompts.confirmations.count == 1 }
        _ = await open.scene.rest()
        let placedBeforeShare = calls.live[room] != nil
        engine.prepareRefusal = nil
        open.window.perform(.shareMyScreen)
        await open.scene.settle { calls.live[room] != nil }
        let plan = engine.plans.last
        await calls.registry.hangUp(in: room)
        await open.close()

        #expect(prompts.informations == ["Couldn't open the screen picker"])
        #expect(prompts.confirmations.map(\.message) == ["Fabric can't share your screen"])
        #expect(prompts.confirmations.map(\.confirmTitle) == ["Open System Settings"])
        #expect(!placedBeforeShare)
        #expect(plan == CapturePlan(audio: .microphone, video: .screen(ScreenShareSelection(contentID: "window-3"))))
    }

    /// The call window's camera menu lists the cameras of the window's capture parts (the scene's fixed Mac,
    /// `InterfaceParts.capture`) after Default, never the Mac the test runs on, and choosing one pins that camera by its
    /// identifier for the next call (ES 1.6.7). The call window opens once the room's facts are read, which can come
    /// after the call connects, so the test waits for the window itself.
    @Test func callWindowsCameraMenuListsTheWindowsCaptureParts() async throws {
        let open = try await OpenWindow.launch(rooms: 1)
        let calls = open.session.calls
        let room = open.rooms[0]
        try await Self.connect(in: open)
        await open.scene.settle { calls.coordinator.window(for: room) != nil }
        let controller = try #require(calls.coordinator.window(for: room)?.callViewController)

        let menu = controller.makeMoreMenu()
        let titles = menu.items.map(\.title)
        let first = try #require(menu.items.firstIndex { $0.title == SceneCapture.cameras[0].name })
        menu.performActionForItem(at: first)
        let chosen = calls.devices.camera
        let kept = open.scene.preferences.pinnedCamera
        await calls.registry.hangUp(in: room)
        await open.close()

        #expect(Array(titles.suffix(3)) == ["System default camera"] + SceneCapture.cameras.map(\.name), "\(titles)")
        #expect(chosen == .pinned(uniqueID: SceneCapture.cameras[0].uniqueID))
        #expect(kept == SceneCapture.cameras[0].uniqueID)
    }

    /// The privacy setting's refusal of a share asks to open System Settings, and Open System Settings goes to the
    /// window's settings opener for Screen & System Audio Recording, recorded here, never to System Settings on the Mac.
    @Test func refusedShareOpensScreenRecordingThroughTheWindowsOpener() async throws {
        let open = try await OpenWindow.launch(rooms: 1)
        let room = open.rooms[0]
        let picker = open.scene.callMedia.picker
        let engine = open.scene.callMedia.engine
        let prompts = open.scene.prompts
        open.session.open(room, origin: .keyboard)
        await open.scene.settle { open.window.canPerform(.shareMyScreen) }
        prompts.confirmation = .confirmed
        picker.choice = "window-3"
        engine.prepareRefusal = .permissionDenied(.screen)

        open.window.perform(.shareMyScreen)
        await open.scene.settle { prompts.confirmations.count == 1 }
        _ = await open.scene.rest()
        let opened = open.scene.systemSettings.opened
        await open.close()

        #expect(prompts.confirmations.map(\.confirmTitle) == ["Open System Settings"])
        #expect(opened == [.screenRecordingPrivacy])
    }

    /// The docked bar's presses follow the account the window shows (3.25.2): when the window draws the bar again for
    /// another account's call (an account switch with each account's call window hidden), its Leave and Show Call Window
    /// go to the presses handed with the new content, never to the account that first showed it.
    @Test func callCapsulePressesFollowTheShownAccount() async throws {
        let open = try await OpenWindow.launch(rooms: 1)
        let window = open.window
        let room = open.rooms[0]
        var first: [CallControl] = []
        var second: [CallControl] = []
        let ava = CallCapsuleContent(room: room, name: UserText("Ava Chen"), duration: "1:02", status: "Mic on", sharing: false)
        let ben = CallCapsuleContent(room: room, name: UserText("Ben Ortiz"), duration: "0:12", status: "Mic muted", sharing: true)
        window.showCallBar(ava) { first.append($0) }

        window.showCallBar(ben) { second.append($0) }
        let bar = window.shell.dockBar as? CallCapsuleView
        bar?.endButton.performClick(nil)
        bar?.showWindowButton.performClick(nil)
        bar?.stopButton.performClick(nil)
        window.showCallBar(ben) { first.append($0) }
        bar?.endButton.performClick(nil)
        let title = bar?.title.stringValue
        window.showCallBar(nil) { _ in }
        let after = window.shell.dockBar
        await open.close()

        #expect(second == [.hangUp, .more, .screenShare])
        #expect(first == [.hangUp])
        #expect(title == "Call with \u{2068}Ben Ortiz\u{2069}")
        #expect(after == nil)
    }

    @Test func aDockedCallFollowsAnAccountSwitchWithoutRevealingThePeer() async throws {
        let open = try await WindowAccountSwitchTests.launch()
        let window = open.window
        let calls = open.session.calls
        let room = open.rooms[0]
        await calls.registry.receive(try Self.aliceInvite(), in: room, age: .unknown(.notReportedByServer), sinceReceipt: .zero, joinRule: .notPublic)
        await open.scene.settle { calls.coordinator.ringPanel(for: room) != nil }
        try await Self.answerAndConnect(in: open)
        try #require(calls.coordinator.window(for: room)).close()
        await open.scene.settle { window.shell.dockBar != nil }
        try await WindowAccountSwitchTests.choose(AppScene.secondAccount, in: open)
        let bar = try #require(window.shell.dockBar as? CallCapsuleView)
        #expect(bar.title.stringValue == "Call on another account")
        #expect(bar.accessibilityLabel()?.contains("Call on another account") == true)
        #expect(bar.showWindowButton.toolTip == "Show Call Window · Call on another account")
        let shell = try #require(window.window as? ShellWindow)
        let mute = try ComposerFocusRealWindowTests.key(" ", shell, modifiers: [.command, .shift], code: 49)
        try #require(shell.takesRegisteredShortcut(mute))
        await open.scene.settle { bar.status.stringValue == "Mic muted" }
        #expect(calls.coordinator.window(for: room) == nil)
        #expect(window.session?.surface.key == AppScene.secondAccount)
        bar.endButton.performClick(nil)
        await open.scene.settle { calls.live[room] == nil && window.shell.dockBar == nil }
        #expect(window.session?.surface.key == AppScene.secondAccount)
        await open.close()
    }

    /// The toolbar draws nothing for a call, as Slack's title bar carries nothing for a huddle (`huddles/038`,
    /// `huddles/031`): while Alice's call rings for the user, connects and runs, the toolbar holds its band alone; and
    /// while the duration ticks on the scene's clock, which redraws the call's status each second, the toolbar is never
    /// rebuilt, so no tick walks the window's views or lays the window out. The call's status still follows the clock.
    @Test func toolbarDrawsNothingWhileACallTicks() async throws {
        let open = try await OpenWindow.launch(rooms: 1)
        let calls = open.session.calls
        let room = open.rooms[0]
        let toolbar = open.window.toolbar
        open.session.open(room, origin: .keyboard)
        await open.scene.settle { open.window.header.content?.call == .menu(.enabled) }

        await calls.registry.receive(try Self.aliceInvite(), in: room, age: .unknown(.notReportedByServer), sinceReceipt: .zero, joinRule: .notPublic)
        await open.scene.settle { calls.coordinator.inCallItem?.label == .join }
        let ringing = toolbar.currentIdentifiers
        try await Self.answerAndConnect(in: open)
        await open.scene.settle { calls.coordinator.inCallItem?.label == .duration(.zero) }
        let connected = toolbar.currentIdentifiers
        let rebuildsAtConnection = toolbar.rebuilds
        await open.scene.time.advance(by: .seconds(5))
        let afterTicks = (status: calls.coordinator.inCallItem?.title, rebuilds: toolbar.rebuilds, items: toolbar.currentIdentifiers)
        await calls.registry.hangUp(in: room)
        await open.scene.settle { calls.coordinator.inCallItem == nil }
        await open.close()

        #expect(ringing == [MainToolbar.bandItem])
        #expect(connected == [MainToolbar.bandItem])
        #expect(afterTicks.status == "0:05")
        #expect(afterTicks.rebuilds == rebuildsAtConnection, "the toolbar was rebuilt \(afterTicks.rebuilds - rebuildsAtConnection) times in 5 ticks")
        #expect(afterTicks.items == [MainToolbar.bandItem])
    }

    /// Closing the call window shows Slack's docked call bar along the window's foot: the window's full width, 56 pt
    /// high, under the rail, the list pane and the cards, which stop above it; it fades in over `quick` while the split
    /// view makes room over `standard`, and the call goes on. Like Slack's bar it has no microphone; Show Call Window
    /// brings the window back and takes the bar away; minimising the window shows it again; Window › Call Window brings
    /// the window back; and Leave ends the call. It is absent while the call rings for the user and after the call ends.
    @Test func callCapsuleShowsWhileTheCallWindowIsHidden() async throws {
        let open = try await OpenWindow.launch(rooms: 1)
        let calls = open.session.calls
        let room = open.rooms[0]
        let window = open.window
        open.session.open(room, origin: .keyboard)
        await calls.registry.receive(try Self.aliceInvite(), in: room, age: .unknown(.notReportedByServer), sinceReceipt: .zero, joinRule: .notPublic)
        await open.scene.settle { calls.coordinator.ringPanel(for: room) != nil }
        let whileRinging = window.shell.dockBar == nil && calls.coordinator.capsule == nil
        try await Self.answerAndConnect(in: open)
        await open.scene.settle { calls.coordinator.window(for: room) != nil }
        let whileShown = window.shell.dockBar == nil

        calls.coordinator.window(for: room)?.close()
        await open.scene.settle { window.shell.dockBar is CallCapsuleView }
        let bar = try #require(window.shell.dockBar as? CallCapsuleView)
        window.shell.view.layoutSubtreeIfNeeded()
        let field = window.shell.field.bounds
        let placed = (frame: bar.frame, split: window.shell.split.view.frame, rail: window.shell.rail.frame)
        let motion = (fade: bar.layer?.animation(forKey: "opacity")?.duration, move: window.shell.split.view.layer?.animation(forKey: "bounds")?.duration)
        let reduced = window.shell.options.options.motion == .reduced
        let goesOn = calls.live[room] != nil
        let barControls = bar.subviews.compactMap { ($0 as? NSButton)?.identifier?.rawValue }
        bar.showWindowButton.performClick(nil)
        await open.scene.settle { window.shell.dockBar == nil }
        let back = calls.coordinator.window(for: room) != nil
        calls.coordinator.window(for: room)?.windowDidMiniaturize(Notification(name: NSWindow.didMiniaturizeNotification))
        await open.scene.settle { window.shell.dockBar is CallCapsuleView }
        window.perform(.showCallWindow)
        await open.scene.settle { window.shell.dockBar == nil }
        calls.coordinator.window(for: room)?.close()
        await open.scene.settle { window.shell.dockBar is CallCapsuleView }
        (window.shell.dockBar as? CallCapsuleView)?.endButton.performClick(nil)
        await open.scene.settle { calls.live[room] == nil && window.shell.dockBar == nil }
        let afterEnd = calls.coordinator.capsule
        await open.close()

        #expect(whileRinging && whileShown)
        #expect(placed.frame == CGRect(x: 0, y: field.height - 56, width: field.width, height: 56))
        #expect(placed.split.maxY <= placed.frame.minY && placed.rail.maxY <= placed.frame.minY)
        #expect(motion.fade == MotionToken.quick.seconds)
        #expect(motion.move == (reduced ? nil : MotionToken.standard.seconds))
        #expect(goesOn)
        #expect(back)
        #expect(!barControls.contains(CallControl.microphone.rawValue), "\(barControls)")
        #expect(afterEnd == nil)
    }

    /// While Fabric is active, a ring's mirror is placed over this window at the foot of the list pane: 8 pt after the
    /// rail (x 78) and 8 pt above the footer's lines (here the first sync's "Loading rooms…", the scene holding the
    /// sync), or above the list pane's bottom edge while the footer shows none, as a panel the main window hosts; when
    /// the footer gains a line (the login item awaiting approval, a tier-2 line on top) the mirror is placed again, 8 pt
    /// above the footer's lines. The mirror is placed again on a later turn, once the footer's new lines are laid out,
    /// so the test waits for the place it asserts, not for the lines.
    @Test func ringMirrorSitsAtTheFootOfTheListPane() async throws {
        let open = try await OpenWindow.launch(rooms: 1)
        let board = try #require(open.composition.process?.environment.board)
        let calls = open.session.calls
        let room = open.rooms[0]
        let window = try #require(open.window.window)
        let footer = open.window.windowHealth.footer

        await calls.registry.receive(try Self.aliceInvite(), in: room, age: .unknown(.notReportedByServer), sinceReceipt: .zero, joinRule: .notPublic)
        await open.scene.settle { calls.coordinator.ringPanel(for: room) != nil }
        let panel = try #require(calls.coordinator.ringPanel(for: room))
        let origin = window.convertPoint(fromScreen: panel.panel.frame.origin)
        let lines = footer.lines.count
        let list = open.window.shell.split.view.convert(open.window.shell.split.view.bounds, to: nil)
        let top = lines > 0 ? footer.convert(footer.bounds, to: nil).maxY : list.minY
        await board.report(.problem(.loginItemNeedsApproval), from: .poster, account: open.account.key)
        await open.scene.settle { open.session.health.lastRead == .degraded(.loginItemNeedsApproval) }
        await open.scene.time.advance(by: DeliveryNoticeHold.settle)
        await open.scene.settle {
            footer.lines.count > lines && window.convertPoint(fromScreen: panel.panel.frame.origin).y == footer.convert(footer.bounds, to: nil).maxY + 8
        }
        let moved = window.convertPoint(fromScreen: panel.panel.frame.origin)
        let movedTop = footer.convert(footer.bounds, to: nil).maxY
        let movedLines = footer.lines.count
        await calls.registry.hangUp(in: room)
        await open.close()

        #expect(panel.host === window)
        #expect(origin.x == 78)
        #expect(origin.y == top + 8)
        #expect(movedLines > lines && movedTop > top)
        #expect(moved.y == movedTop + 8)
        #expect(panel.panel.frame.size == RingMirrorView.size)
    }

    /// The footer's new height reaches the window after the change of its lines was drawn (AppKit lays the list pane's
    /// accessory out on its own pass, and a line can rewrap there): the ring mirror is placed again 8 pt above the
    /// footer's new top line, not left over it. The footer's lines are changed here (one row to two, or two to one)
    /// without the health refresh that places the mirror, so only the footer's height reaching the window can move it.
    @Test func ringMirrorFollowsTheFootersHeightWhenItArrivesLater() async throws {
        let open = try await OpenWindow.launch(rooms: 1)
        let board = try #require(open.composition.process?.environment.board)
        let calls = open.session.calls
        let room = open.rooms[0]
        let window = try #require(open.window.window)
        let footer = open.window.windowHealth.footer
        await calls.registry.receive(try Self.aliceInvite(), in: room, age: .unknown(.notReportedByServer), sinceReceipt: .zero, joinRule: .notPublic)
        await open.scene.settle { calls.coordinator.ringPanel(for: room) != nil }
        let panel = try #require(calls.coordinator.ringPanel(for: room))
        await board.report(.problem(.loginItemNeedsApproval), from: .poster, account: open.account.key)
        await open.scene.settle { open.session.health.lastRead == .degraded(.loginItemNeedsApproval) }
        await open.scene.time.advance(by: DeliveryNoticeHold.settle)
        await open.scene.settle { !footer.lines.isEmpty }
        open.window.shell.view.layoutSubtreeIfNeeded()
        let before = footer.convert(footer.bounds, to: nil).maxY

        let first = try #require(footer.lines.first)
        let other = footer.lines.count >= 2 ? [first] : [first, first]

        footer.show(other)
        open.window.shell.view.layoutSubtreeIfNeeded()
        let changed = footer.convert(footer.bounds, to: nil).maxY
        await open.scene.settle { window.convertPoint(fromScreen: panel.panel.frame.origin).y == footer.convert(footer.bounds, to: nil).maxY + 8 }
        let placed = window.convertPoint(fromScreen: panel.panel.frame.origin).y
        let top = footer.convert(footer.bounds, to: nil).maxY
        await calls.registry.hangUp(in: room)
        await open.close()

        #expect(changed != before, "the footer's height changed: \(before) to \(changed)")
        #expect(placed == top + 8)
    }

    /// The footer is hidden while its lines change, then shown again, as AppKit shows a footer on its own pass after the
    /// placements its lines and height asked for have run: every one of those found the footer hidden and put the mirror
    /// at the pane's foot. Once the footer is shown, the mirror sits 8 pt above its top line, placed again by the
    /// footer's own report that it was shown.
    @Test func ringMirrorFollowsAFooterShownAfterItsLinesChanged() async throws {
        let open = try await OpenWindow.launch(rooms: 1)
        let board = try #require(open.composition.process?.environment.board)
        let calls = open.session.calls
        let room = open.rooms[0]
        let window = try #require(open.window.window)
        let footer = open.window.windowHealth.footer
        let pane = open.window.shell.split.view
        let mirrorY = { calls.coordinator.ringPanel(for: room).map { window.convertPoint(fromScreen: $0.panel.frame.origin).y } }
        let footerTop = { footer.convert(footer.bounds, to: nil).maxY }
        let paneFoot = { pane.convert(pane.bounds, to: nil).minY }
        await calls.registry.receive(try Self.aliceInvite(), in: room, age: .unknown(.notReportedByServer), sinceReceipt: .zero, joinRule: .notPublic)
        await board.report(.problem(.loginItemNeedsApproval), from: .poster, account: open.account.key)
        await open.scene.settle { open.session.health.lastRead == .degraded(.loginItemNeedsApproval) }
        await open.scene.time.advance(by: DeliveryNoticeHold.settle)
        await open.scene.settle { !footer.lines.isEmpty && mirrorY() == footerTop() + 8 }
        footer.isHidden = true
        footer.show(footer.lines + footer.lines)
        window.layoutIfNeeded()
        await open.scene.settle { mirrorY() == paneFoot() + 8 }
        let whileHidden = mirrorY()

        footer.isHidden = false
        window.layoutIfNeeded()
        await open.scene.settle { mirrorY() == footerTop() + 8 }
        let after = (mirror: mirrorY(), top: footerTop(), foot: paneFoot())
        await calls.registry.hangUp(in: room)
        await open.close()

        #expect(whileHidden == after.foot + 8)
        #expect(after.top > after.foot)
        #expect(after.mirror == after.top + 8)
    }

    /// In a right-to-left language the rail runs along the window's right edge and the list pane lies to its left, so
    /// the ring mirror's leading edge, 8 pt after the rail, is its right edge 8 pt before the rail's left edge: the
    /// whole mirror lies over the list pane, inside the window, never past the window's right edge. Here the views are
    /// given the direction after the window was built, while the application stays left to right; a window launched
    /// right to left, the application's direction with it, is checked in a process of its own by
    /// `ShellRightToLeftRenders.ringMirrorSitsOverTheListPaneInAWindowLaunchedRightToLeft`.
    @Test func ringMirrorSitsAtTheFootOfTheListPaneRightToLeft() async throws {
        let open = try await OpenWindow.launch(rooms: 1)
        let calls = open.session.calls
        let room = open.rooms[0]
        let window = try #require(open.window.window)
        let field = try #require(window.contentView)
        WindowShellTests.give(.rightToLeft, to: field)
        window.layoutIfNeeded()
        open.window.shell.view.layoutSubtreeIfNeeded()

        await calls.registry.receive(try Self.aliceInvite(), in: room, age: .unknown(.notReportedByServer), sinceReceipt: .zero, joinRule: .notPublic)
        await open.scene.settle { calls.coordinator.ringPanel(for: room) != nil }
        let panel = try #require(calls.coordinator.ringPanel(for: room))
        let origin = window.convertPoint(fromScreen: panel.panel.frame.origin)
        let mirror = CGRect(origin: origin, size: panel.panel.frame.size)
        let rail = open.window.shell.rail.convert(open.window.shell.rail.bounds, to: nil)
        let list = open.window.split.listItem.viewController.view.convert(open.window.split.listItem.viewController.view.bounds, to: nil)
        let content = try #require(window.contentView).bounds
        await calls.registry.hangUp(in: room)
        await open.close()

        #expect(panel.host === window)
        #expect(abs(rail.maxX - content.maxX) < 0.5, "\(rail) \(content)")
        #expect(mirror.maxX == rail.minX - 8, "\(mirror) \(rail)")
        #expect(mirror.minX >= list.minX && mirror.maxX <= list.maxX, "\(mirror) \(list)")
        #expect(mirror.minX >= 0 && mirror.maxX <= content.maxX, "\(mirror) \(content)")
    }

    /// The ring mirror follows the main window while the call rings (3.25.3): when the window is minimised, leaves the
    /// active Space or closes, it leaves the window for the screen's corner instead of going with it; when the window
    /// comes back it returns to the foot of the list pane, also with the list pane collapsed. Each move comes from the
    /// window's own delegate callbacks.
    @Test func ringMirrorFollowsTheMainWindow() async throws {
        let open = try await OpenWindow.launch(rooms: 1)
        let calls = open.session.calls
        let room = open.rooms[0]
        let controller = open.window
        let window = try #require(controller.window)
        let router = controller.router
        let note = { (name: Notification.Name) in Notification(name: name, object: window) }
        await calls.registry.receive(try Self.aliceInvite(), in: room, age: .unknown(.notReportedByServer), sinceReceipt: .zero, joinRule: .notPublic)
        await open.scene.settle { calls.coordinator.ringPanel(for: room) != nil }
        let panel = try #require(calls.coordinator.ringPanel(for: room))
        let atFirst = panel.host === window

        controller.presence = { MainWindowPresence(minimised: true, shownOnActiveSpace: true) }
        router.windowDidMiniaturize(note(NSWindow.didMiniaturizeNotification))
        let minimised = panel.host
        controller.presence = { MainWindowPresence(minimised: false, shownOnActiveSpace: true) }
        router.windowDidDeminiaturize(note(NSWindow.didDeminiaturizeNotification))
        let deminiaturised = panel.host === window
        controller.presence = { MainWindowPresence(minimised: false, shownOnActiveSpace: false) }
        router.windowDidChangeOcclusionState(note(NSWindow.didChangeOcclusionStateNotification))
        let otherSpace = panel.host
        controller.presence = { MainWindowPresence(minimised: false, shownOnActiveSpace: true) }
        router.windowDidChangeOcclusionState(note(NSWindow.didChangeOcclusionStateNotification))
        let activeSpace = panel.host === window
        router.windowWillClose(note(NSWindow.willCloseNotification))
        let whileClosed = panel.host
        controller.split.listItem.isCollapsed = true
        router.windowDidDeminiaturize(note(NSWindow.didDeminiaturizeNotification))
        let collapsed = (host: panel.host === window, origin: window.convertPoint(fromScreen: panel.panel.frame.origin))
        controller.split.listItem.isCollapsed = false
        await calls.registry.hangUp(in: room)
        await open.close()

        #expect(atFirst)
        #expect(minimised == nil)
        #expect(deminiaturised)
        #expect(otherSpace == nil)
        #expect(activeSpace)
        #expect(whileClosed == nil)
        #expect(collapsed.host && collapsed.origin.x == 78)
    }

    /// The ring mirror shows only while Fabric is active (3.25.3): it leaves when another application becomes active and
    /// returns while the call still rings when Fabric is active again; an invite Fabric does not ring for (one in a
    /// public room) never shows it.
    @Test func ringMirrorShowsOnlyWhileFabricIsActive() async throws {
        let open = try await OpenWindow.launch(rooms: 2)
        let calls = open.session.calls
        let room = open.rooms[0]
        let ignored = open.rooms[1]
        let activity = open.scene.activity

        await calls.registry.receive(try Self.aliceInvite(), in: room, age: .unknown(.notReportedByServer), sinceReceipt: .zero, joinRule: .notPublic)
        await open.scene.settle { calls.coordinator.ringPanel(for: room) != nil }
        activity.set(.inactive)
        let inactive = calls.coordinator.ringPanel(for: room)
        activity.set(.active)
        let returned = calls.coordinator.ringPanel(for: room) != nil
        await calls.registry.receive(
            try Self.aliceInvite(call: "public-call"), in: ignored, age: .unknown(.notReportedByServer), sinceReceipt: .zero, joinRule: .public)
        await open.scene.settle { calls.coordinator.ringPanel(for: room) != nil }
        let ignoredPanel = calls.coordinator.ringPanel(for: ignored)
        await calls.registry.hangUp(in: room)
        await open.close()

        #expect(inactive == nil)
        #expect(returned)
        #expect(ignoredPanel == nil)
    }

    /// Invitations from different accounts share one list-pane anchor, with the shown account's invitation first.
    @Test func ringMirrorOfAnotherAccountSitsAtTheListPanesFoot() async throws {
        let open = try await WindowAccountSwitchTests.launch()
        let window = try #require(open.window.window)
        try await WindowAccountSwitchTests.choose(AppScene.secondAccount, in: open)
        try await WindowAccountSwitchTests.choose(open.account.key, in: open)
        let second = try #require(open.window.openedSessions().first { $0.surface.key == AppScene.secondAccount })
        let room = WindowAccountSwitchTests.others[0]
        let first = open.session.calls
        let ownRoom = try #require(open.rooms.first)

        await second.calls.registry.receive(try Self.aliceInvite(), in: room, age: .unknown(.notReportedByServer), sinceReceipt: .zero, joinRule: .notPublic)
        await open.scene.settle { second.calls.coordinator.ringPanel(for: room) != nil }
        let panel = try #require(second.calls.coordinator.ringPanel(for: room))
        let origin = window.convertPoint(fromScreen: panel.panel.frame.origin)
        let shown = open.window.session?.surface.key
        await first.registry.receive(try Self.aliceInvite(), in: ownRoom, age: .unknown(.notReportedByServer), sinceReceipt: .zero, joinRule: .notPublic)
        await open.scene.settle { first.coordinator.ringPanel(for: ownRoom) != nil }
        let own = try #require(first.coordinator.ringPanel(for: ownRoom)?.panel.frame)
        let other = panel.panel.frame
        let sameAnchor = window.convertPoint(fromScreen: own.origin) == origin
        await first.registry.hangUp(in: ownRoom)
        await second.calls.registry.hangUp(in: room)
        await open.close()

        #expect(shown == open.account.key)
        #expect(panel.host === window)
        #expect(origin.x == 78)
        #expect(sameAnchor)
        let sameColumn = other.minX == own.minX && other.minY - own.maxY == 8
        let nextColumn = other.minY == own.minY && other.minX - own.maxX == 8
        #expect(sameColumn || nextColumn, "the two 244 pt invitations keep their 8 pt gap: \(own), \(other)")
    }

    /// Where the room's power levels refuse the user `m.call.answer`, the shown conversation's header does not offer Join
    /// for Alice's ringing call, as the ring mirror draws Decline alone: the ready button with both segments disabled,
    /// or no button where the levels refuse the invite too; the toolbar holds its band alone.
    @Test(arguments: [AnswerRefusingRoom.answerOnly, .answerAndInvite])
    func headerJoinFollowsTheAnsweringFact(_ refusing: AnswerRefusingRoom) async throws {
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [refusing.levels]])
        let calls = open.session.calls
        let room = open.rooms[0]
        open.session.open(room, origin: .keyboard)
        await open.scene.settle { open.window.shownFacts != nil }

        await calls.registry.receive(try Self.aliceInvite(), in: room, age: .unknown(.notReportedByServer), sinceReceipt: .zero, joinRule: .notPublic)
        await open.scene.settle { calls.coordinator.ringPanel(for: room) != nil && open.window.header.content?.call != .menu(.enabled) }
        let header = open.window.header.content?.call
        let rules = open.window.menuRules.callItem
        let toolbar = open.window.toolbar.currentIdentifiers
        await calls.registry.hangUp(in: room)
        await open.close()

        #expect(header == refusing.button)
        #expect(rules == refusing.button)
        #expect(toolbar == [MainToolbar.bandItem])
    }

    /// Alice's version 1 voice call in the first room reaches the account's registry, the account answers it without a
    /// microphone, the answer goes out once gathering completes and ICE connects.
    static func connect(in open: OpenWindow) async throws {
        let calls = open.session.calls
        let room = open.rooms[0]
        await calls.registry.receive(try aliceInvite(), in: room, age: .unknown(.notReportedByServer), sinceReceipt: .zero, joinRule: .notPublic)
        try await answerAndConnect(in: open)
    }

    /// The account answers the call ringing in the first room without a microphone; the answer goes out once gathering
    /// completes and ICE connects. It returns once the account's calls and the call surfaces both hold the connected
    /// call: the registry publishes it before `deliver` returns, but each follower takes it on a later turn of the main
    /// actor, so a reading made straight after `deliver`, or after a settle on something else, could still find the
    /// in-call item at "Connecting…".
    static func answerAndConnect(in open: OpenWindow) async throws {
        let calls = open.session.calls
        let room = open.rooms[0]
        await calls.registry.answer(in: room, capture: CapturePlan(audio: .receiveOnly, video: .none))
        let session = try #require(open.scene.callMedia.engine.prepared.last)
        await calls.registry.deliver(.gatheringComplete, from: session)
        await calls.registry.deliver(.connection(.connected), from: session)
        await open.scene.settle {
            guard let live = calls.live[room], case .connected = live.phase else {
                return false
            }
            return calls.coordinator.connectedFor(in: room) != nil
        }
    }

    /// Alice's version 1 voice invite of call `call` for the account, describing her one `m.usermedia` stream, so every
    /// negotiated control is offered once the call connects.
    static func aliceInvite(call: String = "shell-call") throws -> CallSignal {
        let sdp = "v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=mid:0\r\na=sendrecv\r\n"
        let offer = SignallingPayload(SessionDescription(type: .offer, sdp: sdp))
        let streams = RemoteStreamDescription.described([
            DescribedStream(id: MediaStreamID("alice-usermedia"), purpose: .userMedia, audio: .unmuted, video: .unmuted)
        ])
        return CallSignal(
            call: try CallID(call), sender: CallParty(user: AppScene.alice, party: try CallPartyID("alicedev")),
            level: .current,
            kind: .invite(InviteSignal(offer: offer, lifetime: .seconds(60), target: .user(AppScene.me), media: offer.offeredMedia, streams: streams)))
    }
}

/// A two-member room whose power levels refuse the user `m.call.answer`.
enum AnswerRefusingRoom: String, Sendable, RawValueTestArgument {
    /// Only `m.call.answer` is above the user's level: a call could still be placed.
    case answerOnly
    /// `m.call.answer` and `m.call.invite` are above the user's level.
    case answerAndInvite

    /// The room's power levels, Alice at 100.
    var levels: SceneState {
        let events =
            switch self {
            case .answerOnly: #""m.call.answer":50"#
            case .answerAndInvite: #""m.call.answer":50,"m.call.invite":50"#
            }
        return SceneState(type: "m.room.power_levels", content: #"{"users":{"@alice:fabric.test":100},"events":{\#(events)}}"#)
    }

    /// The header's call button while the call rings.
    var button: CallToolbarItem {
        switch self {
        case .answerOnly: .menu(.disabled)
        case .answerAndInvite: .hidden
        }
    }
}
