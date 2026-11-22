import AppKit
import FabricComponents
import Foundation
import Testing

/// The isolated account foot band in every combination of copy, appearance and measured width.
@MainActor
struct AccountReminderGalleryTests {
    /// A resolved sentence and remedy title, supplied by a host with no account dependencies.
    struct Reminder: Sendable {
        /// The full sentence the reminder reads.
        let sentence: String
        /// The title of the single remedy.
        let action: String
        /// Bell for notification permission, lock for encryption reminders.
        let glyph: String
    }

    /// The account host has nine facts. Three of the permission facts intentionally share their presentation.
    nonisolated static let reminders: [Reminder] = [
        Reminder(sentence: "This Mac needs your permission to show notifications.", action: "Turn on notifications", glyph: "\u{1F514}"),
        Reminder(sentence: "Notifications are off for this Mac.", action: "Turn on notifications", glyph: "\u{1F514}"),
        Reminder(sentence: "Notifications are off for this Mac.", action: "Turn on notifications", glyph: "\u{1F514}"),
        Reminder(sentence: "Notifications are off for this Mac.", action: "Turn on notifications", glyph: "\u{1F514}"),
        Reminder(sentence: "Verify this Mac to read and send encrypted messages.", action: "Verify this Mac", glyph: "\u{1F512}"),
        Reminder(sentence: "Finish setting up your identity to verify your other devices.", action: "Continue Setup…", glyph: "\u{1F512}"),
        Reminder(sentence: "Set up recovery to be able to read your encrypted messages on a new device.", action: "Set Up Recovery…", glyph: "\u{1F512}"),
        Reminder(sentence: "Save your recovery key somewhere you can find it again.", action: "Show Recovery Key…", glyph: "\u{1F512}"),
        Reminder(sentence: "This Mac does not have the key to your message backup.", action: "Restore from Recovery Key…", glyph: "\u{1F512}"),
    ]

    /// Catches missing or overlapping click targets, unreadable copy, and an incorrect band fill.
    @Test(arguments: reminders, ComponentGalleryAppearance.allCases)
    func galleryKeepsEveryRemedyReachable(_ reminder: Reminder, _ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let style = Self.look(appearance)
        let banner = Self.banner(reminder, look: { _ in style })
        let widths: [CGFloat] = [400, 696, 1_368]

        // Act
        let frames = try widths.map { width in
            let bitmap = try #require(ComponentGallery.bitmap(size: NSSize(width: width, height: 48), appearance: appearance) { _ in banner })
            try FrameGalleryPicture.write(bitmap, named: "account-reminder-\(reminder)-\(Int(width))-\(appearance)")
            let image = try #require(bitmap.cgImage)
            let bytes = try #require(image.dataProvider?.data as Data?)
            try #require(image.bitsPerPixel == 32 && image.alphaInfo == .premultipliedLast)
            let sample = image.bytesPerRow * (image.height / 2) + 40
            try #require(bytes.count >= sample + 4)
            return (bounds: banner.bounds, link: banner.actionButton.frame, close: banner.dismissButton.frame,
                    red: Int(bytes[sample]), green: Int(bytes[sample + 1]), blue: Int(bytes[sample + 2]))
        }

        // Assert
        #expect(banner.accessibilityRole() == .group && banner.accessibilityLabel() == reminder.sentence)
        #expect(banner.bell.stringValue == reminder.glyph)
        #expect(!banner.bell.isAccessibilityElement() && !banner.sentenceLabel.isAccessibilityElement())
        #expect(banner.actionButton.title == reminder.action && banner.dismissButton.accessibilityLabel() == "Close")
        #expect(banner.actionButton.isEnabled && banner.dismissButton.isEnabled)
        #expect(banner.usesUnderlinedAction == (appearance == .dark || appearance == .increasedDark))
        let expected = Self.rgb(appearance)
        for frame in frames {
            #expect(frame.bounds.height == 48)
            #expect(frame.bounds.maxX - frame.close.midX == 20)
            #expect(frame.close.size == NSSize(width: 28, height: 28))
            #expect(frame.bounds.contains(frame.close) && frame.bounds.contains(frame.link))
            #expect(frame.link.width > 0 && frame.link.maxX == frame.close.minX - 8)
            #expect(abs(frame.red - expected.red) <= 4 && abs(frame.green - expected.green) <= 4 && abs(frame.blue - expected.blue) <= 4)
        }
        #expect(banner.sentenceLabel.stringValue == reminder.sentence && banner.sentenceLabel.toolTip == nil)
    }

