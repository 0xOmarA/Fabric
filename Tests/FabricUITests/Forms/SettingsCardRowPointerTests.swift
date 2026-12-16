import AppKit
import FabricComponents
import FabricAPI
import FabricCore
import FabricPlatform
import FabricPresentation
import FabricTestTime
import SwiftUI
import Testing

@testable import FabricUI

/// The rows of Settings' list cards a click chooses, under the pointer (DESIGN 3.24.3, 3.24.13; the lead's rules of
/// 2026-11-13): Devices' device rows and Agents' app rows, each pane in the Settings window as the app lays it out
/// (`SettingsModalController`), the pointer moving through it as AppKit tracks it (`PointerPath`). Only the unchosen row
/// under the pointer takes Slack's hover tint (`rowHover`, `channel-management/023`), the chosen row keeps its tint, the
/// pointing hand shows over every row, and nothing stays lit once the pointer leaves. What is drawn is read from the
/// window's pixels; what the pointer shows from the cursor the rows report to.
@MainActor
struct SettingsCardRowPointerTests {
    /// Devices: the pointer stops on the second, the third and then the chosen first device, and leaves; at each stop
    /// only the row under it lights, both orders of AppKit's exits and enters, light and dark.
    @Test(arguments: PointerPath.Order.allCases, [NSAppearance.Name.aqua, .darkAqua])
    func onlyTheDeviceUnderThePointerLights(order: PointerPath.Order, appearance: NSAppearance.Name) async throws {
        // Arrange
        let window = try await CardRowWindow(pane: .devices(count: 3), appearance: appearance, order: order)

        // Act
        let pass = try window.passOverRows(stops: [1, 2, 0])
        window.close()

        // Assert
        try Self.expectOnlyThePointedRowLit(pass, rows: 3)
    }

    /// Agents: the same pass over the apps card, whose first app is the request a notice named (the chosen row).
    @Test(arguments: PointerPath.Order.allCases, [NSAppearance.Name.aqua, .darkAqua])
    func onlyTheAppUnderThePointerLights(order: PointerPath.Order, appearance: NSAppearance.Name) async throws {
        // Arrange
        let window = try await CardRowWindow(pane: .apps(count: 3), appearance: appearance, order: order)

        // Act
        let pass = try window.passOverRows(stops: [1, 2, 0])
        window.close()

        // Assert
        try Self.expectOnlyThePointedRowLit(pass, rows: 3)
    }

    /// With the pointer resting on a device row in a pane taller than the window, scrolling the pane by one row lights
    /// the row now under the pointer once AppKit sends the move it sends after a scroll, and puts out the one that
    /// scrolled away.
    @Test func scrollingUnderARestingPointerLightsTheDeviceNowUnderIt() async throws {
        // Arrange
        let window = try await CardRowWindow(pane: .devices(count: 16), appearance: .aqua, order: .exitsFirst)
        let geometry = try window.geometry()
        let resting = geometry.pointer(of: 3)

        // Act
        window.move(to: resting)
        let before = try window.read([geometry.probe(of: 3), geometry.probe(of: 4)])
        try window.scroll(by: geometry.pitch)
        let after = try window.read([geometry.probe(of: 3), geometry.probe(of: 2)])
        let hand = window.cursor.shown
        let hovered = try window.drawn([.cardBackground], over: FabricColor.color(.fixed(.rowHover)))
        let rest = try window.drawn([.cardBackground], over: .clear)
        window.close()

        // Assert
        #expect(CardRowWindow.near(before[0], hovered) && CardRowWindow.near(before[1], rest), "before the scroll: \(before)")
        #expect(CardRowWindow.near(after[0], hovered), "the row scrolled under the pointer: \(after[0]) against \(hovered)")
        #expect(CardRowWindow.near(after[1], rest), "the row scrolled away from the pointer: \(after[1]) against \(rest)")
        #expect(hand == .pointingHand)
    }

    /// Moving the pointer within one row changes nothing the pointer shows; moving to the next row is one change, from
    /// the hand to the hand. The counts are printed for the hand-in.
    @Test func movingWithinARowChangesNothing() async throws {
        // Arrange
        let window = try await CardRowWindow(pane: .devices(count: 3), appearance: .aqua, order: .exitsFirst)
        let geometry = try window.geometry()
        window.move(to: geometry.pointer(of: 1))
        let start = window.shapes.count

        // Act
        for step in 1...10 {
            window.move(to: CGPoint(x: geometry.pointer(of: 1).x + CGFloat(step) * 20, y: geometry.pointer(of: 1).y + CGFloat(step % 3) - 1))
        }
        let within = window.shapes.count - start
        window.move(to: geometry.pointer(of: 2))
        let crossing = window.shapes.count - start - within
        window.close()
        print("settings-card-row-cost: 10 moves within one row: \(within) pointer changes; one move to the next row: \(crossing)")

        // Assert
        #expect(within == 0)
        #expect(crossing <= 2)
    }

