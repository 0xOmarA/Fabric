import AppKit
import FabricComponents
import FabricCore
import FabricVoIP
import Testing

@testable import FabricUI

/// The call window's buttons under the pointer (DESIGN.md 3.25.4; Slack's huddle toolbar, `huddles/023` to `huddles/029`):
/// no hover fill, as Slack draws none; a segment 24 percent darker while AppKit holds it pressed; More and a chevron in
/// the on fill with its dark glyph while their menu is open, as Slack's open overflow and chevron; the flat buttons 24
/// percent darker while pressed; the pointing hand over everything a click acts on; the tiles name the person in a
/// tooltip. Built in the real call panel, never shown. The press comes in as AppKit's click tracking sets it, through the
/// button's highlight (a real mouse-down would run AppKit's tracking loop, which does not return in a test), and what is
/// drawn is read by rendering the control's layers.
@MainActor
@Suite
struct CallPressedLookTests {
    /// Every negotiated control offered and enabled.
    static let offered = NegotiatedControls(hold: .enabled, camera: .enabled, sharing: .enabled)

    /// A connected video call's window with the camera off, never shown, laid out.
    private func makeWindow(camera: MuteState = .muted) -> CallWindowController {
        let facts = CallFacts.test(.connected(.good), camera: camera, streams: CallMediaFacts(negotiated: Self.offered, cameraTrack: true))
        let controller = CallViewController(
            content: CallWindowContent(facts), actions: RecordingActions(), surfaces: QuietSurfaces(),
            deviceMenu: CallDeviceMenu(listing: FixedCameras(list: []), choice: CallDeviceChoice()), menus: RecordingMenus(), labels: UserIdLabels())
        let window = CallWindowController(room: facts.room, callViewController: controller) { _ in }
        window.window?.layoutIfNeeded()
        controller.view.layoutSubtreeIfNeeded()
        return window
    }

    /// The colour `view` draws `x` points from its leading edge on its middle row over `backdrop` (nothing when nil), as
    /// `0xRRGGBB`, its layer and sublayers rendered at 2x.
    static func colour(of view: NSView, x: CGFloat, over backdrop: NSColor? = nil) throws -> Int {
        let layer = try #require(view.layer)
        let under = backdrop.flatMap { rgbColour($0, in: view.effectiveAppearance) }
        let scale: CGFloat = 2
        let image = NSImage(size: NSSize(width: view.bounds.width * scale, height: view.bounds.height * scale), flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else {
                return false
            }
            if let under {
                context.setFillColor(under)
                context.fill(CGRect(x: 0, y: 0, width: view.bounds.width * scale, height: view.bounds.height * scale))
            }
            context.scaleBy(x: scale, y: scale)
            layer.render(in: context)
            return true
        }
        let data = try #require(image.tiffRepresentation)
        let bitmap = try #require(NSBitmapImageRep(data: data))
        let perPoint = CGFloat(bitmap.pixelsWide) / view.bounds.width
        let colour = try #require(bitmap.colorAt(x: Int(x * perPoint), y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
        return [colour.redComponent, colour.greenComponent, colour.blueComponent].reduce(0) { ($0 << 8) | Int(($1 * 255).rounded()) }
    }

    /// The colour a layer filled with `fill` draws in `appearance`, read as `colour(of:x:)` reads.
    static func colour(filledWith fill: NSColor, in appearance: NSAppearance) throws -> Int {
        let view = NSView(frame: CGRect(x: 0, y: 0, width: 20, height: 20))
        view.wantsLayer = true
        appearance.performAsCurrentDrawingAppearance {
            view.layer?.backgroundColor = fill.cgColor
        }
        return try colour(of: view, x: 10)
    }