    /// A resize keeps complete words, full accessible copy, and one call for each action.
    @Test func narrowBandAbbreviatesOnlyTheVisibleSentence() throws {
        // Arrange
        let reminder = Reminder(
            sentence: "Set up recovery to be able to read your encrypted messages on a new device.",
            action: "Set Up Recovery…", glyph: "\u{1F512}")
        var actions: [String] = []
        let banner = Self.banner(reminder, look: { _ in Self.look(.light) }, link: { actions.append("remedy") }, close: { actions.append("close") })

        // Act
        _ = try #require(ComponentGallery.bitmap(size: CGSize(width: 400, height: 48), appearance: .light) { _ in banner })
        let shown = banner.sentenceLabel.stringValue
        banner.actionButton.performClick(nil)
        banner.dismissButton.performClick(nil)

        // Assert
        #expect(shown.hasSuffix("…") && shown.count > 1)
        #expect(reminder.sentence.hasPrefix(String(shown.dropLast()) + " "))
        #expect(banner.sentenceLabel.toolTip == reminder.sentence && banner.accessibilityLabel() == reminder.sentence)
        #expect(actions == ["remedy", "close"])
    }

    /// Restoring a whole word through a one-point resize keeps the remedy anchored to the 28 pt dismiss target.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func remedyKeepsItsDismissClearanceAtWordBreaks(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let reminder = Reminder(
            sentence: "Set up recovery to be able to read your encrypted messages on a new device.",
            action: "Set Up Recovery…", glyph: "\u{1F512}")
        let banner = Self.banner(reminder, look: { _ in Self.look(appearance) })

        // Act
        let observations = (340...650).map { width in
            banner.setFrameSize(CGSize(width: width, height: 48))
            banner.layout()
            return (width: width, shown: banner.sentenceLabel.stringValue,
                    gap: banner.dismissButton.frame.minX - banner.actionButton.frame.maxX)
        }
        let (narrow, wide) = try #require(zip(observations, observations.dropFirst()).first { first, second in first.shown != second.shown })
        for width in [narrow.width, wide.width] {
            _ = try #require(ComponentGallery.bitmap(size: CGSize(width: width, height: 48), appearance: appearance) { _ in banner })
        }

        // Assert
        #expect(wide.width - narrow.width == 1 && wide.shown.count > narrow.shown.count)
        #expect(abs(wide.gap - narrow.gap) <= 0.5)
        #expect(observations.allSatisfy { abs($0.gap - 8) <= 0.5 })
        #expect(banner.accessibilityLabel() == reminder.sentence)
    }

    /// Native cell tracking draws a held face on the permission band's Close control before it dismisses anything.
    /// Each stage captures the band's actual pixels from an area beside the Close glyph.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func closeShowsTheNativeHeldFaceBeforeRelease(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let style = Self.look(appearance)
        let width: CGFloat = 620
        let font = NSFont.systemFont(ofSize: 15, weight: .bold)
        let mark = NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
        let alpha: CGFloat = appearance.increasedContrast ? 0.06 : style.underlineLink ? 0.035 : 0.03
        let close = ContentButtonView(
            .icon(mark, "Close"), metrics: ContentButtonMetrics(height: 28, radius: 6, padding: 0, outlineWidth: 0, fixedWidth: 28),
            colours: { _, state, _ in
                let plate = state == .rest ? nil : style.ink.withAlphaComponent(state == .pressed ? 2 * alpha : alpha)
                return ContentButtonColours(fill: plate, ink: style.ink)
            })
        let action = NSButton()
        let link = LinkButtonPresentation(font: font, showsUnderlineAtRest: style.underlineLink, ink: { style.underlineLink ? .white : .linkColor })
        link.install(on: action, title: "Turn on notifications")
        var dismissals = 0
        let banner = AccountReminderView(
            sentence: "This Mac needs your permission to show notifications.", glyph: "🔔", font: font, glyphFont: .systemFont(ofSize: 14),
            actionButton: action, dismissButton: close, look: { _ in style }, link: {}, close: { dismissals += 1 })
        let cell = try #require(close.cell)

        func capture(_ stage: String) throws -> (red: Int, frame: CGRect, face: ButtonFaceState) {
            let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: width, height: 48), appearance: appearance) { _ in banner })
            try FrameGalleryPicture.write(bitmap, named: "account-reminder-close-\(stage)-\(appearance)")
            let frame = close.frame
            let image = try #require(bitmap.cgImage)
            let bytes = try #require(image.dataProvider?.data as Data?)
            try #require(image.bitsPerPixel == 32 && image.alphaInfo == .premultipliedLast)
            let x = Int(2 * (frame.minX + 5))
            let pixel = image.bytesPerRow * (image.height / 2) + 4 * x
            try #require(pixel < bytes.count)
            return (Int(bytes[pixel]), frame, close.faceState)
        }

        // Act
        close.setHovered(true)
        let hovered = try capture("hovered")
        cell.isHighlighted = true
        let held = try capture("held")
        let whileHeld = dismissals
        cell.isHighlighted = false
        let released = try capture("released")
        close.performClick(nil)

        // Assert
        #expect(hovered.face == .hovered && held.face == .pressed && released.face == .hovered)
        #expect(hovered.frame == held.frame && held.frame == released.frame && held.frame.size == CGSize(width: 28, height: 28))
        #expect(abs(held.red - hovered.red) >= 4 && abs(released.red - hovered.red) <= 1)
        #expect(whileHeld == 0 && dismissals == 1)
    }

    /// The palette of the reference foot band, in the gallery's four appearances.
    private static func rgb(_ appearance: ComponentGalleryAppearance) -> (red: Int, green: Int, blue: Int) {
        switch appearance {
        case .light: (228, 248, 255)
        case .dark: (1, 77, 119)
        case .increasedLight: (210, 241, 255)
        case .increasedDark: (0, 61, 96)
        }
    }

    /// Adapts the reference palette to the component's resolved appearance inputs.
    private static func look(_ appearance: ComponentGalleryAppearance) -> AccountReminderLook {
        let (red, green, blue) = rgb(appearance)
        let dark = appearance == .dark || appearance == .increasedDark
        return AccountReminderLook(
            fill: NSColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1),
            ink: dark ? .white : .black, underlineLink: dark)
    }

    /// Uses native controls as test inputs. The app's shared link and close controls have separate composition checks.
    private static func banner(
        _ reminder: Reminder, look: @escaping (NSAppearance) -> AccountReminderLook,
        link: @escaping () -> Void = {}, close: @escaping () -> Void = {}
    ) -> AccountReminderView {
        let font = NSFont.systemFont(ofSize: 15, weight: .bold)
        let action = NSButton(title: reminder.action, target: nil, action: nil)
        action.font = font
        let dismiss = NSButton(title: "×", target: nil, action: nil)
        dismiss.setAccessibilityLabel("Close")
        dismiss.cell?.setAccessibilityLabel("Close")
        return AccountReminderView(
            sentence: reminder.sentence, glyph: reminder.glyph, font: font, glyphFont: .systemFont(ofSize: 14),
            actionButton: action, dismissButton: dismiss, look: look, link: link, close: close)
    }
}
