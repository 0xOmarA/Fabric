import AppKit
import FabricComponents
import FabricUI
import Foundation
import SwiftUI
import Testing

/// The typography sheet's specimens on the fills their roles are read on (2.2, 2.6.3, 2.6.5), C47's two label lines
/// (3.14.6, 3.14.7), C37's glyph at full strength and its own size, C29's still typing dots, C67's Edit link, C69's
/// pop-up size, C28's corner badges on rooms only and the field sheet's desktop, over the production view classes
/// and the gallery's own cells.
@MainActor
@Suite
struct SpecimenAndNoticeTests {
    /// 2.2 and 2.6: every type specimen sits on the surface its role is read on, so its text reaches 3:1 there; the
    /// count pill's digits, the rail badge's digits and the account tile's letter are dark on light fills and sit on
    /// those fills, as the selected row's text sits on its pill.
    @Test(arguments: DesignAppearance.allCases)
    func typographySpecimensSitOnTheSurfacesTheirRolesAreReadOn(in appearance: DesignAppearance) throws {
        // Arrange
        let cells = ComponentGallery.cells(of: .typography, appearance: appearance, options: .standard)

        // Act
        var ratios: [String: CGFloat] = [:]
        for cell in cells {
            let label = try #require(Self.descendants(of: cell.view).compactMap { $0 as? NSTextField }.first, "\(cell.state)")
            let ink = try #require(Self.foreground(of: label.attributedStringValue).map { FabricColor.components(of: $0, in: appearance) }, "\(cell.state)")
            let surface = cell.background.colour(in: appearance)
            let fill = cell.view === label ? nil : cell.view.layer?.backgroundColor.flatMap(Self.colour(cg:))
            let backdrop = fill.map { $0.over(surface) } ?? surface
            ratios[cell.state] = ink.over(backdrop).contrast(with: backdrop)
        }

        // Assert
        let illegible = ratios.filter { $0.value < 3 }.mapValues { ($0 * 100).rounded() / 100 }
        #expect(illegible.isEmpty, "\(illegible)")
        #expect(ratios.count == GallerySamples.typographyStates.count)
    }

    /// 3.14.7: a verification request's band reads "Verification request · 9:41 AM" in tabular figures with no `eye`,
    /// since the request is the other person's own message; 3.14.6: an identity change keeps "Only visible to you"
    /// after the `eye`. Both labels start the text column, and VoiceOver reads the label before the sentence.
    @Test func verificationRequestBandNamesTheRequestAndNeverClaimsToBePrivate() throws {
        // Arrange
        let actions = [StateAction(title: "Ignore") {}, StateAction(title: "Verify…") {}]
        let request = LocalNoticeBandView(notice: .verificationRequest(time: "9:41 AM"), sentence: "Ava Chen wants to verify.", detail: nil, actions: actions, appearance: .light)
        let change = LocalNoticeBandView(notice: .identityChange, sentence: "Ava Chen's identity changed", detail: nil, actions: actions, appearance: .light)

        // Act
        for band in [request, change] {
            band.setFrameSize(NSSize(width: 620, height: 120))
            band.layoutSubtreeIfNeeded()
        }
        let eye = try #require(change.eye)
        let requestImages = Self.descendants(of: request).filter { $0 is NSImageView }
        let font = Self.font(of: request.visibility.attributedStringValue)

        // Assert
        #expect(request.eye == nil && requestImages == [request.symbol])
        #expect(StateAndMarkTests.plain(request.visibility.stringValue) == "Verification request · 9:41 AM")
        #expect(request.visibility.frame.minX == eye.frame.minX, "\(request.visibility.frame) against \(eye.frame)")
        #expect(font == FabricFont.font(size: FabricFont.font(.localNoticeLabel).pointSize, weight: .regular, design: .monospacedDigits))
        #expect(request.accessibilityLabel().map(StateAndMarkTests.plain) == "Verification request · 9:41 AM, Ava Chen wants to verify.")
        #expect(change.visibility.stringValue == "Only visible to you" && change.visibility.frame.minX > eye.frame.maxX)
        #expect(request.kind == .verificationRequest && change.kind == .identityChange)
    }

