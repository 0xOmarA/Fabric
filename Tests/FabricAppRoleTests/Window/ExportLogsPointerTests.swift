import AppKit
import FabricAppRole
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// Help › Export Logs…'s sheet under the pointer (hover batch B22, DESIGN C67): its Close button is Fabric's outlined
/// button, never the system push button, so in the sheet's own window it fills `rowHover` only while the pointer is over
/// it, with the pointing hand there, and goes back when the pointer leaves; it still answers Escape and VoiceOver reads
/// it as Close. The pointer moves as AppKit tracks it: Close's enter-and-exit areas get their enter, moves and exit at
/// window points; nothing reaches the screen or the real pointer.
@MainActor
struct ExportLogsPointerTests {
    @Test func closeLightsOnlyWhileThePointerIsOverIt() throws {
        // Arrange
        let sheet = ExportLogsSheet(
            model: LogExportModel(exporter: RecordedExports(), time: ManualTimeSource().timeSource),
            chooser: ChosenFile(url: URL(fileURLWithPath: "/dev/null"))
        ) { _ in }
        let window = SheetWindow(fitting: sheet)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.layoutIfNeeded()
        let close = sheet.closeButton
        let frame = close.convert(close.bounds, to: nil)
        let middle = CGPoint(x: frame.midX, y: frame.midY)
        let outside = CGPoint(x: 10, y: frame.maxY + 60)
        let appearance = DesignAppearance(close.effectiveAppearance)
        let fill = { (state: ContentButtonState) in ContentButtonLook.fill(of: .outlined, in: state, appearance: appearance)?.cgColor }
        let shown = { ContentButtonState.allCases.first { close.layer?.backgroundColor == fill($0) } }

        // Act
        let reached = window.contentView?.hitTest(middle).map { $0 === close || $0.isDescendant(of: close) } ?? false
        let rest = shown()
        try Self.track(close, entering: true, at: middle, in: window)
        let hovered = shown()
        let hand = close.pointerHand.shape(at: middle)
        try Self.track(close, entering: false, at: outside, in: window)
        let after = shown()
        let handOutside = close.pointerHand.shape(at: outside)
        window.close()

        // Assert
        #expect(reached)
        // Close keeps its size on the footer's line, Export Logs… beside it at the trailing corner (C-137).
        #expect(frame.size == CGSize(width: 92, height: 28) && frame.minY == 12, "\(frame)")
        #expect(rest == .rest && hovered == .hovered && after == .rest, "\(String(describing: rest)) \(String(describing: hovered)) \(String(describing: after))")
        #expect(hand == .pointingHand && handOutside == .arrow)
        #expect(close.style == .outlined && close.keyEquivalent == "\u{1b}")
        #expect(close.cell?.accessibilityRole() == .button && close.title == "Close")
    }

    /// Hands `view`'s enter-and-exit areas the pointer coming in (an enter and a move) or going out (an exit) at
    /// `point`, as AppKit does.
    static func track(_ view: NSView, entering: Bool, at point: CGPoint, in window: NSWindow) throws {
        let event = try #require(
            NSEvent.mouseEvent(
                with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                clickCount: 0, pressure: 0))
        for owner in view.trackingAreas.filter({ $0.options.contains(.mouseEnteredAndExited) }).compactMap({ $0.owner as? NSResponder }) {
            if entering {
                owner.mouseEntered(with: event)
                owner.mouseMoved(with: event)
            } else {
                owner.mouseExited(with: event)
            }
        }
    }
}
