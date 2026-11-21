import AppKit
import FabricComponents
import SwiftUI
import Testing

/// Warning lines preserve the measured mark, the start of the words, and the placement of supported actions.
@MainActor
struct InlineNoticeGalleryTests {
    /// The native field and content placements, with and without a reachable action.
    enum Sample: CaseIterable, Sendable {
        /// A refusal underneath a field.
        case refusal
        /// Sign-in weather with two links that wrap in reading order.
        case weather
        /// A content error without a retry action.
        case passive
        /// A retry beside the sentence.
        case wide
        /// A retry underneath the sentence.
        case narrow
        /// The Members search has no matches, with a Clear Search action and no warning mark.
        case search

        /// Notice column width.
        var width: CGFloat {
            switch self {
            case .refusal: 360
            case .weather: 180
            case .passive, .wide, .search: 420
            case .narrow: 145
            }
        }

        /// Sign-in's measured placement retains a different inset from an inline content error.
        var isField: Bool { self == .refusal || self == .weather }
    }

    /// The triangle finishes on the sentence baseline and native actions stay in the expected row.
    @Test(arguments: Sample.allCases, ComponentGalleryAppearance.allCases)
    func nativeNoticesKeepTheMarkAndActionPlacement(_ sample: Sample, _ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let descender: CGFloat = -3
        let sentence = NSTextField(wrappingLabelWithString: sample == .search ? "No matching members." : "Check the server and try again.")
        sentence.font = .systemFont(ofSize: 13)
        let colours = DetailsGalleryPictures.palette(appearance)
        sentence.textColor = colours.ink
        let button = DetailsGalleryPictures.button(sample == .search ? "Clear Search" : "Try Again", ink: colours.ink)
        button.setFrameSize(CGSize(width: 95, height: 22))
        let secondary = DetailsGalleryPictures.button("Change Server", ink: colours.ink)
        secondary.setFrameSize(button.frame.size)
        let actions: [NSButton] = switch sample {
        case .refusal, .passive: []
        case .weather: [button, secondary]
        case .wide, .narrow, .search: [button]
        }
        var retries = 0
        let notice = InlineNoticeView(
            sentence: sentence, tint: .secondaryLabelColor,
            placement: sample.isField ? .field(textInset: 2, fontDescender: descender) : .retry,
            actions: actions, showsMarker: sample != .search, retryAction: { retries += 1 })
        let height = notice.height(forWidth: sample.width)

        // Act
        let size = CGSize(width: sample.width, height: height)
        let pixels = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in
            DetailsGalleryPictures.card(notice, size: size, appearance: appearance)
        })
        try DetailsGalleryPictures.write(pixels, named: "inline-notice-\(sample)", appearance: appearance)
        if let retry = notice.retry, let action = retry.action {
            _ = retry.sendAction(action, to: retry.target)
        }
        let baseline = sample.isField ? 18 + descender : sentence.frame.minY + sentence.firstBaselineOffsetFromTop

        // Assert
        #expect(pixels.pixelsHigh == Int(height * 2))
        #expect(notice.contentHeight == height)
        #expect(notice.glyph.frame.size == CGSize(width: 12, height: 10))
        #expect(abs(notice.glyph.frame.maxY - baseline) <= 0.5)
        #expect(sentence.frame.minX == (sample.isField ? 15 : sample == .search ? 0 : 13.5))
        #expect(notice.glyph.isHidden == (sample == .search))
        #expect(!notice.glyph.isAccessibilityElement())
        #expect(notice.actionControls == actions)
        #expect(actions.allSatisfy { $0.frame.maxX <= sample.width && $0.frame.maxY <= height })
        switch sample {
        case .refusal, .passive:
            #expect(retries == 0 && notice.retry == nil)
        case .weather:
            #expect(button.frame.minX == sentence.frame.minX && button.frame.minY == sentence.frame.maxY + 8)
            #expect(secondary.frame.minX == button.frame.minX && secondary.frame.minY == button.frame.maxY + 4)
        case .wide, .search:
            #expect(notice.retryBesideSentence && retries == 1)
            #expect(button.frame.minX == sentence.frame.maxX + 8)
        case .narrow:
            #expect(!notice.retryBesideSentence && retries == 1)
            #expect(button.frame.minX == sentence.frame.minX && button.frame.minY == sentence.frame.maxY + 6)
        }
    }

    /// A Settings field preserves the width of the native sentence plus the 12 pt mark and 6 pt gap.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func settingsFieldUsesTheMeasuredOutlineAndGap(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let sentence = Text("A name is required.").font(.system(size: 13)).fixedSize()
        let plain = NSHostingView(rootView: sentence)
        let field = InlineNoticeField(tint: Color(nsColor: .secondaryLabelColor)) { sentence }.fixedSize()
        let warning = NSHostingView(rootView: field)
        let mark = NSImage(size: CGSize(width: 13, height: 12))
        let failure = InlineNoticeField(
            tint: Color(nsColor: .secondaryLabelColor), symbol: mark, retry: Button("Try Again") {}.buttonStyle(.bordered).fixedSize()
        ) { sentence }
        let wide = NSHostingView(rootView: failure.frame(width: 420, alignment: .leading))
        let narrow = NSHostingView(rootView: failure.frame(width: 140, alignment: .leading))
        let native = try #require(NSAppearance(named: appearance.appearance))
        warning.appearance = native
        plain.appearance = native
        wide.appearance = native
        narrow.appearance = native

        // Act
        let size = warning.fittingSize
        let image = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in warning })
        let added = size.width - plain.fittingSize.width
        let wideHeight = wide.fittingSize.height
        let narrowHeight = narrow.fittingSize.height
        let wrapped = try #require(ComponentGallery.bitmap(size: narrow.fittingSize, appearance: appearance) { _ in narrow })

        // Assert
        #expect(image.pixelsWide > 0 && image.pixelsHigh > 0)
        #expect(abs(added - 18) <= 0.5)
        #expect(wrapped.pixelsWide == 280)
        #expect(narrowHeight > wideHeight + 8)
    }
}
