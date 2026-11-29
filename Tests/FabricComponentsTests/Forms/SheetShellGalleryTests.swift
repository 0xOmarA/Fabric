import AppKit
import FabricComponents
import SwiftUI
import Testing

/// Offscreen geometry of the shared sheet in each supported size and appearance.
@MainActor
struct SheetShellGalleryTests {
    /// Every size keeps its insets and action order when content grows and shrinks on one host.
    @Test(arguments: SheetShellSize.allCases.filter { $0 != .logExport }, ComponentGalleryAppearance.allCases)
    func sheetFitsEachState(size: SheetShellSize, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let width: CGFloat = switch size {
        case .compact: 420
        case .verification: 560
        case .report: 460
        case .logExport: 480
        case .standard: 520
        case .wideTable: 720
        case .signInCode: 440
        case .naming: 400
        case .confirmation: 480
        }
        let verification = size == .verification
        let headerHeight: CGFloat = 28
        let bodyGap: CGFloat = verification ? 16 : 20
        let shortHeight = 48 + headerHeight + bodyGap + 36 + 24 + 32
        let tallHeight = shortHeight + 12 + 210
        let host = NSHostingController(rootView: Sample(size: size, state: .short))
        let native = try #require(NSAppearance(named: appearance.appearance))
        host.view.appearance = native

        // Act
        let short = Self.layout(host)
        host.rootView = Sample(size: size, state: .busy)
        let busy = Self.layout(host)
        host.rootView = Sample(size: size, state: .finished)
        let finished = Self.layout(host)
        host.rootView = Sample(size: size, state: .withoutActions)
        let withoutActions = Self.layout(host)

        // Assert
        #expect(short.size == CGSize(width: width, height: shortHeight))
        #expect(busy.size == CGSize(width: width, height: tallHeight))
        #expect(finished.size == short.size)
        try Self.expectPosition("heading", x: 24, top: 28, in: short)
        try Self.expectPosition("body", x: 24, top: 24 + headerHeight + bodyGap, in: short)
        try Self.expectPosition("confirm", x: width - 104, top: shortHeight - 56, in: short)
        try Self.expectPosition("confirm", x: width - 104, top: tallHeight - 56, in: busy)
        #expect(busy.views["extra"] != nil)
        #expect(finished.views["extra"] == nil)
        #expect(finished.views["cancel"] == nil)
        #expect(withoutActions.views["cancel"] == nil && withoutActions.views["confirm"] == nil)
        try Self.expectPosition("close", x: width - 50, top: 24, in: short)
        try Self.expectPosition("cancel", x: width - 176, top: shortHeight - 56, in: short)
        try Self.expectPosition("utility", x: 24, top: tallHeight - 56, in: busy)
        #expect(short.views["utility"] == nil)
        #expect(withoutActions.size == CGSize(width: width, height: shortHeight - 32))
        try Self.expectPosition("close", x: width - 50, top: 24, in: withoutActions)
    }

    /// The native-title sheet (Export Logs, Report a Problem) draws its own title at its top leading corner, 20 pt in,
    /// over its body (C-137: Report a Problem's sheet showed no title at all), keeps the body's 212 pt minimum, and keeps
    /// Close 12 pt inside the trailing bottom corner, also when an export finishes and the body grows.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func exportSheetDrawsItsTitleAndKeepsCloseUnderTheBody(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let host = NSHostingController(rootView: ExportSample(expanded: false))
        let native = try #require(NSAppearance(named: appearance.appearance))
        host.view.appearance = native

        // Act
        let idle = Self.layout(host)
        host.rootView = ExportSample(expanded: true)
        let finished = Self.layout(host)
        host.rootView = ExportSample(expanded: false)
        let dismissed = Self.layout(host)

