import AppKit
import FabricComponents
import FabricTestViews
import FabricUI
import Foundation
import SwiftUI
import Testing

@MainActor
@Suite
struct SpecimenAndNoticeTests {
    /// C37 and 2.6.10: a banner's glyph draws every layer in its kind's glyph role, so the triangle's and the circle's
    /// bodies meet 3:1 on the fill, at its own 20 pt size (never scaled into a box), its ink top on the title's cap
    /// height and its ink centred in the 20 pt column.
    @Test(arguments: BannerKind.allCases)
    func bannerGlyphDrawsAtFullStrengthAndItsOwnSize(of kind: BannerKind) throws {
        let banner = BannerCardView(
            kind: kind, text: BannerText(title: "Your session ended", body: "Your messages and keys stay on this Mac."), actions: [], close: nil, appearance: .light)
        banner.appearance = NSAppearance(named: .aqua)
        banner.setFrameSize(NSSize(width: 600, height: 80))
        banner.layoutSubtreeIfNeeded()
        let image = try #require(banner.glyph.image)
        let ink = try #require(SymbolInk.bounds(of: image))

        let grid = try PixelGrid(ComponentGallery.bitmap(of: banner))
        let frame = banner.glyph.frame
        let inkTop = frame.minY + image.size.height - ink.maxY
        let inkLeft = frame.minX + ink.minX
        let body = grid[x: Int(((inkLeft + ink.width * 0.25) * 2).rounded()), y: Int(((inkTop + ink.height * 0.75) * 2).rounded())]
        let capTop = banner.titleLabel.frame.minY + banner.titleLabel.firstBaselineOffsetFromTop - FabricFont.font(.bannerTitle).capHeight

        let card = FabricColor.resolved(.cardBackground, in: .light)
        let fill = FabricColor.resolved(kind.fill(), in: .light).over(card)
        let glyph = FabricColor.resolved(kind.glyph, in: .light)
        #expect(body.deltaE(to: glyph) < 2, "body #\(String(body.hex, radix: 16)) against #\(String(glyph.hex, radix: 16))")
        #expect(body.contrast(with: fill) >= 3)
        #expect(frame.size == image.size && banner.glyph.imageScaling == .scaleNone)
        #expect(ink.height >= 17 && ink.width >= 19, "\(ink)")
        #expect(abs(inkTop - capTop) <= 0.5, "ink top \(inkTop), cap top \(capTop)")
        #expect(abs(inkLeft + ink.width / 2 - (14 + 10)) <= 0.5, "ink centre \(inkLeft + ink.width / 2)")
    }

    /// C29 and 2.10: animating typing dots hold the cycle's value at the leading dot's peak as their model values, so a
    /// still capture shows the wave (full, then each later dot its phase behind) rather than three dots at 35 percent.
    @Test func stillTypingDotsShowTheWaveAtTheLeadingDotsPeak() {
        let dots = TypingDotsView(motion: .standard)

        let still = dots.dots.map(\.opacity)
        let start = (0..<3).map { TypingDotsView.opacity(ofDot: $0, at: 0) }

        #expect(abs(still[0] - 1) < 0.001)
        #expect(abs(still[1] - (1 - 0.65 / 3)) < 0.001 && abs(still[2] - (1 - 0.65 * 2 / 3)) < 0.001, "\(still)")
        #expect(abs(start[0] - 0.35) < 0.001 && start[1] > start[0] && start[2] > start[1], "\(start)")
        #expect(dots.dots.allSatisfy { $0.animation(forKey: "opacity") != nil })
    }

    /// C69: a pop-up row's select is Slack's (`preferences/003`'s "Everything"): an `NSPopUpButton` that draws its own
    /// 36 pt bordered box, at least 240 pt wide and as wide as its widest item with the insets and chevron.
    @Test func popUpRowIsSlacksThirtySixPointSelect() throws {
        let host = NSHostingView(rootView: PrefsPopUpRow("Text size", items: ["Small", "Default", "Much larger than default"], selection: .constant(1)))

        host.setFrameSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let button = try #require(TestViews.all(in: host).compactMap { $0 as? PrefsSelectButton }.first)

        #expect(!button.isBordered)
        let box = button.alignmentRect(forFrame: button.frame)
        #expect(abs(box.height - PrefsSelectButton.height) < 0.5, "\(box)")
        #expect(abs(box.width - max(PrefsSelectButton.minimumWidth, button.intrinsicContentSize.width)) < 0.5, "\(box) against \(button.intrinsicContentSize)")
        #expect(abs(button.frame.height - box.height - 2 * SlackFocus.halo) < 0.5, "the frame leaves room for the focus halo: \(button.frame)")
        #expect(button.titleOfSelectedItem == "Default")
    }
}
