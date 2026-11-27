import AppKit
import FabricComponents
import FabricStrings
import FabricUI
import Foundation
import ImageIO
import Testing

/// The profile card at the sizes of Slack's current card (`people/022`, `people/024`, both at 2x), and its photo.
@MainActor
struct ProfileCardTests {
    /// A card of Zoe, online, with a status, a local time and Message.
    static func card() -> ProfileCardController {
        let content = ProfileCardContent(
            name: "Zoe Maxwell", userID: "@zoe:example.org", avatar: .person("@zoe:example.org"), isVerified: false, presence: .online,
            status: "In a meeting", localTime: "11:23 PM", offersMessage: true)
        return ProfileCardController(content: content) { _ in }
    }

    /// Message is the card's filled primary action and View Profile the plain outlined one (C-431: both were outlined,
    /// with no primary).
    @Test func messageIsTheCardsPrimaryAction() throws {
        // Arrange
        let card = Self.card()
        _ = card.view

        // Act
        let message = try #require(card.buttons.first { $0.command == .message })
        let profile = try #require(card.buttons.first { $0.command == .viewProfile })

        // Assert
        #expect(message.isPrimary && !profile.isPrimary)
    }

    /// C-431: a card opened from a conversation where the person is an admin says so on a line of its own after Local
    /// Time, in the lines' type, and the card grows by that line; a person with no role gets no such line.
    @Test func theCardSaysThePersonsRoleInTheConversation() throws {
        // Arrange
        let plain = Self.card()
        let admin = ProfileCardController(content: ProfileCardContent(
            name: "Zoe Maxwell", userID: "@zoe:example.org", avatar: .person("@zoe:example.org"), isVerified: false, presence: .online,
            status: "In a meeting", localTime: "11:23 PM", offersMessage: true, role: "Admin")) { _ in }

        // Act
        for card in [plain, admin] {
            card.view.layoutSubtreeIfNeeded()
        }
        let line = (admin.view as? ProfileCardView)?.roleLine
        let local = admin.view.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue.contains("11:23 PM") }

        // Assert
        let role = try #require(line, "the admin's card has no role line")
        let time = try #require(local)
        #expect(role.stringValue == "Admin" && !role.isHidden && role.font?.pointSize == time.font?.pointSize)
        #expect(role.frame.minY >= time.frame.maxY, "the role \(role.frame) is not after Local Time \(time.frame)")
        #expect(admin.view.frame.height > plain.view.frame.height)
        #expect((plain.view as? ProfileCardView)?.roleLine == nil)
    }

    /// 340 pt wide; the 72 pt photo 16 pt in; the name in 15 pt and the user ID in 12 pt beside it; two 28 pt buttons
    /// 148 pt wide, 18 pt in and 8 pt apart, titled in 13 pt; 16 pt under them.
    @Test func cardTakesSlacksCurrentSizes() throws {
        // Arrange
        let card = Self.card()

        // Act
        let view = card.view
        view.layoutSubtreeIfNeeded()
        let photo = try #require(view.subviews.compactMap { $0 as? AvatarView }.first)
        let fields = view.subviews.compactMap { $0 as? NSTextField }
        let name = try #require(fields.first { $0.attributedStringValue.string.hasPrefix("Zoe Maxwell") })
        let userID = try #require(fields.first { $0.stringValue == "@zoe:example.org" })
        let titles = card.buttons.flatMap { $0.subviews.compactMap { $0 as? NSTextField } }

        // Assert
        #expect(view.frame.width == 340)
        #expect(photo.frame == CGRect(x: 16, y: 16, width: 72, height: 72))
        #expect(name.font?.pointSize == 15)
        #expect(name.frame.minX == 100)
        #expect(userID.font?.pointSize == 12)
        #expect(card.buttons.map(\.frame) == [CGRect(x: 18, y: 185.5, width: 148, height: 28), CGRect(x: 174, y: 185.5, width: 148, height: 28)])
        #expect(titles.allSatisfy { $0.font?.pointSize == 13 })
        #expect(view.frame.height == 230)
    }

    /// The default avatar shows until the person's photo arrives, then the photo.
    @Test func cardShowsThePhotoOnceItArrives() throws {
        // Arrange
        let card = Self.card()
        _ = card.view
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="))
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let before = card.photo

        // Act
        card.show(photo: image)

        // Assert
        #expect(before == .person("@zoe:example.org"))
        #expect(card.photo == .photo(image))
    }

    /// The profile card uses the same visible View Profile title as the conversation intro.
    @Test func profileActionMatchesTheConversationIntro() throws {
        // Arrange
        let card = ProfileCardController(
            content: ProfileCardContent(
                name: "Sender", userID: "@sender:example.org", avatar: .person("@sender:example.org"), isVerified: false, presence: nil,
                status: nil, localTime: nil, offersMessage: true)
        ) { _ in }

        // Act
        card.view.layoutSubtreeIfNeeded()
        let action = try #require(card.buttons.first { $0.command == .viewProfile })
        let title = try #require(action.subviews.compactMap { $0 as? NSTextField }.first)

        // Assert
        #expect(title.stringValue == L10n.timelineIntroViewProfile())
        #expect(action.bounds.contains(title.frame))
    }

    /// The user's own card reads "Zoe Maxwell (you)" in the name's own type, as Slack's own card does (`people/022`,
    /// `people/024`); another person's card has no "(you)".
    @Test func ownCardSaysYou() throws {
        // Arrange
        let own = ProfileCardController(
            content: ProfileCardContent(
                name: "Zoe Maxwell", userID: "@zoe:example.org", avatar: .person("@zoe:example.org"), isVerified: false, presence: nil,
                status: nil, localTime: nil, offersMessage: false, isYou: true)
        ) { _ in }
        let other = Self.card()

        // Act
        let names = [own, other].map { card -> NSTextField? in
            card.view.layoutSubtreeIfNeeded()
            return card.view.subviews.compactMap { $0 as? NSTextField }.first { $0.attributedStringValue.string.hasPrefix("Zoe Maxwell") }
        }
        let ownName = try #require(names[0])
        let range = (ownName.attributedStringValue.string as NSString).range(of: "(you)")

        // Assert
        #expect(ownName.attributedStringValue.string.hasPrefix("Zoe Maxwell (you)"))
        try #require(range.location != NSNotFound)
        #expect((ownName.attributedStringValue.fontAttributes(in: NSRange(location: range.location, length: 1))[.font] as? NSFont)?.pointSize == 15)
        #expect(names[1]?.attributedStringValue.string.contains("(you)") == false)
    }

    /// VoiceOver hears the card's presence, which the name shows only as a dot: "Profile of Zoe Maxwell, Online", "…,
    /// Away", nothing more with none; the user's own card adds "(you)".
    @Test func cardReadsItsPresenceToVoiceOver() {
        // Arrange
        func card(_ presence: PresenceMark?, isYou: Bool = false) -> ProfileCardController {
            ProfileCardController(
                content: ProfileCardContent(
                    name: "Zoe Maxwell", userID: "@zoe:example.org", avatar: .person("@zoe:example.org"), isVerified: false,
                    presence: presence, status: nil, localTime: nil, offersMessage: !isYou, isYou: isYou)
            ) { _ in }
        }

        // Act
        let labels = [card(.online), card(.away), card(nil), card(.online, isYou: true)].map { $0.view.accessibilityLabel() }

        // Assert
        #expect(
            labels == [
                "Profile of \u{2068}Zoe Maxwell\u{2069}, Online", "Profile of \u{2068}Zoe Maxwell\u{2069}, Away", "Profile of \u{2068}Zoe Maxwell\u{2069}",
                "Profile of \u{2068}Zoe Maxwell\u{2069}, (you), Online",
            ])
    }
}

