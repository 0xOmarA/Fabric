import AppKit
import FabricComponents
import Testing

/// Renders a voice message's waveform bars as the transcript card lays them out (C-417).
@MainActor
struct VoiceWaveformGalleryTests {
    /// A sent waveform fills the width with bars whose heights follow the loudest level of each stretch; a clip sent
    /// without one draws flat, still visible bars.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func barsFollowTheSentLevels(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let levels = (0..<36).map { index in abs(sin(Double(index) / 3)) * (index < 30 ? 1 : 0.05) }
        let frame = CGRect(x: 8, y: 6, width: 200, height: 17)
        let stage = NSView(frame: CGRect(x: 0, y: 0, width: 216, height: 29))
        stage.wantsLayer = true
        stage.layer?.backgroundColor = NSColor.textBackgroundColor.cgColor

        // Act
        let bars = VoiceWaveformLayout.bars(levels, in: frame)
        let flat = VoiceWaveformLayout.bars([], in: frame)
        for bar in bars {
            let layer = CALayer()
            layer.frame = bar
            layer.cornerRadius = VoiceWaveformMetrics.barRadius
            layer.backgroundColor = NSColor.secondaryLabelColor.cgColor
            stage.layer?.addSublayer(layer)
        }
        let image = try #require(ComponentGallery.bitmap(size: stage.frame.size, appearance: appearance) { _ in stage })
        if let directory = ProcessInfo.processInfo.environment["FABRIC_CALLS_GALLERY"] {
            let png = try #require(image.representation(using: .png, properties: [:]))
            try png.write(to: URL(filePath: directory, directoryHint: .isDirectory).appending(path: "voice-waveform-\(appearance.appearance.rawValue).png"))
        }

        // Assert
        #expect(bars.count == 50 && flat.count == 50)
        #expect(bars.allSatisfy { $0.minX >= frame.minX && $0.maxX <= frame.maxX && abs($0.midY - frame.midY) <= 0.5 })
        #expect(bars.map(\.height).max() == VoiceWaveformMetrics.maximumHeight)
        #expect(bars.suffix(8).allSatisfy { $0.height <= VoiceWaveformMetrics.minimumHeight + 1 })
        #expect(flat.allSatisfy { $0.height == VoiceWaveformMetrics.minimumHeight })
    }
}
