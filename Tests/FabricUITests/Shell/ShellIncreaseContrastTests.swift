import AppKit
import FabricCore
import Testing

@testable import FabricUI

/// The shell under Increase Contrast (DESIGN.md 2.9.6, 2.9.9, 3.7.4), in light and dark, with the display options the
/// window gives its parts: offscreen no appearance reports Increase Contrast (`NSAppearance(named:)` answers a
/// high-contrast name with the standard appearance, 5.4), so what follows the options is all that draws Fabric's
/// increased-contrast values in a render. The shell's cards carry a 1 pt `cardEdge` all round instead of the light
/// container's nothing or the dark rim, and the conversation header's roles take their increased-contrast values,
/// with the "Not encrypted" badge's 1 pt edge; turning the setting off again gives back the standard forms.
@MainActor
struct ShellIncreaseContrastTests {
    /// A shell over empty contents in a window of the main window's default size, in `appearance`, following `options`,
    /// laid out.
    static func shell(_ appearance: DesignAppearance, options: DisplayOptionsSource) -> (ShellRootController, NSWindow) {
        let shell = ShellRootController(list: NSViewController(), conversation: NSViewController(), right: NSViewController(), options: options)
        for controller in [shell.listPane.content, shell.conversationCard.content, shell.rightCard.content] {
            controller.view = NSView()
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1_440, height: 900), styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = appearance.appearance
        window.contentViewController = shell
        shell.split.showRightCard(true)
        shell.view.layoutSubtreeIfNeeded()
        return (shell, window)
    }

    /// The edge a card draws inside its outline, above its content: the stroke of its overlay's edge layer.
    static func edgeStroke(of card: FloatingCardView) -> (width: CGFloat, colour: SRGBValue?)? {
        let overlay = card.subviews.first { $0 is CardEdgeOverlay }
        guard let edge = overlay?.layer?.sublayers?.compactMap({ $0 as? InsideEdgeLayer }).first, !edge.isHidden else {
            return nil
        }
        return (edge.lineWidth, value(of: edge.strokeColor))
    }

    /// `colour` as sRGB numbers.
    static func value(of colour: CGColor?) -> SRGBValue? {
        guard let colour, let space = CGColorSpace(name: CGColorSpace.sRGB), let converted = colour.converted(to: space, intent: .defaultIntent, options: nil),
            let parts = converted.components, parts.count == 4
        else {
            return nil
        }
        return SRGBValue(red: parts[0], green: parts[1], blue: parts[2], alpha: parts[3])
    }

    /// Whether two colours are the same to within one step of eight bits.
    static func same(_ value: SRGBValue?, _ expected: SRGBValue) -> Bool {
        guard let value else {
            return false
        }
        return [value.red - expected.red, value.green - expected.green, value.blue - expected.blue, value.alpha - expected.alpha]
            .allSatisfy { abs($0) <= 1.5 / 255 }
    }

    /// With Increase Contrast in the window's display options, the conversation card and the right card beside it carry
    /// `cardEdge`'s increased-contrast value as a 1 pt edge all round, in light and in dark, where the standard shell
    /// draws nothing in light and the dark `cardRim`; the setting turned off while the window is up gives the standard
    /// separation back, and turned on again the edge, on the same cards.
    @Test(arguments: [DesignAppearance.light, .dark])
    func shellCardsCarryTheirEdgeUnderIncreaseContrast(_ appearance: DesignAppearance) throws {
        // Arrange
        let options = DisplayOptionsSource.fixed(DisplayOptions(contrast: .increased))
        let (shell, window) = Self.shell(appearance, options: options)
        let cards = [shell.conversationCard.card, shell.rightCard.card]
        let edge = FabricColor.resolved(.cardEdge, in: appearance.highContrast)

        // Act
        let increased = cards.map { (separation: $0.appliedSeparation, stroke: Self.edgeStroke(of: $0)) }
        options.set(.standard)
        shell.view.layoutSubtreeIfNeeded()
        let standard = cards.map { (separation: $0.appliedSeparation, stroke: Self.edgeStroke(of: $0)) }
        options.set(DisplayOptions(contrast: .increased))
        shell.view.layoutSubtreeIfNeeded()
        let again = cards.map(\.appliedSeparation)

        // Assert
        #expect(window.isVisible == false)
        for card in increased {
            #expect(card.separation == .edge)
            #expect(card.stroke?.width == 1)
            #expect(Self.same(card.stroke?.colour, edge), "\(String(describing: card.stroke)) against \(edge)")
        }
        #expect(standard.allSatisfy { $0.separation != .edge })
        if appearance.isDark {
            #expect(standard.allSatisfy { Self.same($0.stroke?.colour, FabricColor.resolved(.cardRim, in: .dark)) }, "\(standard.map(\.stroke))")
        } else {
            #expect(standard.allSatisfy { $0.stroke == nil }, "\(standard.map(\.stroke))")
        }
        #expect(again == [.edge, .edge])
    }