        // Assert
        #expect(idle.size.width == 480 && finished.size.width == 480)
        #expect(dismissed.size == idle.size)
        let heading = try #require(idle.views["heading"], "the sheet draws no title")
        let body = try #require(idle.views["body"])
        let close = try #require(idle.views["close"])
        let grownClose = try #require(finished.views["close"])
        #expect(abs(heading.minX - 20) < 0.1 && abs(heading.minY - 20) < 0.1, "the title at \(heading)")
        #expect(heading.maxY <= body.minY, "the title \(heading) over the body \(body)")
        #expect(body.minY + 212 <= close.minY + 0.1, "the body \(body) keeps 212 pt above Close \(close)")
        #expect(abs(close.maxX - 468) < 0.1 && abs(close.maxY - (idle.size.height - 12)) < 0.1, "Close at \(close) in \(idle.size)")
        #expect(abs(grownClose.maxY - (finished.size.height - 12)) < 0.1, "Close at \(grownClose) in \(finished.size)")
        #expect(abs(finished.size.height - idle.size.height - 48) < 0.1, "\(idle.size) then \(finished.size)")
    }

    /// Records the frames the same host assigns beneath the shell.
    private static func layout(_ host: NSHostingController<some View>) -> (size: CGSize, views: [String: CGRect]) {
        let size = host.sizeThatFits(in: CGSize(width: 900, height: 900))
        let root = host.view
        root.frame = CGRect(origin: .zero, size: size)
        root.layoutSubtreeIfNeeded()
        var result: [String: CGRect] = [:]
        var remaining = root.subviews
        while let view = remaining.popLast() {
            if let probe = view as? MarkerView, let name = probe.identifier?.rawValue {
                var frame = probe.convert(probe.bounds, to: root)
                if !root.isFlipped {
                    frame.origin.y = size.height - frame.maxY
                }
                result[name] = frame
            }
            remaining.append(contentsOf: view.subviews)
        }
        return (size, result)
    }

    /// Checks the probe origin in top-leading coordinates.
    private static func expectPosition(
        _ name: String, x: CGFloat, top: CGFloat, in layout: (size: CGSize, views: [String: CGRect])
    ) throws {
        let frame = try #require(layout.views[name], "Missing \(name)")
        #expect(abs(frame.minX - x) < 0.1, "\(name) at \(frame)")
        #expect(abs(frame.minY - top) < 0.1, "\(name) at \(frame)")
    }

    /// Variants that change the shell's body and footer independently.
    private enum State {
        /// A short editor with two actions.
        case short
        /// An expanded body with progress at the leading edge.
        case busy
        /// The short result with only the final action.
        case finished
        /// An operation that leaves no footer actions while it runs.
        case withoutActions
    }

    /// A sheet of geometric markers so the test does not depend on a font or button implementation.
    private struct Sample: View {
        /// The shell's size.
        let size: SheetShellSize
        /// The current body and footer.
        let state: State

        /// The filled shell.
        var body: some View {
            SheetShell(
                "Sample", size: size, surface: Color(nsColor: .windowBackgroundColor),
                leading: state == .busy ? AnyView(Marker(name: "utility").frame(width: 44, height: 32)) : nil
            ) {
                Marker(name: "heading").frame(width: 140, height: 20)
            } close: {
                Marker(name: "close").frame(width: 28, height: 28)
            } content: {
                Marker(name: "body").frame(width: 180, height: 36)
                if state == .busy {
                    Marker(name: "extra").frame(width: 180, height: 210)
                }
            } footer: {
                if state != .withoutActions {
                    if state != .finished {
                        Marker(name: "cancel").frame(width: 60, height: 32)
                    }
                    Marker(name: "confirm").frame(width: 80, height: 32)
                }
            }
        }
    }

    /// The export sheet has a native window title and one action.
    private struct ExportSample: View {
        /// Whether the result needs more than the sheet's original minimum height.
        let expanded: Bool

        /// The sheet body and native Close button's footprint.
        var body: some View {
            SheetShell("Export Logs", size: .logExport) {
                Marker(name: "heading").frame(width: 120, height: 20)
            } close: {
                EmptyView()
            } content: {
                Marker(name: "body").frame(width: 440, height: expanded ? 260 : 70)
            } footer: {
                Marker(name: "close").frame(width: 92, height: 28)
            }
        }
    }

    /// An identifiable fixed-size box in the SwiftUI layout.
    private struct Marker: NSViewRepresentable {
        /// The layout element's name.
        let name: String

        /// Installs the probe without taking part in accessibility.
        func makeNSView(context: Context) -> MarkerView {
            let view = MarkerView()
            view.identifier = NSUserInterfaceItemIdentifier(name)
            return view
        }

        /// A marker has no data beyond its identity.
        func updateNSView(_ view: MarkerView, context: Context) {}
    }

    /// Distinguishes the probes from SwiftUI's internal views.
    private final class MarkerView: NSView {}
}