    /// The colour a square of the row filled with `fill` draws over the stage with black at the pressed step laid over
    /// it (DESIGN.md 3.25.4, the filled button's pressed step), rendered as `colour(of:x:)` renders a control.
    static func pressed(_ fill: ColourRole, in appearance: NSAppearance) throws -> Int {
        let view = NSView(frame: CGRect(x: 0, y: 0, width: 20, height: 20))
        view.wantsLayer = true
        view.appearance = appearance
        let shade = CALayer()
        shade.frame = view.bounds
        shade.backgroundColor = CGColor(gray: 0, alpha: CallPressed.shade)
        view.layer?.backgroundColor = rgbColour(FabricColor.color(fill), in: appearance)
        view.layer?.addSublayer(shade)
        return try colour(of: view, x: 10, over: FabricColor.color(.callStage))
    }

    /// The fill of `circle` at rest, on or off as its state.
    static func fill(of circle: CallControlCircle) -> ColourRole {
        circle.state.isOn ? .callControlOn : .callControlOff
    }

    /// Whether two colours are the same within 2 in each channel.
    static func near(_ a: Int, _ b: Int) -> Bool {
        [16, 8, 0].allSatisfy { abs(((a >> $0) & 0xFF) - ((b >> $0) & 0xFF)) <= 2 }
    }

    /// `colour` resolved in `appearance`, as a `CGColor`.
    static func rgbColour(_ colour: NSColor, in appearance: NSAppearance) -> CGColor? {
        var value: CGColor?
        appearance.performAsCurrentDrawingAppearance {
            value = colour.cgColor
        }
        return value
    }

    /// The colour a control of the row draws `x` points from its leading edge: its shape (the fill and what each
    /// segment lays over it) over the stage's colour, opaque as the band behind the row is.
    static func colour(of circle: CallControlCircle, x: CGFloat) throws -> Int {
        try colour(of: circle.disc, x: x, over: FabricColor.color(.callStage))
    }

    /// `colour` resolved in `appearance`, as `0xRRGGBB`; nil for none.
    static func rgb(_ colour: NSColor?, in appearance: NSAppearance) -> Int? {
        var value: Int?
        appearance.performAsCurrentDrawingAppearance {
            guard let srgb = colour?.usingColorSpace(.sRGB) else {
                return
            }
            value = [srgb.redComponent, srgb.greenComponent, srgb.blueComponent].reduce(0) { ($0 << 8) | Int(($1 * 255).rounded()) }
        }
        return value
    }

    /// `colour` as hex, for messages.
    static func hex(_ colour: Int) -> String {
        String(colour, radix: 16)
    }

    /// The points read on every control: the main segment's leading edge and, on a split control, the chevron's
    /// trailing edge, clear of the glyphs.
    static func points(_ circle: CallControlCircle) -> [CGFloat] {
        circle.chevron == nil ? [4] : [4, circle.bounds.width - 4]
    }

    /// Every control's colours at its points, by control.
    static func colours(_ controller: CallViewController) throws -> [CallControl: [Int]] {
        var colours: [CallControl: [Int]] = [:]
        for control in [CallControl.microphone, .camera, .screenShare, .more] {
            let circle = try #require(controller.circle(for: control))
            colours[control] = try points(circle).map { try colour(of: circle, x: $0) }
        }
        return colours
    }

