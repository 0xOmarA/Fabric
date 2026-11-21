import AppKit
import FabricCore
import FabricPresentation
import Testing

@testable import FabricUI

/// Outside the timeline too, nothing shows its hover under something that lies over it and takes the click: with the
/// Delete modal's scrim or a health line's clear card layer over the window, the pointer crossing the list's scope
/// button and header button, the conversation header's buttons, a details pill, a content button and the members list hovers
/// none of them; once the overlay goes, the pointer's next move hovers what is under it. Each view's hover is read
/// from what drives its look. The pointer walks the real views in a window (`PointerPath`).
@MainActor
@Suite(.serialized)
struct HoverUnderOverlaysTests {
    /// The overlays, each shown over the window's content and taken away.
    enum Overlay: CaseIterable, CustomStringConvertible {
        case deleteModal
        case healthCard

        var description: String {
            switch self {
            case .deleteModal: "the Delete modal's scrim"
            case .healthCard: "a health line's card layer"
            }
        }
    }

    @Test(arguments: Overlay.allCases)
    func nothingShowsItsHoverUnderAnOverlay(overlay: Overlay) throws {
        // Arrange
        let scene = try Scene()
        let pointer = PointerPath(window: scene.window)
        let before = scene.hoveredWhilePassing(pointer)
        let close = try scene.show(overlay)

        // Act
        let under = scene.hoveredWhilePassing(pointer)
        close()
        let after = scene.hoveredWhilePassing(pointer)
        scene.window.close()

        // Assert
        let all = scene.names
        #expect(before == all, "\(before)")
        #expect(under.isEmpty, "hovered under \(overlay): \(under)")
        #expect(after == all, "\(after)")
    }
    /// Covering and revealing a window point changes individual hover faces without another pointer event.
    @Test func stationaryPointRefreshesWhenAnOverlayChangesTheHit() {
        // Arrange
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 220, height: 120), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let root = NSView(frame: CGRect(x: 0, y: 0, width: 220, height: 120))
        let control = HoverProbe(frame: CGRect(x: 20, y: 20, width: 40, height: 28))
        let scrim = NSView(frame: root.bounds)
        let pointer = CGPoint(x: 37, y: 33)
        window.contentView = root
        control.wantsLayer = true
        root.addSubview(control)
        control.tracker.install(on: control)

        // Act
        PointerHover.refresh(in: window, at: pointer)
        let before = control.tracker.isHovered
        root.addSubview(scrim, positioned: .above, relativeTo: control)
        PointerHover.refresh(in: window, at: pointer)
        let covered = control.tracker.isHovered
        scrim.removeFromSuperview()
        PointerHover.refresh(in: window, at: pointer)
        let after = control.tracker.isHovered
        let duration = control.layer?.animation(forKey: "fabric.control-hover.fill")?.duration
        let faces = control.faces
        window.close()

        // Assert
        #expect(before && !covered && after)
        #expect(faces == [true, false, true] && duration == 0.15)
    }

    /// Search hides its panel in place. The Files tab changes ink without waiting for the next pointer event.
    @Test func hidingSearchPanelRestoresTheFilesTabUnderAStationaryPointer() {
        // Arrange
        let window = StationaryHoverWindow()
        let root = FieldView(state: FieldState(options: .fixed(.standard)), frame: CGRect(x: 0, y: 0, width: 220, height: 120))
        let tab = HeaderTabButton()
        tab.frame = CGRect(x: 80, y: 32, width: 46, height: 16)
        tab.title = "Files"
        tab.contentTintColor = .gray
        tab.hoverInk = .blue
        tab.wantsLayer = true
        let searchPanel = NSView(frame: CGRect(x: 60, y: 15, width: 140, height: 75))
        window.contentView = root
        root.addSubview(tab)
        tab.updateTrackingAreas()
        window.pointer = tab.convert(CGPoint(x: 21, y: 8), to: nil)
        root.layoutSubtreeIfNeeded()
        let before = tab.drawnInk

        // Act
        root.addSubview(searchPanel, positioned: .above, relativeTo: nil)
        root.layoutSubtreeIfNeeded()
        let covered = tab.drawnInk
        searchPanel.isHidden = true
        let revealed = tab.drawnInk
        let duration = tab.layer?.animation(forKey: "fabric.control-hover.fill")?.duration
        window.pointer.x += 1
        PointerHover.refresh(in: window)
        let afterMove = tab.drawnInk
        window.close()

        // Assert
        #expect(before == .blue && covered == .gray)
        #expect(revealed == .blue && afterMove == .blue && duration == 0.15)
        #expect(root.subviews.contains { $0 === searchPanel } && searchPanel.isHidden)
    }

    /// The list's scope button and header button show the pointing hand while hovered and the arrow once the pointer
    /// leaves them.
    @Test func listHeaderButtonsShowThePointingHand() throws {
        // Arrange
        let scene = try Scene()
        let pointer = PointerPath(window: scene.window)
        var shapes: [String: [PointerShape]] = [:]
        scene.scope.pointerCursor.show = { shapes["scope", default: []].append($0) }
        scene.listButton.pointerCursor.show = { shapes["list button", default: []].append($0) }

        // Act
        _ = scene.hoveredWhilePassing(pointer)
        scene.window.close()

        // Assert
        #expect(shapes["scope"] == [.pointingHand, .arrow] && shapes["list button"] == [.pointingHand, .arrow], "\(shapes)")
    }
}

/// The key window supplies AppKit's local pointer without ordering a window on screen.
@MainActor
private final class StationaryHoverWindow: NSWindow {
    /// The point returned by the window throughout layout and the panel visibility change.
    var pointer = CGPoint.zero