    /// C37 and 2.6.10: a banner's glyph draws every layer in its kind's glyph role, so the triangle's and the circle's
    /// bodies meet 3:1 on the fill, at its own 20 pt size (never scaled into a box), its ink top on the title's cap
    /// height and its ink centred in the 20 pt column.
    @Test(arguments: BannerKind.allCases)
    func bannerGlyphDrawsAtFullStrengthAndItsOwnSize(of kind: BannerKind) throws {
        // Arrange
        let banner = BannerCardView(
            kind: kind, text: BannerText(title: "Your session ended", body: "Your messages and keys stay on this Mac."), actions: [], close: nil, appearance: .light)
        banner.appearance = NSAppearance(named: .aqua)
        banner.setFrameSize(NSSize(width: 600, height: 80))
        banner.layoutSubtreeIfNeeded()
        let image = try #require(banner.glyph.image)
        let ink = try #require(SymbolInk.bounds(of: image))

        // Act
        let grid = try PixelGrid(GalleryRenderer.bitmap(of: banner))
        let frame = banner.glyph.frame
        let inkTop = frame.minY + image.size.height - ink.maxY
        let inkLeft = frame.minX + ink.minX
        let body = grid[x: Int(((inkLeft + ink.width * 0.25) * 2).rounded()), y: Int(((inkTop + ink.height * 0.75) * 2).rounded())]
        let capTop = banner.titleLabel.frame.minY + banner.titleLabel.firstBaselineOffsetFromTop - FabricFont.font(.bannerTitle).capHeight

        // Assert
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
        // Arrange
        let dots = TypingDotsView(motion: .standard)

        // Act
        let still = dots.dots.map(\.opacity)
        let start = (0..<3).map { TypingDotsView.opacity(ofDot: $0, at: 0) }

        // Assert
        #expect(abs(still[0] - 1) < 0.001)
        #expect(abs(still[1] - (1 - 0.65 / 3)) < 0.001 && abs(still[2] - (1 - 0.65 * 2 / 3)) < 0.001, "\(still)")
        #expect(abs(start[0] - 0.35) < 0.001 && start[1] > start[0] && start[2] > start[1], "\(start)")
        #expect(dots.dots.allSatisfy { $0.animation(forKey: "opacity") != nil })
    }

    /// C67: a label and value row's "Edit" is 13 pt Semibold in `link`, lighter than the row's 13 pt Bold label.
    @Test func editLinkIsThirteenPointSemiboldLink() throws {
        // Arrange
        let card = ContentCardView(rows: [.labelValue(label: "Display name", value: "Noor Haddad", edit: "Edit")], width: 420, appearance: .light)

        // Act
        let labels = Self.descendants(of: card).compactMap { $0 as? NSTextField }
        let edit = try #require(labels.first { $0.stringValue == "Edit" })
        let font = Self.font(of: edit.attributedStringValue)
        let colour = Self.foreground(of: edit.attributedStringValue)

        // Assert
        #expect(font == FabricFont.font(size: 13, weight: .semibold, design: .standard), "\(String(describing: font))")
        #expect(colour.map { FabricColor.components(of: $0, in: .light) } == FabricColor.resolved(.link, in: .light))
        #expect(edit.accessibilityRole() == .link)
    }