/// Slack's popover card (`people/024`, `search/048`), which holds the profile card and Ask to Join's request: its own
/// white card with 8 pt corners, a 1 pt `hairline` edge, the card's fill and the soft card shadow, with no arrow and no
/// system popover material; closing it, as a click outside it does, reaches its owner once.
@MainActor
struct CardPopoverTests {
    /// The card's frame draws Slack's card round the content, light and dark: the content at its own size inside the
    /// shadow's margin, the 8 pt clip and fill, the edge and the shadow; no `NSPopover` and no visual effect view.
    @Test func cardPopoverIsSlacksCardWithNoArrow() throws {
        for appearance in [DesignAppearance.light, .dark] {
            // Arrange
            let card = ProfileCardTests.card()
            let ask = AskToJoinPopoverController { _ in }

            // Act
            let popover = CardPopover(content: card)
            let askPopover = CardPopover(content: ask)
            popover.frame.appearance = NSAppearance(named: appearance.isDark ? .darkAqua : .aqua)
            popover.frame.layoutSubtreeIfNeeded()
            let surface = popover.frame.card

            // Assert
            let margin = CardPopoverFrame.margin
            #expect(popover.size == CGSize(width: 340 + 2 * margin, height: card.preferredContentSize.height + 2 * margin))
            #expect(surface.frame == popover.frame.bounds.insetBy(dx: margin, dy: margin))
            #expect(surface.layer?.cornerRadius == 8 && surface.layer?.masksToBounds == true)
            #expect(surface.layer?.backgroundColor?.components == FabricColor.resolved(.cardBackground, in: appearance).color.cgColor.components)
            #expect(popover.frame.layer?.shadowOpacity ?? 0 > 0)
            #expect(surface.subviews.contains { $0 === card.view })
            #expect(askPopover.size.width == 300 + 2 * margin)
            #expect(Self.effectViews(in: popover.frame).isEmpty)
        }
    }

    /// Closing the card, as a click outside it or Escape does, tells its owner once; closing it again tells nothing.
    @Test func closingTellsTheOwnerOnce() {
        // Arrange
        let popover = CardPopover(content: ProfileCardTests.card())
        var closings = 0
        popover.onClose = { closings += 1 }

        // Act
        popover.close()
        popover.close()

        // Assert
        #expect(closings == 1)
        #expect(popover.isClosed)
        #expect(popover.panel == nil)
    }

    /// Ask to Join's Send Request is the dialog's 36 pt button with its words in 15 pt Bold, as the same action in the
    /// Ask to Join sheet, not the 28 pt form button.
    @Test func askToJoinSendsWithTheSheetsButton() throws {
        // Arrange
        let ask = AskToJoinPopoverController { _ in }

        // Act
        ask.view.layoutSubtreeIfNeeded()
        let button = try #require(ask.sendButton)

        // Assert
        #expect(button.frame.height == FormKit.dialogButtonHeight)
        #expect(FormKit.dialogButtonHeight == 36)
        #expect(button.titleFont.pointSize == 15)
    }

    /// The visual effect views under `view`.
    static func effectViews(in view: NSView) -> [NSView] {
        view.subviews.flatMap { sub in ((sub is NSVisualEffectView) ? [sub] : []) + effectViews(in: sub) }
    }
}