    /// The colours a pass read, checked: at each stop only an unchosen row under the pointer is `rowHover`, the chosen
    /// first row keeps its tint, every other row is at rest, the hand shows, and after the pointer leaves every row is
    /// as it was at rest and the hand is gone.
    static func expectOnlyThePointedRowLit(_ pass: CardRowPass, rows: Int, sourceLocation: SourceLocation = #_sourceLocation) throws {
        for (stop, drawn) in zip(pass.stops, pass.seen) {
            for row in 0..<rows {
                let expected = row == 0 ? pass.chosen : row == stop ? pass.hovered : pass.rest
                #expect(
                    CardRowWindow.near(drawn[row], expected), "row \(row) with the pointer on row \(stop): \(drawn[row]) against \(expected)",
                    sourceLocation: sourceLocation)
            }
        }
        #expect(pass.hands.allSatisfy { $0 == .pointingHand }, "\(pass.hands)", sourceLocation: sourceLocation)
        #expect(zip(pass.after, pass.atRest).allSatisfy { CardRowWindow.near($0, $1) }, "kept a look: \(pass.after) against \(pass.atRest)", sourceLocation: sourceLocation)
        #expect(pass.handAfter == nil, sourceLocation: sourceLocation)
        #expect(!CardRowWindow.near(pass.hovered, pass.rest) && !CardRowWindow.near(pass.chosen, pass.hovered), sourceLocation: sourceLocation)
    }
}

/// What one pass of the pointer over a card's rows read.
struct CardRowPass {
    /// The rows the pointer stopped on, in order.
    let stops: [Int]
    /// Each row's colour before the pointer came.
    let atRest: [[CGFloat]]
    /// Each row's colour at each stop.
    let seen: [[[CGFloat]]]
    /// What the pointer showed at each stop.
    let hands: [PointerShape?]
    /// Each row's colour once the pointer left for empty space.
    let after: [[CGFloat]]
    /// What the pointer showed then.
    let handAfter: PointerShape?
    /// A row's colours: hovered, chosen and at rest.
    let hovered: [CGFloat]
    let chosen: [CGFloat]
    let rest: [CGFloat]
}

/// Where a card's rows are in the window, found from the chosen first row's tint.
struct CardRowGeometry {
    /// The x of the probes: inside the plate, clear of the row's text and icon.
    let probeX: CGFloat
    /// The x where the pointer rests on a row.
    let pointerX: CGFloat
    /// The middle of the first row's plate, in window coordinates (bottom-up).
    let firstMid: CGFloat
    /// From one row to the next.
    let pitch: CGFloat

    /// Where row `index`'s plate is read.
    func probe(of index: Int) -> CGPoint {
        CGPoint(x: probeX, y: firstMid - CGFloat(index) * pitch)
    }

    /// Where the pointer rests on row `index`.
    func pointer(of index: Int) -> CGPoint {
        CGPoint(x: pointerX, y: firstMid - CGFloat(index) * pitch)
    }
}

/// The Settings window's content controller at the window's size in a borderless window that is never shown, its
/// content column holding the Devices tab or the Agents pane, the pointer moving through it.
@MainActor
final class CardRowWindow {
    /// Which pane the column holds.
    enum Pane {
        /// Devices with `count` devices, This Mac first and chosen.
        case devices(count: Int)
        /// Agents with `count` apps, the first the chosen request.
        case apps(count: Int)
    }

    let window: NSWindow
    let modal: SettingsModalController
    let pointer: PointerPath
    /// The rows' cursor.
    let cursor = PointerCursor()
    /// The shapes the rows showed, in order.
    private(set) var shapes: [PointerShape] = []
    /// The models, kept for the window's life.
    private let models: [AnyObject]
    /// The chosen row's plate: the Security card's selection on Devices (C-335), the list card's tint on Agents.
    private let chosenTint: ColourRole

    /// The leading edge of the pane's sections in the window.
    static let paneLeading = AppKitSettingsNavigationTable.railWidth + SettingsWindowMetrics.leadingInset

