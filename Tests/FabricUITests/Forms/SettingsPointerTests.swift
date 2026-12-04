import AppKit
import FabricComponents
import FabricPresentation
import SwiftUI
import Testing

@testable import FabricUI

/// The Settings window's controls under the pointer (the lead's rules of 2026-11-13, DESIGN C67, C69, 3.22.2, 3.24): the
/// SwiftUI parts are hosted in a window and the pointer moves through it as AppKit tracks it (`PointerPath`, enters,
/// exits and moves handed to the views' tracking areas), and what the window then draws is read from its pixels and
/// what the pointer shows from the cursor the controls report to. Nothing reaches the screen or the real pointer.
@MainActor
struct SettingsPointerTests {
    /// The buttons a person meets in a pane: bordered, green, red and a disabled bordered one, 56 pt apart.
    static let kinds: [(kind: PrefsButtonKind, enabled: Bool)] = [(.standard, true), (.primary, true), (.destructive, true), (.standard, false)]

    /// Only the button under the pointer lights, in its kind's hovered fill, with the pointing hand; moving to another
    /// lights that one and puts the first back; a disabled button neither lights nor shows the hand; leaving puts every
    /// button back and the hand goes. Both orders of AppKit's exits and enters, light and dark.
    @Test(arguments: PointerPath.Order.allCases, [NSAppearance.Name.aqua, .darkAqua])
    func onlyTheButtonUnderThePointerLights(order: PointerPath.Order, appearance: NSAppearance.Name) throws {
        // Arrange
        let bench = SettingsBench(ButtonColumn(), size: CGSize(width: 320, height: 300), appearance: appearance, order: order)
        let rest = try Self.kinds.indices.map { try bench.pixel(at: ButtonColumn.fillPoint(of: $0)) }

        // Act
        bench.move(to: ButtonColumn.pointerPoint(of: 0))
        let overFirst = try Self.kinds.indices.map { try bench.pixel(at: ButtonColumn.fillPoint(of: $0)) }
        let handOverFirst = bench.cursor.shown
        bench.move(to: ButtonColumn.pointerPoint(of: 1))
        let overSecond = try Self.kinds.indices.map { try bench.pixel(at: ButtonColumn.fillPoint(of: $0)) }
        bench.move(to: ButtonColumn.pointerPoint(of: 3))
        let overDisabled = try Self.kinds.indices.map { try bench.pixel(at: ButtonColumn.fillPoint(of: $0)) }
        let handOverDisabled = bench.cursor.shown
        bench.move(to: CGPoint(x: 300, y: 290))
        let after = try Self.kinds.indices.map { try bench.pixel(at: ButtonColumn.fillPoint(of: $0)) }
        let shapes = bench.shapes
        bench.close()

        // Assert
        for (index, button) in Self.kinds.enumerated() where button.enabled {
            let colour = PrefsButtonStyle.fill(of: button.kind, in: .rest, enabled: true, contrast: .standard)
            let drawn = try bench.drawn([colour])
            #expect(SettingsBench.near(rest[index], drawn), "rest \(index): \(rest[index]) against \(drawn)")
        }
        let hovered = try [0, 1].map { try bench.face(of: Self.kinds[$0].kind, in: .hovered) }
        #expect(SettingsBench.near(overFirst[0], hovered[0]), "\(overFirst[0]) against \(hovered[0])")
        #expect(overFirst[1...] == rest[1...])
        #expect(overSecond[0] == rest[0] && SettingsBench.near(overSecond[1], hovered[1]) && overSecond[2...] == rest[2...], "\(overSecond)")
        #expect(overDisabled == rest)
        #expect(after == rest)
        #expect(handOverFirst == .pointingHand)
        #expect(handOverDisabled == nil)
        #expect(bench.cursor.shown == nil && shapes.last == .arrow, "\(shapes)")
    }

