import AppKit
import FabricComponents
import SwiftUI
import Testing

/// The measured choice anatomy across Settings row placements and display appearances.
@MainActor
struct ChoiceRowGalleryTests {
    /// The mark stays on the first line, help shares the label's leading edge, and only an enabled parent allows changes.
    @Test(arguments: ChoiceRowPlacement.allCases, ComponentGalleryAppearance.allCases)
    func choiceRowKeepsItsFirstLineAndAvailability(placement: ChoiceRowPlacement, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let parentOff = placement == .dependent(parent: .off)
        let nested = parentOff || placement == .dependent(parent: .on)
        let indent: CGFloat = nested ? 24 : 0
        let gap: CGFloat = placement == .inline ? 0 : 4
        let row = Sample(placement: placement, hasHelp: true, wraps: true, checked: true, enabled: true)
        let short = Sample(placement: placement, hasHelp: false, wraps: false, checked: false, enabled: false)
        let native = try #require(NSAppearance(named: appearance.appearance))

        // Act
        let expanded = Self.layout(row, appearance: native)
        let disabled = Self.layout(short, appearance: native)

        // Assert
        #expect(expanded.size.height == 62 + gap)
        #expect(disabled.size.height == 22 + gap)
        #expect(expanded.mark == CGRect(x: indent, y: 5, width: 13, height: 13))
        #expect(disabled.mark == expanded.mark)
        #expect(expanded.label.minX == indent + 26 && expanded.label.minY == 2)
        #expect(expanded.help.minX == expanded.label.minX && expanded.help.minY == 42)
        #expect(row.mark.isEnabled == !parentOff)
        #expect(!short.mark.isEnabled)
        #expect(row.mark.state == .on && short.mark.state == .off)
    }

    /// Adjacent C69 choices pitch at 26 points, including the gap supplied by the row.
    @Test func checkboxRowsStayTwentySixPointsApart() {
        // Arrange
        let one = Sample(placement: .topLevel, hasHelp: false, wraps: false, checked: true, enabled: true)
        let two = Sample(placement: .topLevel, hasHelp: false, wraps: false, checked: false, enabled: true)
        let host = NSHostingController(rootView: VStack(alignment: .leading, spacing: 0) {
            one
            two
        })

        // Act
        let size = host.sizeThatFits(in: CGSize(width: 280, height: 400))
        host.view.frame.size = size
        host.view.layoutSubtreeIfNeeded()
        let first = Self.frame(of: one.mark, in: host.view)
        let second = Self.frame(of: two.mark, in: host.view)

        // Assert
        #expect(size.height == 52)
        #expect(first.minY == 5 && second.minY - first.minY == 26)
    }

    /// The positions SwiftUI assigns to the mark, label and help below its host.
    private static func layout(_ sample: Sample, appearance: NSAppearance) -> (size: CGSize, mark: CGRect, label: CGRect, help: CGRect) {
        let host = NSHostingController(rootView: sample)
        host.view.appearance = appearance
        let size = host.sizeThatFits(in: CGSize(width: 280, height: 400))
        host.view.frame.size = size
        host.view.layoutSubtreeIfNeeded()
        return (size, frame(of: sample.mark, in: host.view), frame(of: sample.label, in: host.view), frame(of: sample.help, in: host.view))
    }

    /// Converts a slot to coordinates relative to the host's upper leading edge.
    private static func frame(of view: NSView, in root: NSView) -> CGRect {
        let frame = view.convert(view.bounds, to: root)
        return root.isFlipped ? frame : CGRect(x: frame.minX, y: root.bounds.height - frame.maxY, width: frame.width, height: frame.height)
    }

    /// Supplied mark and text views, with known geometry in place of font-dependent measurements.
    private struct Sample: View {
        /// The native button supplied to the layout.
        let mark = ChoiceMarkView(
            variant: .preferences(.checkbox), isOn: false, label: "Choice",
            palette: ChoiceMarkPalette(on: .systemBlue, off: .white, edge: .gray, ink: .black)
        )
        /// The label's text bounds before its 2 pt vertical inset.
        let label = NSView()
        /// The help text's bounds before its vertical inset.
        let help = NSView()
        /// The row's placement and parent state.
        let placement: ChoiceRowPlacement
        /// Whether the current state has help.
        let hasHelp: Bool
        /// Whether the title uses two lines.
        let wraps: Bool
        /// The current value from the screen's binding.
        let checked: Bool
        /// Whether the enclosing form is enabled.
        let enabled: Bool

        /// The measured row using the native mark, label and optional help.
        var body: some View {
            ChoiceRowLayout(
                markSide: 13, markGap: 13, markTop: 5, placement: placement,
                help: hasHelp ? AnyView(Slot(view: help).frame(width: 88, height: 18)) : nil
            ) {
                Slot(view: mark, checked: checked)
            } label: {
                Slot(view: label).frame(width: 86, height: wraps ? 36 : 18).padding(.vertical, 2)
            }
            .disabled(!enabled)
        }
    }

    /// Exposes the real frame and disabled environment applied to a supplied view.
    private struct Slot: NSViewRepresentable {
        /// The slot's target.
        let view: NSView
        /// The value sent to the native mark.
        var checked = false

        /// Installs the view being measured.
        func makeNSView(context: Context) -> NSView { view }

        /// Gives the choice its current value and availability.
        func updateNSView(_ view: NSView, context: Context) {
            if let mark = view as? ChoiceMarkView {
                mark.isEnabled = context.environment.isEnabled
                mark.isChecked = checked
            }
        }

        /// Offers the same measured choice size as the app's native adapter.
        func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
            guard let mark = nsView as? ChoiceMarkView else {
                return nil
            }
            return CGSize(width: mark.variant.side, height: mark.variant.side)
        }
    }
}
