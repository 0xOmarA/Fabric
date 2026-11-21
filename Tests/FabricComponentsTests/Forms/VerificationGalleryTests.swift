import AppKit
import FabricComponents
import SwiftUI
import Testing

/// Shows the measured comparison and capture phases inside the same verification shell.
@MainActor
struct VerificationGalleryTests {
    /// All four display appearances retain the measured shell width and readable comparison or scan.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func verificationFitsItsMeasuredContent(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let folder = URL(filePath: FileManager.default.currentDirectoryPath).appending(path: ".build/verification-gallery")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let native = try #require(NSAppearance(named: appearance.appearance))

        // Act
        var heights: [Phase: CGFloat] = [:]
        for phase in Phase.allCases {
            let host = NSHostingController(rootView: Sample(phase: phase))
            host.view.appearance = native
            let size = host.sizeThatFits(in: CGSize(width: 560, height: 600))
            let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in host.view })
            let data = try #require(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: folder.appending(path: "\(phase)-\(appearance).png"))
            heights[phase] = size.height
            #expect(size.width == 560)
        }

        // Assert
        let cameraHeight = try #require(heights[.camera])
        let qrHeight = try #require(heights[.qr])
        #expect(cameraHeight - qrHeight == 8)
        #expect(heights.count == 6)
    }

    /// The phase samples cover the comparison picker and both camera directions.
    private enum Phase: CaseIterable, Hashable {
        /// Waiting for the other side.
        case waiting
        /// The emoji comparison with long captions.
        case emoji
        /// The numeric comparison.
        case numbers
        /// The preview of the other device's code.
        case camera
        /// The QR card with a white quiet zone.
        case qr
        /// The field and supporting notes in a recovery form.
        case recovery
    }

    /// A fixed presentation of the same verification building blocks the app uses.
    private struct Sample: View {
        /// The presentation this still captures.
        let phase: Phase

        /// The sheet with subject, phase, and native actions.
        var body: some View {
            SheetShell("Verify Robin", size: .verification, surface: Color(nsColor: .windowBackgroundColor)) {
                Text("Verify Robin").font(.system(size: 22, weight: .bold))
            } close: {
                NativeFormAction(makeButton: { NSButton(title: "×", target: nil, action: nil) }, action: {})
                    .frame(width: 28, height: 28)
            } content: {
                VerificationContent {
                    VerificationSubjectRow {
                        Image(systemName: "laptopcomputer").frame(width: 36, height: 36)
                    } name: {
                        Text("Robin")
                    } identifier: {
                        Text("@robin:example.org").foregroundStyle(.secondary)
                    }
                } instruction: {
                    if phase == .waiting {
                        FormFeedbackLine(.progress) {
                            ProgressMark()
                        } words: {
                            Text("Waiting for Robin to confirm…")
                        } action: {
                            EmptyView()
                        }
                    } else {
                        Text("Check the code on Robin’s screen.")
                    }
                } phase: {
                    content
                }
            } footer: {
                NativeFormAction(makeButton: { NSButton(title: "Continue", target: nil, action: nil) }, action: {})
                    .disabled(phase == .waiting)
            }
        }

        /// Simulates the presentation states without opening capture devices.
        @ViewBuilder private var content: some View {
            switch phase {
            case .waiting:
                EmptyView()
            case .emoji, .numbers:
                VerificationComparisonCard(
                    symbols: [
                        .init("🐶", name: "Dog"), .init("🔑", name: "Key"), .init("🎸", name: "Guitare électrique"),
                        .init("🚀", name: "Rakete"), .init("🌵", name: "Kaktus"), .init("🍕", name: "Pizza"),
                        .init("⚓", name: "Anker"),
                    ],
                    numbers: [4917, 28, 3355], method: .constant(phase == .emoji ? .emoji : .numbers),
                    fill: Color(nsColor: .controlBackgroundColor), edge: Color(nsColor: .separatorColor),
                    meta: .secondary, caption: .system(size: 12), digits: .system(size: 28, weight: .semibold, design: .rounded))
            case .camera:
                CameraScanView(cameras: Camera(), found: { _ in }, failed: { _ in })
            case .recovery:
                FormSectionBody(.fieldNotes) {
                    Text("Enter the recovery key saved on your other device.")
                    SecureField("Recovery key", text: .constant(""))
                    FormSectionBody(.settingsNotes) {
                        Text("Use the key exactly as it appears.")
                        Text("The key is incomplete.").foregroundStyle(.red)
                    }
                }
            case .qr:
                QRCodeImage(bytes: (0..<88).map { UInt8($0) }, label: "Verification code")
                    .frame(maxWidth: .infinity)
            }
        }
    }

    /// The same compact progress mark with its motion paused for the gallery.
    private struct ProgressMark: NSViewRepresentable {
        /// Creates the mark with the adjacent status's measured size.
        func makeNSView(context: Context) -> ProgressArcView {
            ProgressArcView(side: FormFeedbackStyle.progressSide, animates: false) { _ in .controlAccentColor }
        }

        /// The native mark takes only its measured square in the feedback line.
        func sizeThatFits(_ proposal: ProposedViewSize, nsView: ProgressArcView, context: Context) -> CGSize? {
            nsView.intrinsicContentSize
        }

        /// The sample holds the mark's appearance throughout the still.
        func updateNSView(_ view: ProgressArcView, context: Context) {}
    }

    /// Supplies a stable preview without asking for camera access.
    private final class Camera: QRCodeCameras {
        /// Paints the placeholder the real camera occupies while it is mounted.
        func scan(
            in view: NSView, found: @escaping @MainActor ([UInt8]) -> Void, failed: @escaping @MainActor (CameraScanFailure) -> Void
        ) -> any QRCodeScan {
            view.wantsLayer = true
            view.layer?.backgroundColor = NSColor.darkGray.cgColor
            return Scan()
        }
    }

    /// The fixture starts no capture session.
    private final class Scan: QRCodeScan {
        /// Ends the mounted preview.
        func stop() {}
    }
}
