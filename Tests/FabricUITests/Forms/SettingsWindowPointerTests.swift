import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import SwiftUI
import Testing

@testable import FabricUI

/// The Settings window as the app lays it out (`SettingsModalController`: the modal header over the pane list and the
/// content column), with the pointer moving through it as AppKit tracks it (`PointerPath`): at each stop only the
/// control under the pointer draws its hover look (the pane row's pill, the close ×'s plate, a bordered or green
/// button's fill) and shows the pointing hand, and when the pointer leaves for empty space every control is back at
/// rest. What is drawn is read from the window's pixels; what the pointer shows from the cursors the controls report to.
@MainActor
struct SettingsWindowPointerTests {
    /// One pass through the window's controls, both orders of AppKit's exits and enters, light and dark.
    @Test(arguments: PointerPath.Order.allCases, [NSAppearance.Name.aqua, .darkAqua])
    func onlyTheControlUnderThePointerLightsInTheRealWindow(order: PointerPath.Order, appearance: NSAppearance.Name) throws {
        // Arrange
        let window = try SettingsPointerWindow(appearance: appearance, order: order)
        let probes = try window.probes()
        let rest = try window.read(probes)

        // Act
        var seen: [String: [String: [CGFloat]]] = [:]
        var hands: [String: PointerShape?] = [:]
        for stop in SettingsPointerWindow.Stop.allCases {
            window.move(to: try window.point(of: stop))
            seen[stop.rawValue] = try window.read(probes)
            hands[stop.rawValue] = window.hand(at: stop)
        }
        window.move(to: window.empty)
        let after = try window.read(probes)
        let handAfter = window.cursor.shown
        let headerAfter = window.headerCursor.shown
        window.close()

        // Assert
        for stop in SettingsPointerWindow.Stop.allCases {
            let drawn = try #require(seen[stop.rawValue])
            for probe in SettingsPointerWindow.Stop.allCases {
                let same = SettingsPointerWindow.near(drawn[probe.rawValue] ?? [], rest[probe.rawValue] ?? [])
                if probe == stop, stop.lights {
                    #expect(!same, "\(stop.rawValue) did not light under the pointer: \(drawn[probe.rawValue] ?? []) at rest \(rest[probe.rawValue] ?? [])")
                } else {
                    #expect(same, "\(probe.rawValue) changed while the pointer was on \(stop.rawValue): \(drawn[probe.rawValue] ?? []) against \(rest[probe.rawValue] ?? [])")
                }
            }
            #expect(hands[stop.rawValue] == .pointingHand, "\(stop.rawValue) showed \(String(describing: hands[stop.rawValue]))")
        }
        let hovered = try #require(seen[SettingsPointerWindow.Stop.bordered.rawValue]?[SettingsPointerWindow.Stop.bordered.rawValue])
        #expect(SettingsPointerWindow.near(hovered, try window.drawn([.cardBackground], over: PrefsButtonStyle.fill(of: .standard, in: .hovered, enabled: true, contrast: .standard))), "\(hovered)")
        for probe in SettingsPointerWindow.Stop.allCases {
            #expect(SettingsPointerWindow.near(after[probe.rawValue] ?? [], rest[probe.rawValue] ?? []), "\(probe.rawValue) kept a look after the pointer left")
        }
        #expect(handAfter == nil && headerAfter == nil)
    }
}

/// The Settings window's content controller at the window's size in a borderless window that is never shown, its
/// Notifications pane holding real Settings rows, the pointer moving through it.
@MainActor
private final class SettingsPointerWindow {
    /// Where the pointer stops, each a control of a different part of the window.
    enum Stop: String, CaseIterable {
        /// An unchosen pane row of the pane list (Appearance).
        case paneRow
        /// The window header's close ×.
        case close
        /// A bordered button in the pane.
        case bordered
        /// A green button in the pane.
        case green
        /// A checkbox's title, which a click toggles: the hand and no hover look.
        case checkboxTitle

        /// Whether the control draws a hover look.
        var lights: Bool {
            self != .checkboxTitle
        }
    }

    let window: NSWindow
    let modal: SettingsModalController
    let pointer: PointerPath
    /// The pane's controls' cursor.
    let cursor = PointerCursor()
    /// The header's close ×'s cursor.
    let headerCursor = PointerCursor()
    /// The pane row's cursor; its `cursorUpdate` is handed to it, as `PointerPath` sends none.
    private var rowView: SettingsPaneRowView?

    /// The top of the pane's rows in the window, from its top edge.
    static let paneTop = SettingsModalController.headerHeight + SettingsColumnMetrics.top
    /// The leading edge of the pane's rows in the window.
    static let paneLeading = SettingsListMetrics.width + SettingsColumnMetrics.leadingInset
    /// From one row of the pane to the next.
    static let pitch: CGFloat = 56

