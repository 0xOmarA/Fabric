import AppKit
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestViews
import FabricUI
import Foundation
import Testing

/// The parts of the harness that read rendered pixels and written sidecars (DESIGN.md 5.4, 5.5): the contrast sampler
/// over a real render, the sidecar's records read back from its file, and the motion recorder over real layers.
@MainActor
@Suite(.scratchDirectory)
struct RenderAuditTests {
    /// The dark-mode text bug: a label whose colour was captured in the light appearance keeps drawing black after the
    /// window turns dark. Every token is right and only the pixels show it, so the sampler flags exactly that label
    /// and not the correct label beside it, which uses the dynamic `labelColor`.
    @Test func contrastSamplerFlagsTheDarkModeTextBug() throws {
        let window = FixtureWindows.make()
        let content = try #require(window.contentView)
        content.addSubview(FixtureWindows.swatch(frame: content.bounds, colour: .windowBackgroundColor))
        let buggy = FixtureWindows.label("Design Review", frame: NSRect(x: 40, y: 400, width: 300, height: 20), colour: FixtureWindows.labelColourCapturedInLight)
        let correct = FixtureWindows.label("Weekend Climbing", frame: NSRect(x: 40, y: 300, width: 300, height: 20), colour: .labelColor)
        content.addSubview(buggy)
        content.addSubview(correct)
        let output = try WindowRenderer.render(window, RenderRequest(key: try RenderKey(surface: "fixture", state: "text-bug", appearance: .dark)))

        let findings = ContrastSampler.findings(in: output.sidecar, pixels: output.pixels)

        #expect(findings.map(\.text) == ["Design Review"])
        let finding = try #require(findings.first)
        #expect(finding.ratio < 2)
        #expect(finding.required == ContrastSampler.smallTextRatio)
    }

    /// D24's exemption: in standard contrast white text on the sent bubble's blue passes although it is below 4.5:1,
    /// and the same pair under Increase Contrast, which exempts nothing, is flagged.
    @Test func contrastSamplerExemptsOnlyD24PairsInStandardContrast() throws {
        let window = FixtureWindows.make()
        let content = try #require(window.contentView)
        let bubble = SRGBColour(hex: "#0091FF") ?? SRGBColour(red: 0, green: 0, blue: 1)
        content.addSubview(
            FixtureWindows.swatch(frame: content.bounds, colour: NSColor(srgbRed: bubble.red, green: bubble.green, blue: bubble.blue, alpha: 1)))
        content.addSubview(FixtureWindows.label("On my way", frame: NSRect(x: 40, y: 400, width: 300, height: 20), colour: .white))
        let standard = try WindowRenderer.render(window, RenderRequest(key: try RenderKey(surface: "fixture", state: "sent", appearance: .dark)))
        let high = try WindowRenderer.render(
            window, RenderRequest(key: try RenderKey(surface: "fixture", state: "sent", appearance: .dark, contrast: .high)))

        let standardFindings = ContrastSampler.findings(in: standard.sidecar, pixels: standard.pixels)
        let highFindings = ContrastSampler.findings(in: high.sidecar, pixels: high.pixels)

        #expect(standardFindings.isEmpty, "\(standardFindings)")
        #expect(highFindings.count == 1, "\(highFindings)")
    }

    /// `colour` resolved in the appearance `name`, in sRGB.
    static func srgb(_ colour: NSColor, in name: NSAppearance.Name) -> SRGBColour? {
        guard let appearance = NSAppearance(named: name) else {
            return nil
        }
        return Resolved.record(colour, slot: .fill, in: appearance)?.colour
    }
}