    /// A press on the microphone darkens its main segment and nothing else, a press on its chevron the chevron and
    /// nothing else: no other segment or control changes. Each look goes the moment AppKit lets the button go, and a
    /// press lays nothing out.
    @Test func aPressDarkensTheSegmentPressedAndNothingElse() throws {
        // Arrange
        let window = makeWindow()
        let controller = window.callViewController
        let circle = try #require(controller.circle(for: .microphone))
        let chevron = try #require(circle.chevron)
        let rest = try Self.colours(controller)

        // Act
        circle.button.highlight(true)
        let mainPressed = try Self.colours(controller)
        let mainLook = (circle.look(of: .main), circle.look(of: .chevron))
        let laidOut = controller.view.needsLayout || circle.needsLayout
        circle.button.cell?.highlight(false, withFrame: circle.button.bounds, in: circle.button)
        let mainReleased = try Self.colours(controller)
        chevron.highlight(true)
        let chevronPressed = try Self.colours(controller)
        chevron.highlight(false)
        let chevronReleased = try Self.colours(controller)

        // Assert
        let mic = try #require(rest[.microphone])
        let blank = rest.values.joined().filter { $0 == 0 }
        #expect(blank.isEmpty, "the readings are blank: \(rest)")
        let expected1 = try Self.pressed(Self.fill(of: circle), in: circle.effectiveAppearance)
        #expect(Self.near(mainPressed[.microphone]?[0] ?? 0, expected1), "\(Self.hex(mainPressed[.microphone]?[0] ?? 0)) over \(Self.hex(mic[0]))")
        #expect(mainPressed[.microphone]?[1] == mic[1], "the chevron lit with the main segment")
        #expect(mainLook == (.pressed, .rest))
        #expect(!laidOut, "a press asked for a layout")
        let expected2 = try Self.pressed(Self.fill(of: circle), in: circle.effectiveAppearance)
        #expect(Self.near(chevronPressed[.microphone]?[1] ?? 0, expected2), "\(Self.hex(chevronPressed[.microphone]?[1] ?? 0))")
        #expect(chevronPressed[.microphone]?[0] == mic[0], "the main segment lit with the chevron")
        for control in [CallControl.camera, .screenShare, .more] {
            #expect(mainPressed[control] == rest[control] && chevronPressed[control] == rest[control], "\(control) lit with the microphone")
        }
        #expect(mainReleased == rest, "the pressed fill stayed after the release")
        #expect(chevronReleased == rest, "the chevron's pressed fill stayed after the release")
    }

    /// Each control darkens alone while pressed: the camera, the screen share and More.
    @Test(arguments: [CallControl.camera, .screenShare, .more])
    func eachControlDarkensAloneWhilePressed(control: CallControl) throws {
        // Arrange
        let window = makeWindow()
        let controller = window.callViewController
        let circle = try #require(controller.circle(for: control))
        let rest = try Self.colours(controller)

        // Act
        circle.button.highlight(true)
        let pressed = try Self.colours(controller)
        circle.button.highlight(false)
        let released = try Self.colours(controller)

        // Assert
        let own = try #require(rest[control])
        let expected3 = try Self.pressed(Self.fill(of: circle), in: circle.effectiveAppearance)
        #expect(Self.near(pressed[control]?[0] ?? 0, expected3), "\(Self.hex(pressed[control]?[0] ?? 0)) over \(Self.hex(own[0]))")
        #expect(pressed.filter { $0.key != control } == rest.filter { $0.key != control }, "another control lit with \(control)")
        #expect(released == rest)
    }

    /// More and a chevron take the on fill and its dark glyph while their menu is open, as Slack's open overflow and
    /// chevron do, darken again when pressed while open, and lose it all when the menu closes; the camera's main
    /// segment stays as it was.
    @Test func moreAndTheChevronsShowTheOpenLookWhileTheirMenuIsOpen() throws {
        // Arrange
        let window = makeWindow()
        let controller = window.callViewController
        let more = try #require(controller.circle(for: .more))
        let camera = try #require(controller.circle(for: .camera))
        let rest = try Self.colours(controller)
        let appearance = more.effectiveAppearance
        func inks() -> [Int?] {
            [more.glyph, camera.glyph, camera.chevronGlyph].map { Self.rgb($0.contentTintColor, in: appearance) }
        }
        let restInk = inks()
        let on = try Self.colour(filledWith: FabricColor.color(.callControlOn), in: appearance)
        let onGlyph = Self.rgb(FabricColor.color(.callControlOnGlyph), in: appearance)

        // Act
        more.setOpen(true, .main)
        camera.setOpen(true, .chevron)
        let open = try Self.colours(controller)
        let openInk = inks()
        more.button.highlight(true)
        let openPressed = try Self.colour(of: more, x: 4)
        more.button.highlight(false)
        more.setOpen(false, .main)
        camera.setOpen(false, .chevron)
        let closed = try Self.colours(controller)
        let closedInk = inks()

        // Assert
        #expect(Self.near(open[.more]?[0] ?? 0, on), "\(Self.hex(open[.more]?[0] ?? 0)), the on fill \(Self.hex(on))")
        #expect(Self.near(open[.camera]?[1] ?? 0, on), "\(Self.hex(open[.camera]?[1] ?? 0))")
        #expect(open[.camera]?[0] == rest[.camera]?[0], "the camera's main segment lit with its open chevron")
        #expect(open[.microphone] == rest[.microphone] && open[.screenShare] == rest[.screenShare], "a closed control lit")
        #expect(openInk == [onGlyph, restInk[1], onGlyph], "glyphs \(openInk), the on glyph \(String(describing: onGlyph)), at rest \(restInk)")
        #expect(restInk[0] != onGlyph)
        let expected4 = try Self.pressed(.callControlOn, in: appearance)
        #expect(Self.near(openPressed, expected4), "\(Self.hex(openPressed))")
        #expect(closed == rest, "the open look stayed after the menu closed")
        #expect(closedInk == restInk)
    }

