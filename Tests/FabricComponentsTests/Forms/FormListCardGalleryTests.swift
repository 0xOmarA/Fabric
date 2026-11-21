import AppKit
import FabricComponents
import SwiftUI
import Testing

/// Measured Settings list cards and device information at each appearance and width.
@MainActor
struct FormListCardGalleryTests {
    /// A populated card adds one divider between rows. Removals stay inset and the empty well fits without a row.
    @Test(arguments: ComponentGalleryAppearance.allCases, [200.0, 496.0])
    func contentAndFooterKeepTheirMeasuredPositions(appearance: ComponentGalleryAppearance, width: Double) throws {
        // Arrange
        let native = try #require(NSAppearance(named: appearance.appearance))
        let first = NSView()
        let second = NSView()
        let removal = NSView()
        let footer = NSView()
        let emptyFooter = NSView()

        // Act
        let populated = Self.host(FormListCard(
            [first, second], dividerInset: 56, surface: .white, edge: .black, radius: 12, emptyRadius: 8,
            empty: { Color.gray.frame(height: 48) }, footer: Slot(view: footer).frame(width: 60, height: 28)
        ) { label in
            FormListCardRow(removal: label === first ? Slot(view: removal).frame(width: 24, height: 24) : nil) {
                Slot(view: label).frame(width: 60, height: 18)
            }
        }, width: width, appearance: native)
        let empty = Self.host(FormListCard(
            [NSView](), dividerInset: 56, surface: .white, edge: .black, radius: 12, emptyRadius: 8,
            empty: { Color.gray.frame(height: 48) }, footer: Slot(view: emptyFooter).frame(width: 60, height: 28)
        ) { _ in EmptyView() }, width: width, appearance: native)

        // Assert
        #expect(populated.bounds.size == CGSize(width: width, height: 109))
        #expect(Self.frame(first, in: populated) == CGRect(x: 12, y: 9, width: 60, height: 18))
        #expect(Self.frame(second, in: populated) == CGRect(x: 12, y: 46, width: 60, height: 18))
        #expect(Self.frame(removal, in: populated) == CGRect(x: width - 30, y: 6, width: 24, height: 24))
        #expect(Self.frame(footer, in: populated) == CGRect(x: 0, y: 81, width: 60, height: 28))
        #expect(empty.bounds.size == CGSize(width: width, height: 84))
        #expect(Self.frame(emptyFooter, in: empty) == CGRect(x: 0, y: 56, width: 60, height: 28))
    }

    /// As verification appears and disappears, the seal stays trailing and the name/detail stack stays below no glyph.
    @Test(arguments: ComponentGalleryAppearance.allCases, [false, true])
    func deviceSealTakesOnlyItsOwnTrailingSpace(appearance: ComponentGalleryAppearance, verified: Bool) throws {
        // Arrange
        let native = try #require(NSAppearance(named: appearance.appearance))
        let tile = NSView()
        let name = NSView()
        let detail = NSView()
        let seal = NSView()

        // Act
        let row = DeviceRowLayout(
            tile: Slot(view: tile).frame(width: 32, height: 32), name: Slot(view: name).frame(width: 80, height: 18),
            detail: Slot(view: detail).frame(width: 60, height: 16), seal: verified ? Slot(view: seal).frame(width: 13, height: 13) : nil
        )
        let host = Self.host(row, width: 200, appearance: native)

        // Assert
        #expect(host.bounds.size == CGSize(width: 200, height: 35))
        let tileFrame = try #require(Self.frame(tile, in: host))
        #expect(tileFrame.minX == 0 && tileFrame.size == CGSize(width: 32, height: 32))
        #expect(abs(tileFrame.midY - 17.5) <= 0.5)
        #expect(Self.frame(name, in: host) == CGRect(x: 44, y: 0, width: 80, height: 18))
        #expect(Self.frame(detail, in: host) == CGRect(x: 44, y: 19, width: 60, height: 16))
        #expect(Self.frame(seal, in: host) == (verified ? CGRect(x: 187, y: 11, width: 13, height: 13) : nil))
    }

    /// Realizes the measured card or row under the requested width.
    private static func host(_ view: some View, width: CGFloat, appearance: NSAppearance) -> NSView {
        let host = NSHostingController(rootView: view)
        let root = host.view
        root.appearance = appearance
        let size = host.sizeThatFits(in: CGSize(width: width, height: 600))
        root.frame = CGRect(origin: .zero, size: size)
        root.layoutSubtreeIfNeeded()
        return root
    }

    /// Reads any visible slot in top-leading coordinates.
    private static func frame(_ view: NSView, in root: NSView) -> CGRect? {
        guard view.isDescendant(of: root) else {
            return nil
        }
        let measured = view.convert(view.bounds, to: root)
        return root.isFlipped ? measured : CGRect(x: measured.minX, y: root.bounds.height - measured.maxY, width: measured.width, height: measured.height)
    }

    /// An invisible native view used to read layout after the card mounts offscreen.
    private struct Slot: NSViewRepresentable {
        /// The view the gallery measures.
        let view: NSView

        /// Returns the probe supplied by the current case.
        func makeNSView(context: Context) -> NSView { view }

        /// The marker has no state to update.
        func updateNSView(_ view: NSView, context: Context) {}
    }
}