    /// Each button kind draws its rest, hovered and pressed faces differently from one another, each in its fill; the
    /// bordered one fills `rowHover` while hovered (C67); pressed wins over hovered, which wins over rest.
    @Test(arguments: [PrefsButtonKind.standard, .primary, .destructive])
    func eachKindDrawsItsThreeStates(kind: PrefsButtonKind) throws {
        // Arrange
        let states = ContentButtonState.allCases
        let benches = states.map { state in
            SettingsBench(
                PrefsButtonStyle.face(Text("Try Again"), kind: kind, state: state, enabled: true, contrast: .standard).fixedSize().padding(20)
                    .frame(width: 200, height: 80, alignment: .topLeading),
                size: CGSize(width: 200, height: 80))
        }

        // Act
        let pixels = try benches.map { try $0.pixel(at: CGPoint(x: 26, y: 38)) }
        let expected = try zip(benches, states).map { bench, state in try bench.face(of: kind, in: state) }
        let rowHover = try benches[0].drawn([FabricColor.color(.fixed(.cardBackground)), FabricColor.color(.fixed(.rowHover))])
        benches.forEach { $0.close() }

        // Assert
        for index in states.indices {
            #expect(SettingsBench.near(pixels[index], expected[index]), "\(states[index]): \(pixels[index]) against \(expected[index])")
        }
        #expect(pixels[0] != pixels[1] && pixels[1] != pixels[2] && pixels[0] != pixels[2], "\(pixels)")
        if kind == .standard {
            #expect(SettingsBench.near(pixels[1], rowHover))
        }
        #expect(ContentButtonState.of(pressed: true, hovered: true) == .pressed)
        #expect(ContentButtonState.of(pressed: false, hovered: true) == .hovered)
        #expect(ContentButtonState.of(pressed: false, hovered: false) == .rest)
    }