    /// The menu of a control already drawn in the on fill (the camera while it shows) darkens it while open, so the
    /// open state still shows.
    @Test func anOpenMenuOnAControlThatIsOnDarkensIt() throws {
        // Arrange
        let window = makeWindow(camera: .unmuted)
        let camera = try #require(window.callViewController.circle(for: .camera))
        let rest = try Self.colour(of: camera, x: camera.bounds.width - 4)

        // Act
        camera.setOpen(true, .chevron)
        let open = try Self.colour(of: camera, x: camera.bounds.width - 4)
        let look = camera.look(of: .chevron)
        camera.setOpen(false, .chevron)
        let closed = try Self.colour(of: camera, x: camera.bounds.width - 4)

        // Assert
        #expect(camera.state.isOn)
        #expect(look == .pressed)
        let expected5 = try Self.pressed(.callControlOn, in: camera.effectiveAppearance)
        #expect(Self.near(open, expected5), "\(Self.hex(open)) over \(Self.hex(rest))")
        #expect(closed == rest)
    }

    /// Leave, a flat button, is its red 24 percent darker while held and its red again when let go.
    @Test func leaveDarkensWhilePressed() throws {
        // Arrange
        let window = makeWindow()
        let leave = try #require(window.callViewController.button(for: .hangUp) as? CallFlatButton)
        let intended = try Self.colour(filledWith: CallPressed.darkened(FabricColor.color(leave.look.fill)), in: leave.effectiveAppearance)
        let rest = try Self.colour(of: leave, x: 3)

        // Act
        leave.highlight(true)
        let pressed = try Self.colour(of: leave, x: 3)
        leave.highlight(false)
        let released = try Self.colour(of: leave, x: 3)

        // Assert
        #expect(Self.near(pressed, intended), "\(Self.hex(pressed)), intended \(Self.hex(intended))")
        #expect([16, 8, 0].allSatisfy { (pressed >> $0) & 0xFF < (rest >> $0) & 0xFF || (rest >> $0) & 0xFF == 0 }, "\(Self.hex(pressed)) not darker than \(Self.hex(rest))")
        #expect(released == rest)
    }

    /// Every control of the call window a click acts on shows the pointing hand over its middle through its cursor
    /// update in the real window: the control row, the chevrons and Leave; a disabled control shows the arrow; the hand
    /// goes when the pointer leaves.
    @Test func everyCallControlShowsTheHandWhereAClickActs() throws {
        // Arrange
        let window = makeWindow()
        let panel = try #require(window.window)
        let controller = window.callViewController
        var targets: [(String, CallPressableButton)] = []
        for control in [CallControl.microphone, .camera, .screenShare, .more, .hangUp] {
            let button = try #require(controller.button(for: control), "\(control)")
            targets.append((control.rawValue, button))
            if let chevron = controller.circle(for: control)?.chevron {
                targets.append((control.rawValue + ".devices", chevron))
            }
        }
        func event(over view: NSView) throws -> NSEvent {
            try #require(
                NSEvent.mouseEvent(
                    with: .mouseMoved, location: view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil), modifierFlags: [],
                    timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
        }

        // Act
        var shapes: [(String, PointerShape?, PointerShape?)] = []
        for (name, button) in targets {
            button.pointerHand.cursor.show = { _ in }
            let moved = try event(over: button)
            button.pointerHand.cursorUpdate(with: moved)
            let over = button.pointerHand.cursor.shown
            button.pointerHand.mouseExited(with: moved)
            shapes.append((name, over, button.pointerHand.cursor.shown))
        }
        let mute = try #require(controller.button(for: .microphone))
        mute.isEnabled = false
        mute.pointerHand.cursorUpdate(with: try event(over: mute))
        let disabled = mute.pointerHand.cursor.shown
        let asks = targets.allSatisfy { _, button in button.trackingAreas.contains { $0.owner === button.pointerHand && $0.options.contains(.cursorUpdate) } }

        // Assert
        let notHand = shapes.filter { $0.1 != .pointingHand }.map(\.0)
        let stayed = shapes.filter { $0.2 == .pointingHand }.map(\.0)
        #expect(targets.count == 7)
        #expect(notHand.isEmpty, "no hand over \(notHand)")
        #expect(stayed.isEmpty, "the hand stayed after the pointer left \(stayed)")
        #expect(disabled == .arrow)
        #expect(asks)
    }

