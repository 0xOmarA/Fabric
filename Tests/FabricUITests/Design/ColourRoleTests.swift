import AppKit
import FabricUI
import Foundation
import Testing

/// The colour roles of DESIGN.md 2.6 and 2.7. The value and contrast rules run off the main actor; only the tests that
/// resolve AppKit colours in an appearance or build a layer take it.
@Suite
struct ColourRoleTests {
    /// Every role's `NSColor` resolves, drawn in Aqua and in Dark Aqua, to the role's value there; an appearance the
    /// system reports as high contrast, or a standard one with Increase Contrast in the display options, selects the
    /// high-contrast values; roles whose definition differs between appearances resolve differently. Weaker oracle: no
    /// high-contrast `NSAppearance` exists offscreen (`NSAppearance(named:)` answers with the standard one), so the
    /// high-contrast branch is checked through the name `bestMatch` would give.
    @Test @MainActor func colourRolesResolveInFourAppearances() throws {
        // Arrange
        let dark = try #require(NSAppearance(named: .darkAqua))
        let light = try #require(NSAppearance(named: .aqua))

        // Act
        var mismatches: [String] = []
        for role in ColourRole.allCases {
            for appearance in [DesignAppearance.light, .dark] {
                let drawn = FabricColor.components(of: FabricColor.color(role), in: appearance)
                let expected = FabricColor.resolved(role, in: appearance)
                if drawn.deltaE(to: expected) > 0.3 || abs(drawn.alpha - expected.alpha) > 0.01 {
                    mismatches.append("\(role) \(appearance)")
                }
            }
        }
        let differing = ColourRole.allCases.filter { $0.definition.light != $0.definition.dark }
        let resolvedDiffer = differing.filter { FabricColor.resolved($0, in: .light) != FabricColor.resolved($0, in: .dark) }
        let matched = [NSAppearance.Name.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua].map(DesignAppearance.init(bestMatch:))
        let increased = [DesignAppearance(light, contrast: .increased), DesignAppearance(dark, contrast: .increased), DesignAppearance(dark)]

        // Assert
        #expect(mismatches.isEmpty, "\(mismatches)")
        #expect(resolvedDiffer.count == differing.count)
        #expect(matched == [.light, .dark, .highContrastLight, .highContrastDark])
        #expect(increased == [.highContrastLight, .highContrastDark, .dark])
        #expect(DesignAppearance.matchOrder.first == .accessibilityHighContrastDarkAqua)
        #expect(FabricColor.resolved(.bubbleSentTop, in: .light).hex == 0x5AC8FA)
        #expect(FabricColor.resolved(.bubbleSentTop, in: .dark).hex == 0x409CFF)
        #expect(FabricColor.resolved(.bubbleSentTop, in: .highContrastLight).hex == 0x0071EB)
        #expect(FabricColor.resolved(.bubbleSentTop, in: .highContrastDark).hex == 0x0069DB)
    }