    /// A deferred window that the test can hit-test without activating the process.
    init() {
        super.init(contentRect: CGRect(x: 0, y: 0, width: 220, height: 120), styleMask: [.titled], backing: .buffered, defer: true)
        isReleasedWhenClosed = false
    }

    /// The test takes the same path as a visible key window.
    override var isVisible: Bool { true }
    /// The test owns the local pointer in this key window.
    override var isKeyWindow: Bool { true }
    /// The stationary point in window coordinates.
    override var mouseLocationOutsideOfEventStream: CGPoint { pointer }
}

/// A window holding one of each view: the list's scope button and a header button, the conversation header's glyph button, button
/// box and title button, a details pill, a content button and the members list.
@MainActor
private final class Scene {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: true)
    let scope = ListScopeButton(frame: NSRect(x: 10, y: 460, width: 160, height: 28))
    let listButton = ListHeaderButton()
    let glyph = HeaderGlyphButton()
    let box = HeaderButtonBox()
    let title = HeaderTitleButton()
    let pill = DetailsPillButton(symbol: .xmark, title: "Mute")
    let content = ContentButton(title: "Send Request", style: .green)
    let members = DetailsMembersView { _ in }
    var titleHovered = false

    /// The views' names, in the order they are crossed.
    let names = ["scope", "list button", "glyph", "box", "title", "pill", "content", "member"]

    init() throws {
        window.isReleasedWhenClosed = false
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        window.contentView = host
        listButton.frame = NSRect(x: 200, y: 460, width: 28, height: 28)
        glyph.frame = NSRect(x: 300, y: 540, width: 28, height: 28)
        box.frame = NSRect(x: 340, y: 540, width: 60, height: 28)
        title.frame = NSRect(x: 420, y: 540, width: 120, height: 28)
        title.hovered = { [weak self] in self?.titleHovered = $0 }
        pill.setFrameOrigin(NSPoint(x: 300, y: 480))
        content.setFrameOrigin(NSPoint(x: 420, y: 480))
        members.frame = NSRect(x: 300, y: 20, width: 480, height: 400)
        members.show(try DetailsMembersViewTests.content(members: 5))
        for view in [scope, listButton, glyph, box, title, pill, content, members] as [NSView] {
            host.addSubview(view)
        }
        window.layoutIfNeeded()
        members.layoutSubtreeIfNeeded()
    }

    /// The point at the middle of each view, in `names`' order (the members list's: its first member row).
    func points() -> [CGPoint] {
        let middle = { (view: NSView) -> CGPoint in
            let frame = view.convert(view.bounds, to: nil)
            return CGPoint(x: frame.midX, y: frame.midY)
        }
        let memberRow = members.rows.firstIndex { if case .member = $0 { true } else { false } } ?? 0
        let rect = members.table.rect(ofRow: memberRow)
        let member = members.table.convert(CGPoint(x: rect.midX, y: rect.midY), to: nil)
        return [scope, listButton, glyph, box, title, pill, content].map(middle) + [member]
    }

    /// The names of the views that showed their hover while the pointer passed over each, one point to the next and
    /// 2 pt on, ending outside every view.
    func hoveredWhilePassing(_ pointer: PointerPath) -> [String] {
        var hovered: [String] = []
        for (name, point) in zip(names, points()) {
            pointer.move(to: point)
            pointer.move(to: CGPoint(x: point.x + 2, y: point.y))
            if isHovered(name) {
                hovered.append(name)
            }
        }
        pointer.move(to: CGPoint(x: 790, y: 590))
        return hovered
    }

    /// Whether the view named `name` shows its hover.
    func isHovered(_ name: String) -> Bool {
        let tracker = { (view: NSView) -> Bool in
            (view.trackingAreas.first { $0.owner is PointerHover }?.owner as? PointerHover)?.isHovered == true
        }
        switch name {
        case "scope": return tracker(scope)
        case "list button": return tracker(listButton)
        case "glyph": return glyph.isHovered
        case "box": return box.isHovered
        case "title": return titleHovered
        case "pill": return tracker(pill)
        case "content": return content.isHovered
        default: return members.hoveredRow != nil
        }
    }

    /// Shows `overlay` over the window's content; the closure takes it away.
    func show(_ overlay: HoverUnderOverlaysTests.Overlay) throws -> () -> Void {
        switch overlay {
        case .deleteModal:
            let preview = MessagePreview(sender: "Noor", senderID: "@noor:example.org", time: "10:00 AM", text: "hello")
            let modal = try #require(DeleteMessageModal.show(preview, in: window) { _ in })
            return { modal.close(confirmed: false) }
        case .healthCard:
            let host = try #require(window.contentView)
            let card = NSViewController()
            card.view = NSView(frame: NSRect(x: 0, y: 0, width: HealthDetailSurface.width, height: 60))
            let surface = HealthDetailSurface(content: card, label: "Details") { _ in }
            surface.hostWindow = window
            surface.runsDown = host.isFlipped
            surface.frame = host.bounds
            host.addSubview(surface)
            surface.place(beside: CGRect(x: 600, y: 500, width: 10, height: 10))
            return { surface.close() }
        }
    }
}

/// An individual control that records the model without installing a system cursor.
@MainActor
private final class HoverProbe: NSView, PointerHoverable {
    /// Receives layout refreshes throughout the window's key-state changes.
    let tracker = PointerHover(activity: .activeAlways)
    /// The hover faces the view has displayed.
    private(set) var faces: [Bool] = []

    /// Records a changed model.
    func pointerHoverChanged(_ hovered: Bool) {
        faces.append(hovered)
        layer?.backgroundColor = hovered ? NSColor.blue.cgColor : nil
    }
}