    /// A sheet's close × shows a `rowHover` plate while the pointer is over it and the pointing hand, and the plate goes
    /// when the pointer leaves; the plain style's pressed plate is darker than its hovered one.
    @Test func sheetCloseShowsAPlateWhileHovered() throws {
        // Arrange
        let sheet = FormSheet("Change Password", close: {}) { Text("Body") } footer: { EmptyView() }
        let width = SheetShellSize.standard.width
        let size = NSHostingController(rootView: sheet).sizeThatFits(in: CGSize(width: width, height: 900))
        let bench = SettingsBench(sheet, size: size)
        let close = CGPoint(x: width - SheetShellMetrics.closeInset - SheetShellMetrics.closeTarget / 2, y: 38)
        let plate = CGPoint(x: close.x - 11, y: close.y)

        // Act
        let rest = try bench.pixel(at: plate)
        bench.move(to: close)
        let hovered = try bench.pixel(at: plate)
        let hand = bench.cursor.shown
        bench.move(to: CGPoint(x: 10, y: 10))
        let after = try bench.pixel(at: plate)
        let card = FabricColor.color(.fixed(.cardBackground))
        let rowHover = try bench.drawn([card, try #require(PrefsButtonLook.iconPlate(in: .hovered, contrast: .standard))])
        let pressed = try bench.drawn([card, try #require(PrefsButtonLook.iconPlate(in: .pressed, contrast: .standard))])
        bench.close()

        // Assert
        #expect(SettingsBench.near(hovered, rowHover), "\(hovered) against \(rowHover)")
        #expect(rest != hovered)
        #expect(after == rest)
        #expect(hand == .pointingHand)
        #expect(SettingsBench.lightness(pressed) < SettingsBench.lightness(rowHover))
    }

    /// A pull-down drawn as a Settings button (Add Email or Phone Number, `AddContactMenu`) lights under the pointer as
    /// the buttons do, shows the hand, and goes back when the pointer leaves.
    @Test func pullDownLightsAsAButton() throws {
        // Arrange
        let menu = Menu {
            Button("Add Email Address…") {}
        } label: {
            Text("Add Email or Phone Number")
        }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(PrefsButtonStyle()).fixedSize()
        .padding(20).frame(width: 320, height: 80, alignment: .topLeading)
        let bench = SettingsBench(menu, size: CGSize(width: 320, height: 80))
        let fill = ButtonColumn.fillPoint(of: 0)

        // Act
        let rest = try bench.pixel(at: fill)
        bench.move(to: ButtonColumn.pointerPoint(of: 0))
        let hovered = try bench.pixel(at: fill)
        let hand = bench.cursor.shown
        bench.move(to: CGPoint(x: 310, y: 75))
        let after = try bench.pixel(at: fill)
        let expected = try bench.face(of: .standard, in: .hovered)
        bench.close()

        // Assert
        #expect(SettingsBench.near(hovered, expected), "\(rest) \(hovered) against \(expected)")
        #expect(hand == .pointingHand)
        #expect(after == rest)
    }

    /// A quiet link is the window's shared link: underlined only while the pointer is over it, the pointing hand there,
    /// acting on the first click and on a press; disabled, it takes no underline; VoiceOver reads a link by its title.
    @Test func quietLinkUnderlinesWhileHoveredAndTakesTheFirstClick() throws {
        // Arrange
        let counter = ActionCounter()
        let column = VStack(alignment: .leading, spacing: 20) {
            PrefsQuietLink("Reset Identity…") { counter.count += 1 }.fixedSize()
            PrefsQuietLink("Reset Key Backup…") {}.fixedSize().disabled(true)
        }
        .padding(20).frame(width: 300, height: 120, alignment: .topLeading)
        let bench = SettingsBench(column, size: CGSize(width: 300, height: 120))
        let links = bench.descendants.compactMap { $0 as? ContentLinkButton }
        let link = try #require(links.first { $0.title == "Reset Identity…" })
        let disabled = try #require(links.first { $0.title == "Reset Key Backup…" })
        link.pointerHand.cursor.show = { _ in }
        disabled.pointerHand.cursor.show = { _ in }
        let middle = bench.windowPoint(of: link)

        // Act
        let rest = link.isUnderlined
        bench.pointer.move(to: middle)
        let hovered = link.isUnderlined
        link.pointerHand.cursorUpdate(with: try SettingsBench.event(.mouseMoved, at: middle, in: bench.window))
        let hand = link.pointerHand.cursor.shown
        bench.pointer.move(to: CGPoint(x: 290, y: 10))
        let left = link.isUnderlined
        bench.pointer.move(to: bench.windowPoint(of: disabled))
        let disabledHovered = disabled.isUnderlined
        bench.pointer.press(at: middle)
        let pressed = counter.count
        let firstClick = link.acceptsFirstMouse(for: nil)
        let reading = (link.accessibilityRole(), link.accessibilityLabel(), link.isAccessibilityEnabled(), disabled.isAccessibilityEnabled())
        bench.close()

        // Assert
        #expect(!rest && hovered && !left)
        #expect(hand == .pointingHand)
        #expect(!disabledHovered)
        #expect(pressed == 1)
        #expect(firstClick)
        #expect(reading.0 == .link && reading.1 == "Reset Identity…" && reading.2 && !reading.3)
    }

    /// A checkbox's and a radio's mark show the pointing hand, and their title does too, since a click on it presses the
    /// mark; disabled, the mark shows the arrow. Keyboard focus draws the system's ring round the mark's own shape: the
    /// whole square for the checkbox, the circle for the radio (its corners stay out). VoiceOver still reads the mark as
    /// a checkbox named by its title. The mark refuses the first click from another app.
    @Test(arguments: [PrefsChoiceKind.checkbox, .radio])
    func choiceMarkShowsTheHandAndAFocusRing(kind: PrefsChoiceKind) throws {
        // Arrange
        let line = PrefsChoiceLine(
            kind: kind, title: "Show when I'm online", help: nil, isOn: false, titleColour: .fixed(.bodyText), helpColour: .fixed(.metaText), press: {}
        )
        .padding(20).frame(width: 300, height: 80, alignment: .topLeading)
        let bench = SettingsBench(line, size: CGSize(width: 300, height: 80))
        let mark = try #require(bench.descendants.compactMap { $0 as? PrefsChoiceMarkButton }.first)
        mark.pointerHand.cursor.show = { _ in }
        let centre = bench.windowPoint(of: mark)
        let title = CGPoint(x: centre.x + PrefsChoiceMark.titleIndent + 20, y: centre.y)

        // Act
        mark.pointerHand.cursorUpdate(with: try SettingsBench.event(.mouseMoved, at: centre, in: bench.window))
        let handOnMark = mark.pointerHand.cursor.shown
        mark.pointerHand.mouseExited(with: try SettingsBench.event(.mouseMoved, at: centre, in: bench.window))
        mark.isEnabled = false
        mark.pointerHand.cursorUpdate(with: try SettingsBench.event(.mouseMoved, at: centre, in: bench.window))
        let disabledShape = mark.pointerHand.cursor.shown
        mark.isEnabled = true
        bench.pointer.move(to: title)
        let handOnTitle = bench.cursor.shown
        let mask = try SettingsBench.focusMask(of: mark)
        let reading = (mark.cell?.accessibilityRole(), mark.cell?.accessibilityLabel())
        let firstClick = mark.acceptsFirstMouse(for: nil)
        bench.close()

        // Assert
        #expect(handOnMark == .pointingHand)
        #expect(disabledShape == .arrow)
        #expect(handOnTitle == .pointingHand)
        #expect(mark.focusRingType != .none)
        #expect(mark.focusRingMaskBounds == mark.bounds)
        #expect(mask.centre && mask.edgeMiddle, "\(mask)")
        #expect(mask.corner == (kind == .checkbox), "\(mask)")
        #expect(reading.0 == (kind == .checkbox ? .checkBox : .radioButton), "\(String(describing: reading.0))")
        #expect(reading.1 == "Show when I'm online", "\(String(describing: reading.1))")
        #expect(!firstClick, "a switch others may see must not act on the first click from another app")
    }

    /// The select shows the pointing hand while enabled and the arrow while disabled.
    @Test func selectShowsTheHand() throws {
        // Arrange
        let select = PrefsSelectButton()
        select.pointerHand.cursor.show = { _ in }
        select.addItems(withTitles: ["Everything", "Nothing"])
        select.setFrameSize(select.intrinsicContentSize)
        let window = SettingsBench.window(holding: select)
        let middle = select.convert(CGPoint(x: select.bounds.midX, y: select.bounds.midY), to: nil)
        let event = try SettingsBench.event(.mouseMoved, at: middle, in: window)

        // Act
        select.pointerHand.cursorUpdate(with: event)
        let enabled = select.pointerHand.cursor.shown
        select.pointerHand.mouseExited(with: event)
        select.isEnabled = false
        select.pointerHand.cursorUpdate(with: event)
        let disabled = select.pointerHand.cursor.shown
        window.close()

        // Assert
        #expect(enabled == .pointingHand)
        #expect(disabled == .arrow)
    }

    /// The account tabs and the window's close × show the pointing hand; the close × shows its plate.
    @Test func tabsAndTheWindowCloseShowTheHand() throws {
        // Arrange
        let tabs = SettingsTabRow(chosen: .accountInformation) { _ in }.padding(20).frame(width: 400, height: 60, alignment: .topLeading)
        let tabBench = SettingsBench(tabs, size: CGSize(width: 400, height: 60))
        let header = SettingsModalHeader {}.frame(width: 600)
        let headerBench = SettingsBench(header, size: CGSize(width: 600, height: SettingsColumnMetrics.modalHeader + 1))
        let close = CGPoint(x: 600 - SettingsColumnMetrics.closeCentre, y: SettingsColumnMetrics.modalHeader / 2)
        let plate = CGPoint(x: close.x - SettingsColumnMetrics.closeTarget / 2 + 3, y: close.y)

        // Act
        tabBench.move(to: CGPoint(x: 30, y: 28))
        let overTab = tabBench.cursor.shown
        tabBench.move(to: CGPoint(x: 390, y: 55))
        let offTab = tabBench.cursor.shown
        let rest = try headerBench.pixel(at: plate)
        headerBench.move(to: close)
        let overClose = headerBench.cursor.shown
        let hovered = try headerBench.pixel(at: plate)
        let rowHover = try headerBench.drawn([FabricColor.color(.fixed(.cardBackground)), try #require(PrefsButtonLook.iconPlate(in: .hovered, contrast: .standard))])
        tabBench.close()
        headerBench.close()

        // Assert
        #expect(overTab == .pointingHand)
        #expect(offTab == nil)
        #expect(overClose == .pointingHand)
        #expect(rest != hovered && SettingsBench.near(hovered, rowHover), "\(rest) \(hovered) \(rowHover)")
    }

    /// The pane list shows the hand over a row a click acts on (an account, Add Account…, a pane) and the arrow over the
    /// line saying the accounts cannot be read, which also draws no hover fill.
    @Test func paneListShowsTheHandOnlyWhereAClickActs() throws {
        // Arrange
        let rows: [(SettingsListRow, Bool)] = [(.pane(.notifications), true), (.addAccount, true), (.accountsUnreadable, false)]
        var shapes: [PointerShape?] = []
        var hoverFilled: [Bool] = []

        // Act
        for (row, _) in rows {
            let view = SettingsPaneRowView()
            view.cursor.show = { _ in }
            view.read(as: row, label: "Row")
            view.setFrameSize(CGSize(width: 220, height: 44))
            let window = SettingsBench.window(holding: view)
            window.appearance = NSAppearance(named: .aqua)
            let middle = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
            let event = try SettingsBench.event(.mouseMoved, at: middle, in: window)
            let before = try SettingsBench.pixel(of: view, at: CGPoint(x: 40, y: 22))
            view.mouseEntered(with: event)
            view.cursorUpdate(with: event)
            shapes.append(view.cursor.shown)
            hoverFilled.append(try SettingsBench.pixel(of: view, at: CGPoint(x: 40, y: 22)) != before)
            view.mouseExited(with: event)
            window.close()
        }

        // Assert
        #expect(shapes == rows.map { $0.1 ? .pointingHand : .arrow })
        #expect(hoverFilled == rows.map(\.1))
    }

    /// With the pointer resting over a button in a scrolled pane, scrolling the pane under it lights the button now under
    /// the pointer, once AppKit sends the move it sends after a scroll, and puts out the one that scrolled away.
    /// The column fills the clip whatever its width, so the buttons keep their places whether the Mac shows overlay or
    /// legacy scroll bars; both clips run here, the whole 300 pt and the 285 pt a legacy scroller leaves (macOS shows
    /// legacy scroll bars while a mouse is connected, the default "Automatically" setting, and SwiftUI follows the Mac's
    /// style, which a test cannot set): a column wider than the clip (300 pt in a clip narrowed by a legacy scroller, as with a mouse
    /// attached) was shifted 8 pt, and the fixed points read the label's text (2026-11-17).
    @Test(arguments: [CGFloat(300), 285])
    func scrollingUnderARestingPointerLightsTheButtonNowUnderIt(clip: CGFloat) throws {
        // Arrange
        let pane = ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ForEach(0..<8, id: \.self) { index in
                    Button("Button \(index)") {}.buttonStyle(PrefsButtonStyle()).fixedSize()
                }
            }
            .padding(20).frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(width: clip, height: 200)
        .frame(width: 300, height: 200, alignment: .topLeading)
        let bench = SettingsBench(pane, size: CGSize(width: 300, height: 200))
        let scroll = try #require(bench.descendants.compactMap { $0 as? NSScrollView }.first)
        let resting = ButtonColumn.pointerPoint(of: 1)
        let hovered = try bench.face(of: .standard, in: .hovered)
        let rest = try bench.face(of: .standard, in: .rest)

        // Act
        bench.move(to: resting)
        let before = try bench.pixel(at: ButtonColumn.fillPoint(of: 1))
        scroll.contentView.scroll(to: CGPoint(x: 0, y: ButtonColumn.pitch))
        scroll.reflectScrolledClipView(scroll.contentView)
        bench.host.layoutSubtreeIfNeeded()
        bench.pointer.settle()
        let underPointer = try bench.pixel(at: ButtonColumn.fillPoint(of: 1))
        let scrolledAway = try bench.pixel(at: ButtonColumn.fillPoint(of: 0))
        bench.close()

        // Assert
        #expect(SettingsBench.near(before, hovered), "\(before) against \(hovered)")
        #expect(SettingsBench.near(underPointer, hovered), "\(underPointer)")
        #expect(SettingsBench.near(scrolledAway, rest), "\(scrolledAway)")
    }

    /// Moving the pointer costs nothing where nothing changes: moves within one button change no hover and lay the
    /// window out no more than moves over empty space do; moving from one button to the next is two hover changes, one
    /// out and one in. The counts are printed for the hand-in.
    @Test func movingThePointerChangesOnlyWhatItLeavesAndEnters() throws {
        // Arrange
        var changes: [Bool] = []
        let column = VStack(alignment: .leading, spacing: 20) {
            Text("Try Again").frame(width: 120, height: 36).prefsPointer { changes.append($0) }
            Text("Sign Out").frame(width: 120, height: 36).prefsPointer { changes.append($0) }
        }
        .padding(20).frame(width: 320, height: 200, alignment: .topLeading)
        let bench = SettingsBench(column, size: CGSize(width: 320, height: 200), counting: true)
        let within = (0..<10).map { CGPoint(x: 30 + CGFloat($0) * 9, y: 38) }

        // Act
        bench.move(to: within[0])
        let layoutsBefore = bench.layouts
        let changesBefore = changes.count
        within.dropFirst().forEach(bench.move(to:))
        let layoutsWithin = bench.layouts - layoutsBefore
        let changesWithin = changes.count - changesBefore
        let beforeCrossing = changes.count
        bench.move(to: CGPoint(x: 30, y: 94))
        let crossing = Array(changes[beforeCrossing...])
        bench.close()
        print("settings-pointer-cost: \(within.count - 1) moves within one control: \(changesWithin) hover changes, \(layoutsWithin) layouts; one move to the next control: \(crossing.count) hover changes")

        // Assert
        #expect(changesWithin == 0)
        #expect(layoutsWithin == 0)
        #expect(crossing == [false, true] || crossing == [true, false])
    }

}

/// The four buttons of `SettingsPointerTests.kinds`, 20 pt in and 56 pt apart.
private struct ButtonColumn: View {
    /// From one button's top to the next one's.
    static let pitch: CGFloat = 56

    var body: some View {
        VStack(alignment: .leading, spacing: Self.pitch - PrefsButtonStyle.height) {
            Button("Try Again") {}.buttonStyle(PrefsButtonStyle()).fixedSize()
            Button("Continue") {}.buttonStyle(PrefsButtonStyle(.primary)).fixedSize()
            Button("Deactivate") {}.buttonStyle(PrefsButtonStyle(.destructive)).fixedSize()
            Button("Sign Out") {}.buttonStyle(PrefsButtonStyle()).fixedSize().disabled(true)
        }
        .padding(20).frame(width: 320, height: 300, alignment: .topLeading)
    }

    /// A point inside button `index`'s fill, 6 pt in from its leading edge at its middle: clear of the edge and the title.
    static func fillPoint(of index: Int) -> CGPoint {
        CGPoint(x: 26, y: 20 + CGFloat(index) * pitch + PrefsButtonStyle.height / 2)
    }

    /// Where the pointer rests on button `index`.
    static func pointerPoint(of index: Int) -> CGPoint {
        CGPoint(x: 40, y: 20 + CGFloat(index) * pitch + PrefsButtonStyle.height / 2)
    }
}

/// Counts actions.
@MainActor
private final class ActionCounter {
    var count = 0
}

/// A hosting view that counts its layout passes.
private final class CountingHost<Content: View>: NSHostingView<Content> {
    var layouts = 0

    override func layout() {
        layouts += 1
        super.layout()
    }
}

/// SwiftUI content hosted in a borderless window that is never shown, with a pointer moving through it and a recorder
/// for the shapes the controls show.
@MainActor
private final class SettingsBench {
    let window: NSWindow
    let host: NSView
    let pointer: PointerPath
    let cursor = PointerCursor()
    private(set) var shapes: [PointerShape] = []
    private let counted: (() -> Int)?

    init<Content: View>(
        _ content: Content, size: CGSize, appearance: NSAppearance.Name = .aqua, order: PointerPath.Order = .exitsFirst, counting: Bool = false
    ) {
        let root = content.environment(\.prefsPointerCursor, cursor)
        window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.colorSpace = .sRGB
        window.appearance = NSAppearance(named: appearance)
        if counting {
            let counting = CountingHost(rootView: root)
            host = counting
            counted = { counting.layouts }
        } else {
            host = NSHostingView(rootView: root)
            counted = nil
        }
        window.contentView = host
        host.setFrameSize(size)
        host.layoutSubtreeIfNeeded()
        pointer = PointerPath(window: window, order: order)
        cursor.show = { [weak self] in self?.shapes.append($0) }
    }

    /// The layout passes so far, when counting.
    var layouts: Int {
        counted?() ?? 0
    }

    /// Every view under the host.
    var descendants: [NSView] {
        var found: [NSView] = []
        var queue = [host]
        while let next = queue.popLast() {
            found.append(next)
            queue.append(contentsOf: next.subviews)
        }
        return found
    }

    /// Moves the pointer to `point`, in the host's top-down coordinates.
    func move(to point: CGPoint) {
        pointer.move(to: windowPoint(point))
    }

    /// `point` in the host's top-down coordinates, in the window's.
    func windowPoint(_ point: CGPoint) -> CGPoint {
        host.convert(point, to: nil)
    }

    /// The middle of `view`, in the window's coordinates.
    func windowPoint(of view: NSView) -> CGPoint {
        view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
    }

    /// The colour drawn at `point` (the host's top-down coordinates), in sRGB, 0 to 255.
    func pixel(at point: CGPoint) throws -> [CGFloat] {
        try Self.pixel(of: host, at: point)
    }

    /// What `layers` (bottom first) draw when SwiftUI fills a square with each, in a twin of the bench's window (its
    /// appearance and colour space), read as the bench's pixels are: the colour a control should show, drawn and read
    /// through the same path as the control, so no conversion on the way can make a right colour look wrong.
    func drawn(_ layers: [NSColor]) throws -> [CGFloat] {
        let swatch = ZStack {
            ForEach(layers.indices, id: \.self) { index in
                Rectangle().fill(Color(nsColor: layers[index]))
            }
        }
        .frame(width: 20, height: 20)
        let twin = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 20, height: 20), styleMask: [.borderless], backing: .buffered, defer: true)
        twin.isReleasedWhenClosed = false
        twin.colorSpace = window.colorSpace
        twin.appearance = window.appearance
        let host = NSHostingView(rootView: swatch)
        twin.contentView = host
        host.setFrameSize(CGSize(width: 20, height: 20))
        host.layoutSubtreeIfNeeded()
        defer { twin.close() }
        return try Self.pixel(of: host, at: CGPoint(x: 10, y: 10))
    }

    /// What a button of `kind` shows in `state`: its fill over its rest fill.
    func face(of kind: PrefsButtonKind, in state: ContentButtonState) throws -> [CGFloat] {
        try drawn([
            PrefsButtonStyle.fill(of: kind, in: .rest, enabled: true, contrast: .standard),
            PrefsButtonStyle.fill(of: kind, in: state, enabled: true, contrast: .standard),
        ])
    }

    /// Ends the bench.
    func close() {
        window.close()
    }

    /// The colour `view` draws at `point` (its top-down coordinates when flipped, else bottom-up), in sRGB, 0 to 255. The
    /// benches' windows draw in sRGB, so what is read is what was drawn, with no conversion from a wide-gamut screen's.
    static func pixel(of view: NSView, at point: CGPoint) throws -> [CGFloat] {
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / view.bounds.width
        let top = view.isFlipped ? point.y : view.bounds.height - point.y
        let colour = try #require(rep.colorAt(x: Int(point.x * scale), y: Int(top * scale))?.usingColorSpace(.sRGB))
        return [colour.redComponent, colour.greenComponent, colour.blueComponent, colour.alphaComponent].map { ($0 * 255).rounded() }
    }

    /// Whether two colours are within 3 of 255 on every channel, alpha included.
    static func near(_ one: [CGFloat], _ other: [CGFloat]) -> Bool {
        one.count == other.count && zip(one, other).allSatisfy { abs($0 - $1) <= 3 }
    }

    /// A colour's lightness: the sum of its channels.
    static func lightness(_ colour: [CGFloat]) -> CGFloat {
        colour.prefix(3).reduce(0, +)
    }

    /// A borderless window that holds `view` at its size and is never shown.
    static func window(holding view: NSView) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: view.frame.width + 40, height: view.frame.height + 40), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.colorSpace = .sRGB
        view.setFrameOrigin(CGPoint(x: 20, y: 20))
        window.contentView?.addSubview(view)
        return window
    }

    /// A mouse event of `type` at `point` in `window`.
    static func event(_ type: NSEvent.EventType, at point: CGPoint, in window: NSWindow) throws -> NSEvent {
        try #require(
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                clickCount: 0, pressure: 0))
    }

    /// Where the mark's focus ring mask fills, drawn 4 times its size: its centre, the middle of its leading edge, and a
    /// point 0.75 pt in from its top leading corner (inside the checkbox's 2 pt corner, outside the radio's circle).
    static func focusMask(of mark: PrefsChoiceMarkButton) throws -> (centre: Bool, edgeMiddle: Bool, corner: Bool) {
        let scale: CGFloat = 4
        let canvas = MaskCanvas(mark: mark, scale: scale)
        let side = mark.bounds.width * scale
        let filled = { (point: CGPoint) in ((try? Self.pixel(of: canvas, at: point))?[3] ?? 0) > 128 }
        return (filled(CGPoint(x: side / 2, y: side / 2)), filled(CGPoint(x: 1, y: side / 2)), filled(CGPoint(x: 3, y: 3)))
    }
}

/// A canvas that draws a choice mark's focus ring mask `scale` times its size, in black.
private final class MaskCanvas: NSView {
    let mark: PrefsChoiceMarkButton
    let scale: CGFloat

    init(mark: PrefsChoiceMarkButton, scale: CGFloat) {
        self.mark = mark
        self.scale = scale
        super.init(frame: CGRect(x: 0, y: 0, width: mark.bounds.width * scale, height: mark.bounds.height * scale))
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func draw(_ dirtyRect: NSRect) {
        let transform = NSAffineTransform()
        transform.scale(by: scale)
        transform.concat()
        NSColor.black.setFill()
        mark.drawFocusRingMask()
    }
}
