import AppKit
import FabricComponents
import SwiftUI
import Testing

/// C67's person and device subjects, waiting sentences and QR alternatives on the fitted sheet.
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
                Marker(name: "glyph").frame(width: 17, height: 17)
            }
        } name: {
            Marker(name: "device-name").frame(width: 90, height: 20)
        } identifier: {
            Marker(name: "LAPTOP7").frame(width: 60, height: 16)
        }

        // Act
        let human = try Self.layout(person, appearance)
        let ownDevice = try Self.layout(device, appearance)

        // Assert
        #expect(human.frames["portrait"] == CGRect(x: 0, y: 0, width: 36, height: 36))
        #expect(human.frames["person-name"] == CGRect(x: 48, y: 0, width: 90, height: 20))
        #expect(human.frames[id] == CGRect(x: 48, y: 20, width: 105, height: 16))
        #expect(ownDevice.frames["glyph"] == CGRect(x: 9.5, y: 9.5, width: 17, height: 17))
        #expect(ownDevice.frames["device-name"]?.minX == 48)
        #expect(ownDevice.frames["LAPTOP7"]?.minY == 20)
    }

    /// An idle or completed step has its sentence alone; a pending or finishing step shows one compact sign.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func waitingKeepsItsSpinnerBesideTheSentence(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let status = { (busy: Bool) in
            VerificationStatusLine(busy: busy) {
                Marker(name: "spinner")
            } sentence: {
                Marker(name: "sentence").frame(width: 260, height: 20)
            }
        }

        // Act
        let ready = try Self.layout(status(false), appearance)
        let waiting = try Self.layout(status(true), appearance)

        // Assert
        #expect(ready.frames["spinner"] == nil && ready.frames["sentence"]?.minX == 0)
        #expect(waiting.frames["spinner"] == CGRect(x: 0, y: 0, width: 14, height: 14))
        #expect(waiting.frames["sentence"] == CGRect(x: 22, y: 0, width: 260, height: 20))
    }

    /// The QR placements hold a centred 200 pt code with 16 pt padding or a centred 320 × 240 pt camera.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func qrShowsAndScansAtTheirMeasuredSizes(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let code = VerificationQRPlacement(.code, edge: .gray) { Marker(name: "code") }.frame(width: 512)
        let camera = VerificationQRPlacement(.camera, edge: .gray) { Marker(name: "camera") }.frame(width: 512)

        // Act
        let shown = try Self.layout(code, appearance)
        let scanned = try Self.layout(camera, appearance)

        // Assert
        #expect(shown.size == CGSize(width: 512, height: 232))
        #expect(shown.frames["code"] == CGRect(x: 156, y: 16, width: 200, height: 200))
        #expect(scanned.size == CGSize(width: 512, height: 240))
        #expect(scanned.frames["camera"] == CGRect(x: 96, y: 0, width: 320, height: 240))
    }

    /// The marker frames in top-leading coordinates beneath an offscreen hosting controller.
    private static func layout(
        _ view: some View, _ appearance: ComponentGalleryAppearance
    ) throws -> (size: CGSize, frames: [String: CGRect]) {
        let host = NSHostingController(rootView: view)
        let root = host.view
        root.appearance = try #require(NSAppearance(named: appearance.appearance))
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