    /// C69: a pop-up row's select is Slack's (`preferences/003`'s "Everything"): an `NSPopUpButton` that draws its own
    /// 36 pt bordered box, at least 240 pt wide and as wide as its widest item with the insets and chevron.
    @Test func popUpRowIsSlacksThirtySixPointSelect() throws {
        // Arrange
        let host = NSHostingView(rootView: PrefsPopUpRow("Text size", items: ["Small", "Default", "Much larger than default"], selection: .constant(1)))

        // Act
        host.setFrameSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let button = try #require(Self.descendants(of: host).compactMap { $0 as? PrefsSelectButton }.first)

        // Assert
        #expect(!button.isBordered)
        let box = button.alignmentRect(forFrame: button.frame)
        #expect(abs(box.height - PrefsSelectButton.height) < 0.5, "\(box)")
        #expect(abs(box.width - max(PrefsSelectButton.minimumWidth, button.intrinsicContentSize.width)) < 0.5, "\(box) against \(button.intrinsicContentSize)")
        #expect(abs(button.frame.height - box.height - 2 * SlackFocus.halo) < 0.5, "the frame leaves room for the focus halo: \(button.frame)")
        #expect(button.titleOfSelectedItem == "Default")
    }

    /// C28: corner badges go only on rooms (one letter), never on a person's monogram, which carries presence; every
    /// badged avatar of the avatar sheet shows a room.
    @Test func cornerBadgesSitOnlyOnRooms() {
        // Arrange
        let cells = ComponentGallery.cells(of: .avatars, appearance: .light, options: .standard)

        // Act
        let badged = cells.compactMap { cell -> AvatarView? in
            guard let avatar = cell.view as? AvatarView, case .badge = avatar.mark else {
                return nil
            }
            return avatar
        }

        // Assert
        #expect(badged.count >= 3)
        for avatar in badged {
            guard case .roomMonogram = avatar.content else {
                Issue.record("a badge on \(avatar.content)")
                continue
            }
        }
    }

    /// 2.9.12: the field sheet's windows stand on a desktop that neither the field nor `cardBackground` matches, so a
    /// window's corners and an edge-to-edge card's trailing edge show in every appearance.
    @Test(arguments: DesignAppearance.allCases)
    func fieldCellsStandOnADesktopUnlikeTheCardAndTheField(in appearance: DesignAppearance) {
        // Arrange
        let cells = ComponentGallery.cells(of: .fieldAndCards, appearance: appearance, options: .standard)

        // Act
        let desktops = cells.compactMap { $0.view.layer?.backgroundColor.flatMap(Self.colour(cg:)) }

        // Assert
        let card = FabricColor.resolved(.cardBackground, in: appearance)
        let field = GalleryBackground.field.colour(in: appearance)
        #expect(desktops.count == cells.count)
        #expect(desktops.allSatisfy { $0.deltaE(to: card) > 10 && $0.deltaE(to: field) > 10 }, "\(desktops.map { String($0.hex, radix: 16) })")
    }

    /// The foreground colour of the first run of `text`.
    static func foreground(of text: NSAttributedString) -> NSColor? {
        (try? AttributedString(text, including: \.appKit))?.runs.first?.appKit.foregroundColor
    }

    /// The font of the first run of `text`.
    static func font(of text: NSAttributedString) -> NSFont? {
        text.length > 0 ? text.fontAttributes(in: NSRange(location: 0, length: 1))[.font] as? NSFont : nil
    }

    /// A layer's colour in sRGB.
    static func colour(cg: CGColor) -> SRGBValue? {
        guard let converted = cg.converted(to: SRGBValue.colourSpace, intent: .defaultIntent, options: nil), let parts = converted.components, parts.count == 4 else {
            return nil
        }
        return SRGBValue(red: parts[0], green: parts[1], blue: parts[2], alpha: parts[3])
    }

    /// `colour` in sRGB.
    static func colour(_ colour: NSColor?) -> SRGBValue? {
        guard let srgb = colour?.usingColorSpace(.sRGB) else {
            return nil
        }
        return SRGBValue(red: srgb.redComponent, green: srgb.greenComponent, blue: srgb.blueComponent, alpha: srgb.alphaComponent)
    }

    /// Every view under `root`, `root` included.
    static func descendants(of root: NSView) -> [NSView] {
        [root] + root.subviews.flatMap(descendants)
    }
}