    init(pane: Pane, appearance: NSAppearance.Name, order: PointerPath.Order) async throws {
        switch pane {
        case .devices: chosenTint = .prefsNavSelected
        case .apps: chosenTint = .selectedCardTint
        }
        let settings = SettingsModel()
        settings.select(.notifications)
        let cursor = cursor
        let paneBody: SettingsPaneBody
        switch pane {
        case .devices(let count):
            let sessions = try (0..<count).map { index in
                DeviceSession(
                    id: try DeviceId("DEVICE\(index)"), name: UserText(index == 0 ? "This Mac" : "Phone \(index)"), lastSeen: nil, isCurrent: index == 0)
            }
            let model = SessionsModel(manager: ScriptedDeviceManager(listing: .listed(sessions)), stages: UIAStageModel(time: ManualTimeSource().timeSource), time: ManualTimeSource().timeSource)
            model.load()
            await model.settled()
            models = [model]
            paneBody = .devices(model, open: { _ in })
        case .apps(let count):
            let rows = (0..<count).map { index in
                index == 0
                    ? AgentAppRow(id: "req\(index)", name: "App \(index)", status: AgentsCopy.waiting, request: "req\(index)")
                    : AgentAppRow(id: "app\(index)", name: "App \(index)", status: AgentsCopy.canRead)
            }
            var facts = AgentsFacts(access: .known(true), apps: .listed(rows), helperPath: "/Applications/Fabric.app/Contents/Helpers/fabric-agent")
            facts.selectedRequest = "req0"
            let model = AgentsPaneModel(facts: facts) { _ in }
            models = [model]
            paneBody = .agents(model)
        }
        let content = SettingsColumnContent { _ in paneBody }
        let columns = SettingsColumnsController(model: settings, content: content, addAccount: {})
        columns.column.view = NSHostingView(rootView: SettingsColumnView(model: settings, content: content).environment(\.prefsPointerCursor, cursor))
        modal = SettingsModalController(columns: columns) {}
        modal.pointerCursor = PointerCursor()
        let size = NSSize(width: SettingsWindowMetrics.windowWidth, height: SettingsWindowMetrics.windowHeight)
        window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.colorSpace = .sRGB
        window.appearance = NSAppearance(named: appearance)
        window.contentViewController = modal
        window.setContentSize(size)
        window.layoutIfNeeded()
        modal.view.layoutSubtreeIfNeeded()
        SuiteDriverCommands.announced = false
        _ = await withCheckedContinuation { (done: CheckedContinuation<Int, Never>) in
            SuiteDriverCommands.prepare(NSApplication.shared) { done.resume(returning: $0) }
        }
        pointer = PointerPath(window: window, order: order)
        cursor.show = { [weak self] in self?.shapes.append($0) }
        modal.pointerCursor?.show = { _ in }
    }

    /// The root view, the window's size.
    var root: NSView { modal.view }

    /// A point in empty space in the content column, right of every card.
    var empty: CGPoint { CGPoint(x: SettingsWindowMetrics.windowWidth - 20, y: 20) }

    /// The rows' places, found by reading down the plate's edge for the chosen first row's plate.
    func geometry() throws -> CardRowGeometry {
        let probeX = Self.paneLeading + 8
        let chosen = try drawn([.cardBackground], over: FabricColor.color(.fixed(chosenTint)))
        let bitmap = try snapshot()
        let column = stride(from: root.bounds.height - 1, through: 1, by: -0.5).filter { y in
            Self.near(Self.sample(bitmap, of: root, at: CGPoint(x: probeX, y: y)) ?? [], chosen)
        }
        guard let top = column.first, let bottom = column.last, top - bottom > 20 else {
            throw CardRowWindowError.noChosenRow
        }
        let plate = top - bottom + 0.5
        // A plate stands 2 pt in from its row's top and bottom, and a 1 pt hairline separates the rows.
        return CardRowGeometry(probeX: probeX, pointerX: Self.paneLeading + 200, firstMid: (top + bottom) / 2, pitch: plate + 4 + 1)
    }