    init(appearance: NSAppearance.Name, order: PointerPath.Order) throws {
        let model = SettingsModel()
        model.showAccounts([
            SettingsAccount(
                key: try AccountKey("0123456789abcdef0123456789abcdef"), userId: try UserId("@ava:example.org"), displayName: UserText("Ava Chen"),
                access: .member)
        ])
        model.select(.notifications)
        let cursor = cursor
        let columns = SettingsColumnsController(model: model, content: SettingsColumnContent { _ in .line("") }, addAccount: {})
        // This pointer fixture deliberately puts three unrelated controls in the same column.
        columns.column.view = NSHostingView(rootView: SettingsPaneLayout(
            identity: model.pane.row, header: Optional<EmptyView>.none, notice: Optional<EmptyView>.none,
            surface: Color(nsColor: FabricColor.color(.cardBackground)), separator: Color(nsColor: FabricColor.color(.hairline))
        ) {
            VStack(alignment: .leading, spacing: Self.pitch - PrefsButtonStyle.height) {
                Button("Clear Media Cache…") {}.buttonStyle(PrefsButtonStyle()).fixedSize()
                Button("Continue") {}.buttonStyle(PrefsButtonStyle(.primary)).fixedSize()
                PrefsCheckboxRow("Show link previews", isOn: .constant(true))
            }
        }.environment(\.prefsPointerCursor, cursor))
        modal = SettingsModalController(columns: columns) {}
        modal.pointerCursor = headerCursor
        let size = NSSize(width: SettingsColumnMetrics.windowWidth, height: SettingsColumnMetrics.windowHeight)
        window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.colorSpace = .sRGB
        window.appearance = NSAppearance(named: appearance)
        window.contentViewController = modal
        window.setContentSize(size)
        window.layoutIfNeeded()
        columns.list.refresh()
        modal.view.layoutSubtreeIfNeeded()
        pointer = PointerPath(window: window, order: order)
        cursor.show = { _ in }
        headerCursor.show = { _ in }
    }

    /// The root view, unflipped, the window's size.
    var root: NSView { modal.view }

    /// A point in empty space in the content column, under every row.
    var empty: CGPoint { windowPoint(x: SettingsColumnMetrics.windowWidth - 40, top: SettingsColumnMetrics.windowHeight - 40) }

    /// `top` points under the window's top edge and `x` in, in window coordinates.
    func windowPoint(x: CGFloat, top: CGFloat) -> CGPoint {
        CGPoint(x: x, y: root.bounds.height - top)
    }

    /// The pane list's row for Appearance and its rect in window coordinates.
    func paneRow() throws -> (view: SettingsPaneRowView, rect: CGRect) {
        let list = modal.columns.list
        let index = try #require(list.rows.firstIndex(of: .pane(.appearance)))
        let view = try #require(list.table.rowView(atRow: index, makeIfNecessary: false) as? SettingsPaneRowView)
        return (view, view.convert(view.pill, to: nil))
    }

    /// Where the pointer rests on `stop`, in window coordinates.
    func point(of stop: Stop) throws -> CGPoint {
        switch stop {
        case .paneRow: let rect = try paneRow().rect; return CGPoint(x: rect.midX, y: rect.midY)
        case .close: return windowPoint(x: SettingsColumnMetrics.windowWidth - SettingsColumnMetrics.closeCentre, top: SettingsColumnMetrics.modalHeader / 2)
        case .bordered: return windowPoint(x: Self.paneLeading + 40, top: Self.paneTop + PrefsButtonStyle.height / 2)
        case .green: return windowPoint(x: Self.paneLeading + 40, top: Self.paneTop + Self.pitch + PrefsButtonStyle.height / 2)
        case .checkboxTitle:
            return windowPoint(x: Self.paneLeading + PrefsChoiceMark.titleIndent + 30, top: Self.paneTop + 2 * Self.pitch + PrefsCheckboxRow.pitch / 2 - 2)
        }
    }

    /// Where each stop's look is read: the pane row's pill 6 pt in, the close ×'s plate clear of its glyph, a button's
    /// fill 6 pt in, and the checkbox title's line beside the words.
    func probes() throws -> [String: CGPoint] {
        let row = try paneRow().rect
        let close = try point(of: .close)
        return [
            Stop.paneRow.rawValue: CGPoint(x: row.minX + 6, y: row.midY),
            Stop.close.rawValue: CGPoint(x: close.x - 11, y: close.y),
            Stop.bordered.rawValue: CGPoint(x: Self.paneLeading + 6, y: try point(of: .bordered).y),
            Stop.green.rawValue: CGPoint(x: Self.paneLeading + 6, y: try point(of: .green).y),
            Stop.checkboxTitle.rawValue: CGPoint(x: Self.paneLeading + 250, y: try point(of: .checkboxTitle).y),
        ]
    }

    /// Moves the pointer to `point` (window coordinates), and hands the pane row the cursor update AppKit sends there.
    func move(to point: CGPoint) {
        pointer.move(to: point)
        if let (view, rect) = try? paneRow() {
            if rowView !== view {
                view.cursor.show = { _ in }
                rowView = view
            }
            if rect.contains(point), let event = NSEvent.mouseEvent(
                with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                clickCount: 0, pressure: 0)
            {
                view.cursorUpdate(with: event)
            }
        }
    }

    /// What `stop`'s control shows now.
    func hand(at stop: Stop) -> PointerShape? {
        switch stop {
        case .paneRow: rowView?.cursor.shown
        case .close: headerCursor.shown
        case .bordered, .green, .checkboxTitle: cursor.shown
        }
    }

    /// The colours drawn at `probes` (window coordinates), in sRGB, 0 to 255.
    func read(_ probes: [String: CGPoint]) throws -> [String: [CGFloat]] {
        root.layoutSubtreeIfNeeded()
        let rep = try #require(root.bitmapImageRepForCachingDisplay(in: root.bounds))
        root.cacheDisplay(in: root.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / root.bounds.width
        return try probes.mapValues { point in
            let local = root.convert(point, from: nil)
            let top = root.isFlipped ? local.y : root.bounds.height - local.y
            let colour = try #require(rep.colorAt(x: Int(local.x * scale), y: Int(top * scale))?.usingColorSpace(.sRGB))
            return [colour.redComponent, colour.greenComponent, colour.blueComponent].map { ($0 * 255).rounded() }
        }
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

    /// Whether two colours are within 3 of 255 on every channel.
    static func near(_ one: [CGFloat], _ other: [CGFloat]) -> Bool {
        one.count == other.count && zip(one, other).allSatisfy { abs($0 - $1) <= 3 }
    }

    func close() {
        window.close()
    }
}