    /// Every role's light value is a system definition: an AppKit colour (or a treatment of one) or one of the listed
    /// ChatKit values; none is a value measured from the captures (D34).
    @Test func lightValuesAreSystemDefinitions() {
        // Arrange
        let roles = ColourRole.allCases

        // Act
        let measured = roles.filter { !$0.definition.light.isSystemDefinition }
        let chatKitNames = Set(ChatKitColour.allCases.map(\.rawValue))

        // Assert
        #expect(measured.isEmpty, "\(measured)")
        #expect(chatKitNames == [
            "CKBlueBalloonColor0", "CKBlueBalloonColor1", "CKGreenBalloonColor0", "CKGreenBalloonColor1", "CKGrayBalloonColorLightMode",
            "CKReplyBlueBalloonColor", "CKReplyBlueTextColor", "CKReplyGrayBalloonColor", "CKReplyGrayTextColor", "CKReplyLineColor",
            "CKMessageAcknowledgmentRedColor", "CKInlineReplyTranscriptBackgroundColor",
        ])
        #expect(ColourValue.measured(0x3A3A3C).isSystemDefinition == false)
    }

    /// Every text and glyph pair meets its ratio (4.5:1 small text, 3:1 large text and glyphs) in all four appearances,
    /// except, in standard contrast, exactly the Messages-parity pairs of DESIGN.md 2.6 (D24's white on the sent and
    /// plain stops and on `pollTint`, then Messages' system and ChatKit colours), and, under Increase Contrast, only
    /// pairs made of system colours, which the system's own Increase Contrast adjusts.
    @Test func textPairsMeetContrast() {
        // Arrange
        let pairs = ContrastRules.pairs

        // Act
        var failures: [String] = []
        var systemBelow: Set<String> = []
        for pair in pairs {
            for appearance in DesignAppearance.allCases {
                let ratio = ContrastRules.ratio(of: pair, in: appearance)
                if !ContrastRules.meets(pair, in: appearance) {
                    failures.append("\(Self.name(of: pair)) (\(pair.use)) in \(appearance): \((ratio * 100).rounded() / 100)")
                }
                if appearance.isHighContrast, ratio < pair.required {
                    systemBelow.insert(Self.name(of: pair))
                }
            }
        }
        let parity = Set(pairs.filter { $0.standard == .messagesParity }.map(Self.name))
        let required = pairs.filter { $0.standard == .required }

        // Assert
        #expect(failures.isEmpty, "\(failures)")
        #expect(parity == [
            "bubbleTextSent@bubbleSentTop", "bubbleTextSent@bubbleSentBottom", "bubbleTextSent@bubblePlainTop", "bubbleTextSent@bubblePlainBottom",
            "bubbleLinkSent@bubbleSentBottom", "bubbleTextSent@codeBackgroundSent+bubbleSentBottom", "pollVotedText@pollTint",
            "bubbleLinkReceived@bubbleReceived", "replyQuoteTextOwn@transcriptBackground", "replyQuoteTextOther@transcriptBackground",
            "secondaryLabel@transcriptBackground", "statusText@transcriptBackground", "statusInteractive@transcriptBackground",
            "failure@transcriptBackground", "pollUnvotedText@pollUnvotedFill+transcriptBackground", "secondaryLabel@contentCardFill+transcriptBackground",
            "secondaryLabel@overlayOpaque", "tapbackHeart@tapbackOther",
        ])
        #expect(systemBelow == [
            "secondaryLabel@transcriptBackground", "statusText@transcriptBackground", "statusInteractive@transcriptBackground",
            "failure@transcriptBackground", "secondaryLabel@contentCardFill+transcriptBackground", "secondaryLabel@overlayOpaque",
        ])
        #expect(required.allSatisfy { pair in DesignAppearance.allCases.allSatisfy { ContrastRules.ratio(of: pair, in: $0) >= pair.required } })
    }

    /// A pair's name: the text role, "@", and the layers top first joined by "+".
    static func name(of pair: ContrastPair) -> String {
        pair.text.rawValue + "@" + pair.layers.map(\.rawValue).joined(separator: "+")
    }

    /// The sent gradient follows 2.7's span model: in dark the stops at window y 156, 392 and 1007 of a 1,084 pt visible
    /// transcript are #3A9BFF, #329AFF and #1C96FF, the bottom reaches 0.6 of the way; in light the span is the whole
    /// height, top #5AC8FA to `systemBlue`; positions outside the visible rect clamp; the plain kind takes the green stops;
    /// and a bubble layer takes the stops of its frame.
    @Test @MainActor func sentFillFollowsTheSpanModel() {
        // Arrange
        let height: CGFloat = 1_084
        let bubble = BubbleLayer()
        bubble.frame = CGRect(x: 0, y: 0, width: 120, height: 32)

        // Act
        let dark = [156, 392, 1_007].map { BubblePalette.fill(at: CGFloat($0), visibleHeight: height, kind: .sent, appearance: .dark).hex }
        let lightTop = BubblePalette.fill(at: 0, visibleHeight: height, kind: .sent, appearance: .light).hex
        let lightBottom = BubblePalette.fill(at: height, visibleHeight: height, kind: .sent, appearance: .light).hex
        let darkBottom = BubblePalette.fill(at: height, visibleHeight: height, kind: .sent, appearance: .dark)
        let above = BubblePalette.fill(at: -50, visibleHeight: height, kind: .sent, appearance: .dark)
        let below = BubblePalette.fill(at: height + 50, visibleHeight: height, kind: .sent, appearance: .dark)
        let plainTop = BubblePalette.fill(at: 0, visibleHeight: height, kind: .plain, appearance: .light).hex
        let highContrast = BubblePalette.fill(at: 0, visibleHeight: height, kind: .sent, appearance: .highContrastDark).hex
        let stops = BubblePalette.stops(frameMinY: 500, frameMaxY: 600, visibleTop: 100, visibleHeight: height, kind: .sent, appearance: .dark)
        bubble.apply(BubbleStyle(side: .sent, tail: .curled, variant: .own(.sent, stops)), appearance: .dark, options: .standard)

        // Assert
        #expect(dark == [0x3A9BFF, 0x329AFF, 0x1C96FF])
        #expect(lightTop == 0x5AC8FA)
        #expect(lightBottom == 0x0088FF)
        #expect(darkBottom.hex == SRGBValue(hex: 0x409CFF).mixed(toward: SRGBValue(hex: 0x0091FF), by: 0.6).hex)
        #expect(above.hex == 0x409CFF)
        #expect(below == darkBottom)
        #expect(plainTop == 0x53E678)
        #expect(highContrast == 0x0069DB)
        #expect(stops.top == BubblePalette.fill(at: 400, visibleHeight: height, kind: .sent, appearance: .dark))
        #expect(bubble.fillStops == [stops.top, stops.bottom])
    }
}