    /// Rests the pointer on each of `stops` in turn, reading every row's plate, then leaves for empty space.
    func passOverRows(stops: [Int]) throws -> CardRowPass {
        let geometry = try geometry()
        let rows = (stops.max() ?? 0) + 1
        let centers = try (0..<rows).map { index -> CGFloat in
            guard chosenTint == .selectedCardTint else { return geometry.probe(of: index).y }
            let root = try #require(AccessibilityElement(window))
            var frame: CGRect?
            var visibleButtons: [String] = []
            SuiteDriverCommands.walk([root], depth: 60) { node in
                let element = node.element
                if element.role == "AXButton" {
                    visibleButtons.append(contentsOf: element.labels)
                    if element.labels.contains(where: { $0.hasPrefix("App " + String(index) + ",") }) { frame = element.frame }
                }
                return frame == nil
            }
            return window.convertFromScreen(try #require(frame, "App \(index) among \(visibleButtons)")).midY
        }
        let probes = centers.map { CGPoint(x: geometry.probeX, y: $0) }
        let atRest = try read(probes)
        var seen: [[[CGFloat]]] = []
        var hands: [PointerShape?] = []
        for stop in stops {
            move(to: CGPoint(x: geometry.pointerX, y: centers[stop]))
            seen.append(try read(probes))
            hands.append(cursor.shown)
        }
        move(to: empty)
        let after = try read(probes)
        return CardRowPass(
            stops: stops, atRest: atRest, seen: seen, hands: hands, after: after, handAfter: cursor.shown,
            hovered: try drawn([.cardBackground], over: FabricColor.color(.fixed(.rowHover))),
            chosen: try drawn([.cardBackground], over: FabricColor.color(.fixed(chosenTint))), rest: try drawn([.cardBackground], over: .clear))
    }

    /// Moves the pointer to `point` (window coordinates).
    func move(to point: CGPoint) {
        pointer.move(to: point)
        root.layoutSubtreeIfNeeded()
    }

    /// Scrolls the content column down by `distance` under the resting pointer, then hands the views the move AppKit
    /// sends after a scroll.
    func scroll(by distance: CGFloat) throws {
        let scrolls = Self.descendants(of: root).compactMap { $0 as? NSScrollView }
        let scroll = try #require(
            scrolls.first { $0.convert($0.bounds, to: nil).minX >= AppKitSettingsNavigationTable.railWidth - 1 },
            "the content column's scroll view: \(scrolls.map { $0.convert($0.bounds, to: nil) })")
        scroll.contentView.scroll(to: CGPoint(x: 0, y: scroll.contentView.bounds.origin.y + (scroll.contentView.isFlipped ? distance : -distance)))
        scroll.reflectScrolledClipView(scroll.contentView)
        root.layoutSubtreeIfNeeded()
        pointer.settle()
        root.layoutSubtreeIfNeeded()
    }

    /// The colours drawn at `points` (window coordinates), in sRGB, 0 to 255.
    func read(_ points: [CGPoint]) throws -> [[CGFloat]] {
        let bitmap = try snapshot()
        return try points.map { try Self.colour(in: bitmap, of: root, at: root.convert($0, from: nil)) }
    }

    /// The window's root as drawn now.
    private func snapshot() throws -> NSBitmapImageRep {
        root.layoutSubtreeIfNeeded()
        let rep = try #require(root.bitmapImageRepForCachingDisplay(in: root.bounds))
        root.cacheDisplay(in: root.bounds, to: rep)
        return rep
    }

    /// The colour of `bitmap`, a drawing of `view`, at `point` in `view`'s coordinates.
    static func colour(in bitmap: NSBitmapImageRep, of view: NSView, at point: CGPoint) throws -> [CGFloat] {
        try #require(sample(bitmap, of: view, at: point), "no pixel at \(point)")
    }

    /// The colour of `bitmap`, a drawing of `view`, at `point` in `view`'s coordinates, or nil outside it.
    static func sample(_ bitmap: NSBitmapImageRep, of view: NSView, at point: CGPoint) -> [CGFloat]? {
        let scale = CGFloat(bitmap.pixelsWide) / view.bounds.width
        let top = view.isFlipped ? point.y : view.bounds.height - point.y
        let x = Int(point.x * scale)
        let y = Int(top * scale)
        guard (0..<bitmap.pixelsWide).contains(x), (0..<bitmap.pixelsHigh).contains(y), let colour = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else {
            return nil
        }
        return [colour.redComponent, colour.greenComponent, colour.blueComponent].map { ($0 * 255).rounded() }
    }

    /// What `fill` draws over the `base` roles in this window's appearance, read through the same path.
    func drawn(_ base: [ColourRole], over fill: NSColor) throws -> [CGFloat] {
        let layers = base.map { FabricColor.color(.fixed($0)) } + [fill]
        let swatch = ZStack { ForEach(layers.indices, id: \.self) { Rectangle().fill(Color(nsColor: layers[$0])) } }.frame(width: 20, height: 20)
        let twin = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 20, height: 20), styleMask: [.borderless], backing: .buffered, defer: true)
        twin.isReleasedWhenClosed = false
        twin.colorSpace = window.colorSpace
        twin.appearance = window.appearance
        let host = NSHostingView(rootView: swatch)
        twin.contentView = host
        host.setFrameSize(CGSize(width: 20, height: 20))
        host.layoutSubtreeIfNeeded()
        defer { twin.close() }
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let colour = try #require(rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2)?.usingColorSpace(.sRGB))
        return [colour.redComponent, colour.greenComponent, colour.blueComponent].map { ($0 * 255).rounded() }
    }

    /// Every view under `view`, itself included.
    static func descendants(of view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { descendants(of: $0) }
    }

    /// Whether two colours are within 2 of 255 on every channel.
    static func near(_ one: [CGFloat], _ other: [CGFloat]) -> Bool {
        one.count == other.count && zip(one, other).allSatisfy { abs($0 - $1) <= 2 }
    }

    func close() {
        window.close()
    }
}

/// Why the rows could not be found.
enum CardRowWindowError: Error {
    /// No chosen row's tint was drawn down the plate's edge.
    case noChosenRow
}
