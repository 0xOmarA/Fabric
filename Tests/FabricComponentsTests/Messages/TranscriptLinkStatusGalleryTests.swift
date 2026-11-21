import AppKit
import FabricComponents
import Testing

/// A linked message keeps passive notices out of the transcript's click path.
@MainActor
struct TranscriptLinkStatusGalleryTests {
    /// Loading and terminal notices are passive. A retry remains below the reason when available.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func aRetryIsTheOnlyInteractivePart(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 270, height: 105)
        let status = TranscriptLinkStatusView(retryTitle: "Try Again", font: .systemFont(ofSize: 13), ink: .secondaryLabelColor)
        let host = NSView(frame: CGRect(origin: .zero, size: size))
        status.frame = host.bounds
        host.addSubview(status)

        // Act
        let hidden = status.isHidden
        status.display("Loading the linked message…", allowsRetry: false)
        let loading = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in host })
        let clickThrough = status.hitTest(CGPoint(x: size.width / 2, y: size.height / 2))
        let loadingRetryHidden = status.retryControl.isHidden
        status.display("The linked message is unavailable.", allowsRetry: true)
        let failed = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in host })
        let retryPoint = CGPoint(x: status.retryControl.frame.midX, y: status.retryControl.frame.midY)
        let action = status.hitTest(status.convert(retryPoint, to: host))
        if let output = ProcessInfo.processInfo.environment["FABRIC_DESIGN_RENDERS"] {
            for (state, bitmap) in [("loading", loading), ("retry", failed)] {
                let data = try #require(bitmap.representation(using: .png, properties: [:]))
                let filename = "transcript-link-\(state)-\(appearance.appearance.rawValue).png"
                try data.write(to: URL(fileURLWithPath: output).appendingPathComponent(filename))
            }
        }

        // Assert
        #expect(hidden && loadingRetryHidden && clickThrough == nil)
        #expect(!status.isHidden && !status.retryControl.isHidden && action === status.retryControl)
        #expect(status.label.frame.maxY + 8 == status.retryControl.frame.minY)
        #expect(status.bounds.contains(status.retryControl.frame) && failed.pixelsWide == loading.pixelsWide)
    }
}