    /// The window-size button, every keypad key and the docked bar's Show Call Window show the pointing hand over their
    /// middle in the windows they sit in, and the arrow once the pointer leaves; a disabled one shows the arrow. In the
    /// large window a click on the size button and on the title reaches them (the control row lies over the whole stage
    /// and used to take those clicks).
    @Test func theSizeButtonTheKeypadAndShowCallWindowShowTheHand() throws {
        // Arrange
        let call = makeWindow()
        let keypad = CallKeypadController { _ in }
        let keypadWindow = NSWindow(contentViewController: keypad)
        keypadWindow.isReleasedWhenClosed = false
        keypad.view.layoutSubtreeIfNeeded()
        let bar = CallCapsuleView(name: UserText("Ava Chen"), face: .person("@ava:example.org"), duration: "1:02") { _ in }
        let barWindow = NSWindow(contentRect: bar.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        barWindow.isReleasedWhenClosed = false
        barWindow.contentView = bar
        bar.layoutSubtreeIfNeeded()
        let panel = try #require(call.window)
        var targets: [(String, CallPressableButton, NSWindow)] = [
            ("size", call.callViewController.sizeButton, panel), ("showWindow", bar.showWindowButton, barWindow),
        ]
        for tone in DialTone.allCases {
            targets.append(("keypad.\(tone.character)", try #require(keypad.key(for: tone) as? CallPressableButton), keypadWindow))
        }

        // Act
        var shapes: [(String, PointerShape?, PointerShape?)] = []
        for (name, button, window) in targets {
            button.pointerHand.cursor.show = { _ in }
            let moved = try #require(
                NSEvent.mouseEvent(
                    with: .mouseMoved, location: button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil), modifierFlags: [],
                    timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
            button.pointerHand.cursorUpdate(with: moved)
            let over = button.pointerHand.cursor.shown
            button.pointerHand.mouseExited(with: moved)
            shapes.append((name, over, button.pointerHand.cursor.shown))
        }
        let size = call.callViewController.sizeButton
        let sizeClick = panel.contentView?.hitTest(size.convert(CGPoint(x: size.bounds.midX, y: size.bounds.midY), to: nil))
        let title = try #require(call.callViewController.view.subviews.first { $0 is CallTitleView } as? CallTitleView)
        let titleClick = panel.contentView?.hitTest(title.button.convert(CGPoint(x: title.button.bounds.midX, y: title.button.bounds.midY), to: nil))
        let key = try #require(keypad.key(for: .five) as? CallPressableButton)
        key.isEnabled = false
        let disabled = key.pointerHand.shape(at: key.convert(CGPoint(x: key.bounds.midX, y: key.bounds.midY), to: nil))
        keypadWindow.close()
        barWindow.close()

        // Assert
        let notHand = shapes.filter { $0.1 != .pointingHand }.map(\.0)
        let stayed = shapes.filter { $0.2 == .pointingHand }.map(\.0)
        #expect(targets.count == 14)
        #expect(notHand.isEmpty, "no hand over \(notHand)")
        #expect(stayed.isEmpty, "the hand stayed after the pointer left \(stayed)")
        #expect(disabled == .arrow)
        #expect(sizeClick === size, "a click on the size button reached \(String(describing: sizeClick))")
        #expect(titleClick === title.button, "a click on the title reached \(String(describing: titleClick))")
    }

    /// The title, a click on which opens the conversation, shows the pointing hand.
    @Test func theTitleShowsTheHand() throws {
        // Arrange
        let title = CallTitleView()
        title.show("Call with Ava Chen")
        title.frame = CGRect(x: 0, y: 0, width: 240, height: 30)
        let window = NSWindow(contentRect: title.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = title
        title.layoutSubtreeIfNeeded()
        title.pointerHand.cursor.show = { _ in }
        let middle = title.button.convert(CGPoint(x: title.button.bounds.midX, y: title.button.bounds.midY), to: nil)
        let moved = try #require(
            NSEvent.mouseEvent(
                with: .mouseMoved, location: middle, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                clickCount: 0, pressure: 0))

        // Act
        title.pointerHand.cursorUpdate(with: moved)
        let over = title.pointerHand.cursor.shown
        title.pointerHand.mouseExited(with: moved)
        let left = title.pointerHand.cursor.shown
        window.close()

        // Assert
        #expect(over == .pointingHand)
        #expect(left != .pointingHand)
    }

    /// The tiles name the person in a tooltip, as Slack's do: the participant tiles by the name they show, the camera
    /// tiles by their name for VoiceOver; the share tiles, which show their words, have none. What VoiceOver reads of
    /// a tile stays as it was.
    @Test func tilesNameThePersonInATooltip() {
        // Arrange
        let me = CallParticipantTile(role: .me)
        let peer = CallParticipantTile(role: .peer)
        let share = CallParticipantTile(role: .share)
        let selfCamera = CallTileView(kind: .selfCamera)
        let peerCamera = CallTileView(kind: .peerCamera)
        let preview = CallTileView(kind: .sharePreview)
        let helpBefore = [me, peer].map { $0.accessibilityHelp() }

        // Act
        me.show(name: "You", face: nil, muted: false, invited: false)
        peer.show(name: "Ava Chen", face: nil, muted: true, invited: false)
        share.show(name: CallStrings.sharingScreen, face: nil, muted: false, invited: false)
        peerCamera.setAccessibilityLabel(CallStrings.peerCamera(UserText("Ava Chen")))

        // Assert
        #expect(me.toolTip == "You")
        #expect(peer.toolTip == "Ava Chen")
        #expect(share.toolTip == nil)
        #expect(selfCamera.toolTip == CallStrings.yourCamera)
        #expect(peerCamera.toolTip == CallStrings.peerCamera(UserText("Ava Chen")))
        #expect(peerCamera.accessibilityLabel() == CallStrings.peerCamera(UserText("Ava Chen")))
        #expect(preview.toolTip == nil)
        #expect([me, peer].map { $0.accessibilityHelp() } == helpBefore)
    }

    /// Pressing a control and opening its menu leave what VoiceOver reads alone: its name, role and enabled state.
    @Test func voiceOverReadsTheSameWhilePressedOrOpen() throws {
        // Arrange
        let window = makeWindow()
        let more = try #require(window.callViewController.circle(for: .more))
        let camera = try #require(window.callViewController.circle(for: .camera))
        let chevron = try #require(camera.chevron)
        func reading() -> [String] {
            [more.button, chevron].map { "\($0.accessibilityLabel() ?? "") \($0.accessibilityRole()?.rawValue ?? "") \($0.isAccessibilityEnabled())" }
        }
        let before = reading()

        // Act
        more.button.highlight(true)
        more.setOpen(true, .main)
        chevron.highlight(true)
        camera.setOpen(true, .chevron)
        let during = reading()
        more.setOpen(false, .main)
        more.button.highlight(false)
        camera.setOpen(false, .chevron)
        chevron.highlight(false)

        // Assert
        #expect(during == before)
    }
}