    /// A room's header with the "Not encrypted" badge, the facepile and the Messages tab selected, 1,000 pt wide, in
    /// `appearance`, following `options`, laid out.
    static func header(_ appearance: DesignAppearance, options: DisplayOptionsSource) -> ConversationHeaderView {
        let header = ConversationHeaderView()
        header.options = options
        header.appearance = appearance.appearance
        header.frame = CGRect(x: 0, y: 0, width: 1_000, height: ConversationHeaderView.height)
        header.show(
            ConversationHeaderContent(
                name: "design-review", kind: .privateRoom, star: .off, notEncrypted: true, topic: "Weekly critique of the shell",
                members: HeaderMembers(faces: ["@ava:example.org", "@ben:example.org"].map { .defaultAvatar(userID: $0) }, count: 12),
                alerts: .alerting, tabs: .all, conversation: "!room"))
        header.layoutSubtreeIfNeeded()
        return header
    }

    /// What the header draws that 3.7.4 changes under Increase Contrast: the underline's colour, the badge's edge and
    /// words, and the facepile's edge pixels.
    static func drawn(_ header: ConversationHeaderView) throws -> (underline: SRGBValue?, badgeEdge: CGFloat, badgeEdgeColour: SRGBValue?, badgeWords: SRGBValue?, facepile: [SRGBValue]) {
        let badge = try #require(header.subviews.compactMap { $0 as? NotEncryptedBadge }.first)
        badge.updateLayer()
        let words = badge.subviews.compactMap { $0 as? NSTextField }.first?.textColor
        var wordsValue: SRGBValue?
        badge.effectiveAppearance.performAsCurrentDrawingAppearance {
            wordsValue = Self.value(of: words?.cgColor)
        }
        let rep = try #require(header.bitmapImageRepForCachingDisplay(in: header.bounds))
        header.cacheDisplay(in: header.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / header.bounds.width
        let box = header.facepileBox.frame
        let facepile = [CGPoint(x: box.minX + 0.5, y: box.midY), CGPoint(x: box.midX, y: box.minY + 0.5)].map { point in
            let colour = rep.colorAt(x: Int(point.x * scale), y: Int(point.y * scale))?.usingColorSpace(.sRGB)
            return SRGBValue(red: colour?.redComponent ?? 0, green: colour?.greenComponent ?? 0, blue: colour?.blueComponent ?? 0, alpha: colour?.alphaComponent ?? 0)
        }
        return (Self.value(of: header.underline.layer?.backgroundColor), badge.layer?.borderWidth ?? 0, Self.value(of: badge.layer?.borderColor), wordsValue, facepile)
    }

    /// With Increase Contrast in its display options the header draws 3.7.4's increased-contrast forms in light and in
    /// dark: the selected tab's underline in `tabUnderline`'s increased-contrast value, the facepile's outline in
    /// `headerButtonEdge`'s, and the "Not encrypted" badge's words in `metaText`'s with its 1 pt `notEncryptedBadgeEdge`
    /// (the increased-contrast `hairline`); turned off while it shows, the standard values come back and the badge's
    /// edge goes.
    @Test(arguments: [DesignAppearance.light, .dark])
    func headerTakesItsIncreasedContrastValues(_ appearance: DesignAppearance) throws {
        // Arrange
        let options = DisplayOptionsSource.fixed(DisplayOptions(contrast: .increased))
        let header = Self.header(appearance, options: options)
        let high = appearance.highContrast

        // Act
        let increased = try Self.drawn(header)
        options.set(.standard)
        header.layoutSubtreeIfNeeded()
        let standard = try Self.drawn(header)

        // Assert
        #expect(FabricColor.resolved(.headerButtonEdge, in: high) != FabricColor.resolved(.headerButtonEdge, in: appearance))
        #expect(Self.same(increased.underline, FabricColor.resolved(.tabUnderline, in: high)), "\(String(describing: increased.underline))")
        #expect(increased.facepile.allSatisfy { Self.same($0, FabricColor.resolved(.headerButtonEdge, in: high)) }, "\(increased.facepile)")
        #expect(increased.badgeEdge == 1)
        #expect(Self.same(increased.badgeEdgeColour, FabricColor.resolved(.notEncryptedBadgeEdge, in: high)), "\(String(describing: increased.badgeEdgeColour))")
        #expect(Self.same(increased.badgeWords, FabricColor.resolved(.metaText, in: high)), "\(String(describing: increased.badgeWords))")
        #expect(Self.same(standard.underline, FabricColor.resolved(.tabUnderline, in: appearance)), "\(String(describing: standard.underline))")
        #expect(standard.facepile.allSatisfy { Self.same($0, FabricColor.resolved(.headerButtonEdge, in: appearance)) }, "\(standard.facepile)")
        #expect(standard.badgeEdge == 0)
        #expect(Self.same(standard.badgeWords, FabricColor.resolved(.metaText, in: appearance)), "\(String(describing: standard.badgeWords))")
    }
}
