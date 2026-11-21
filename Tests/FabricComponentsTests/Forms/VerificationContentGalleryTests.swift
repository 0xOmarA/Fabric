import AppKit
import FabricComponents
import SwiftUI
import Testing

/// C67's person and device subjects on the fitted sheet.
@MainActor
struct VerificationContentGalleryTests {
    /// A person and an own device reserve the same 36 pt square and keep their identity together.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func subjectKeepsThePictureBesideItsIdentity(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let id = "@lake:example.org"
        let person = VerificationSubjectRow {
            Marker(name: "portrait")
        } name: {
            Marker(name: "person-name").frame(width: 90, height: 20)
        } identifier: {
            Marker(name: id).frame(width: 105, height: 16)
        }
        let device = VerificationSubjectRow {
            VerificationDeviceTile(fill: .secondary) {
                Marker(name: "glyph").frame(width: VerificationContentMetrics.deviceGlyphSide, height: VerificationContentMetrics.deviceGlyphSide)
            }
        } name: {
            Marker(name: "device-name").frame(width: 90, height: 20)
        } identifier: {
            Marker(name: "LAPTOP7").frame(width: 60, height: 16)
        }

        // Act
        let human = Self.layout(person, appearance)
        let ownDevice = Self.layout(device, appearance)

        // Assert
        #expect(human.frames["portrait"] == CGRect(x: 0, y: 0, width: 36, height: 36))
        #expect(human.frames["person-name"] == CGRect(x: 48, y: 0, width: 90, height: 20))
        #expect(human.frames[id] == CGRect(x: 48, y: 20, width: 105, height: 16))
        let glyph = try #require(ownDevice.frames["glyph"])
        #expect(glyph.size == CGSize(width: 17, height: 17))
        #expect(abs(glyph.midX - 18) <= 0.5 && abs(glyph.midY - 18) <= 0.5)
        #expect(ownDevice.frames["device-name"]?.minX == 48)
        #expect(ownDevice.frames["LAPTOP7"]?.minY == 20)
    }

    /// A 14 pt arc sits 8 pt from the sentence, and the settled line reclaims its space.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func waitingKeepsItsSpinnerBesideTheSentence(appearance: ComponentGalleryAppearance) {
        // Arrange
        func row(_ busy: Bool) -> some View {
            VerificationProgressRow(busy: busy) {
                Marker(name: "arc")
            } sentence: {
                Marker(name: "sentence").frame(width: 170, height: 20)
            }
        }

        // Act
        let waiting = Self.layout(row(true), appearance)
        let settled = Self.layout(row(false), appearance)

        // Assert
        #expect(waiting.frames["arc"] == CGRect(x: 0, y: 3, width: 14, height: 14))
        #expect(waiting.frames["sentence"] == CGRect(x: 22, y: 0, width: 170, height: 20))
        #expect(settled.frames["arc"] == nil)
        #expect(settled.frames["sentence"]?.minX == 0)
    }

    /// The marker frames in top-leading coordinates beneath an offscreen hosting controller.
    private static func layout(
        _ view: some View, _ appearance: ComponentGalleryAppearance
    ) -> (size: CGSize, frames: [String: CGRect]) {
        let host = NSHostingController(rootView: view)
        let root = host.view
        root.appearance = NSAppearance(named: appearance.appearance)
        let size = host.sizeThatFits(in: CGSize(width: 512, height: 400))
        root.frame = CGRect(origin: .zero, size: size)
        root.layoutSubtreeIfNeeded()
        var frames: [String: CGRect] = [:]
        var rest = root.subviews
        while let child = rest.popLast() {
            if let marker = child as? MarkerView, let name = marker.identifier?.rawValue {
                var box = marker.convert(marker.bounds, to: root)
                if !root.isFlipped { box.origin.y = size.height - box.maxY }
                frames[name] = box
            }
            rest.append(contentsOf: child.subviews)
        }
        return (size, frames)
    }

    /// An expandable layout probe with no text measurement of its own.
    private struct Marker: NSViewRepresentable {
        /// The slot to inspect.
        let name: String

        /// Captures the space proposed by its parent.
        func sizeThatFits(_ proposal: ProposedViewSize, nsView: MarkerView, context: Context) -> CGSize? {
            CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
        }

        /// Creates the probe.
        func makeNSView(context: Context) -> MarkerView {
            let view = MarkerView()
            view.identifier = NSUserInterfaceItemIdentifier(name)
            return view
        }

        /// The name is fixed for the probe's lifetime.
        func updateNSView(_ view: MarkerView, context: Context) {}
    }

    /// Distinguishes measured markers from native hosting views.
    private final class MarkerView: NSView {}
}
