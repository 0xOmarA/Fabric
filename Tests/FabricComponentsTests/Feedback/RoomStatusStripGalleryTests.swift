import AppKit
import FabricComponents
import Testing

/// The composer replacement band with passive status, offered remedies and wrapped invitation notes.
@MainActor
struct RoomStatusStripGalleryTests {
    /// The caption's different fit and action states.
    enum State: CaseIterable, Sendable {
        /// A centered explanation with no action.
        case passive
        /// The invitation can be declined or accepted.
        case invite
        /// All membership decisions are disabled while the join runs.
        case joining
        /// Held history with a ban and only the existing cleanup route.
        case banned
        /// A departed account offered a route back and the list action.
        case departed
        /// A pending request and its one withdrawal action.
        case pendingRequest
        /// The room replacement opens a successor's preview.
        case successor
        /// A refusal takes two lines beside its available remedy.
        case wrapped
        /// Extra invitation notes increase the bar's height.
        case notes

        /// The current wording supplied by the room.
        var text: String {
            switch self {
            case .passive: "You left this conversation."
            case .invite: "You were invited."
            case .joining: "Joining…"
            case .banned: "You were banned from this conversation"
            case .departed: "You left this conversation."
            case .pendingRequest: "Request sent"
            case .successor: "This conversation continues in a new room"
            case .wrapped: "This conversation requires an invitation. Ask a member to send a new invitation before joining."
            case .notes:
                "A member invited you.\nThis person has a similar name.\nCheck their account before accepting.\nYou share no conversations with them."
            }
        }

        /// A wrapped case supplies a smaller column.
        var width: CGFloat { self == .wrapped || self == .notes ? 330 : 700 }
    }

    /// The strip centers passive copy and reserves stable space for controls and invitation notes.
    @Test(arguments: State.allCases, ComponentGalleryAppearance.allCases)
    func standingKeepsItsCopyAndAvailableControls(_ state: State, _ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let font = NSFont.systemFont(ofSize: 14)
        let strip = RoomStatusStrip(font: font, ink: .labelColor)
        let decline = NSButton(title: "Decline", target: nil, action: nil)
        let accept = NSButton(title: "Accept", target: nil, action: nil)
        let block = NSButton(title: "Block…", target: nil, action: nil)
        let forget = NSButton(title: "Forget Conversation…", target: nil, action: nil)
        let rejoin = NSButton(title: "Rejoin", target: nil, action: nil)
        let cancel = NSButton(title: "Cancel Request", target: nil, action: nil)
        let successor = NSButton(title: "Go to New Room", target: nil, action: nil)
        let all = [decline, block, accept, forget, rejoin, cancel, successor]
        strip.installControls(all.map { button in .init(button) { CGSize(width: button.fittingSize.width + 18, height: 28) } })
        let offered: [NSButton] = switch state {
        case .passive: []
        case .wrapped: [decline]
        case .invite, .notes: [decline, accept]
        case .joining: [decline, block, accept]
        case .banned: [forget]
        case .departed: [forget, rejoin]
        case .pendingRequest: [cancel]
        case .successor: [successor]
        }
        let styled = state == .notes ? NSAttributedString(string: state.text, attributes: [.font: font]) : nil
        let mark = state == .pendingRequest ? NSImage(systemSymbolName: "clock", accessibilityDescription: nil) : nil

        // Act
        strip.showCaption(state.text, styled: styled, expands: state == .notes, actions: offered, glyph: mark, actionsEnabled: state != .joining)
        let height = strip.barHeight(forWidth: state.width)
        let area = CGSize(width: state.width, height: height)
        let pixels = try #require(ComponentGallery.bitmap(size: area, appearance: appearance) { Self.backed(strip, appearance: $0) })
        try FrameGalleryPicture.write(pixels, named: "standing-\(state)-\(appearance)")

        // Assert
        // A caption whose column beside its buttons would be under 260 pt takes the bar's width, its buttons on a row
        // under it (V2N-15, V1N-9).
        let stacked = state == .wrapped || state == .notes
        #expect(pixels.pixelsWide == Int(state.width * 2))
        #expect(strip.caption.frame.minX == (state == .pendingRequest ? 36 : 12))
        #expect(stacked ? strip.caption.frame.minY == 12 && strip.caption.frame.width == state.width - 24 : strip.caption.frame.midY == height / 2)
        #expect(strip.statusMark.isHidden == (state != .pendingRequest))
        if state == .pendingRequest {
            #expect(strip.statusMark.frame == CGRect(x: 12, y: 14, width: 16, height: 16))
        }
        #expect(strip.caption.cell?.accessibilityRole() == .staticText)
        #expect(strip.accessibilityRole() == .group && strip.accessibilityLabel() == state.text)
        #expect(strip.caption.alignment == (offered.isEmpty ? .center : .natural))
        #expect(all.filter { !$0.isHidden } == offered)
        #expect(offered.allSatisfy { $0.isEnabled == (state != .joining) })
        if let first = offered.first, let last = offered.last {
            if stacked {
                #expect(first.frame.minY >= strip.caption.frame.maxY + 8 && last.frame.midY == height - 12 - 14)
            } else {
                #expect(first.frame.minX == strip.caption.frame.maxX + 8 && last.frame.midY == height / 2)
            }
            #expect(last.frame.maxX == state.width - 12)
            if offered.count == 2 {
                #expect(first.frame.maxX + 8 == last.frame.minX)
            }
        }
        switch state {
        case .passive, .invite, .joining, .banned, .departed, .pendingRequest, .successor:
            #expect(height == 44)
        case .wrapped:
            #expect(height == max(64, (strip.caption.frame.height + 8 + 28 + 24).rounded(.up)) && strip.caption.frame.height <= 40)
            #expect(GalleryInk.bands(of: strip.caption) == 2)
        case .notes:
            #expect(height > 64 && strip.caption.frame.height == height - 24 - 8 - 28)
            #expect(strip.caption.attributedStringValue.string == state.text && strip.caption.maximumNumberOfLines == 0)
        }
    }

    /// The narrow invite keeps its whole sender sentence across the bar with the same three 28 pt actions on a row under
    /// it, trailing (V1N-9: squeezed into 128 pt beside the buttons, the sentence wrapped over lines and broke the address).
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func invitationShowsItsThirdLineAtTheMinimumWidth(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let font = NSFont.systemFont(ofSize: 14)
        let copy = "Jordan Taylor (@jpt:example.org) invited you"
        let text = NSAttributedString(string: copy, attributes: [.font: font, .foregroundColor: NSColor.labelColor])
        let strip = RoomStatusStrip(font: font, ink: .labelColor)
        let buttons = ["Decline", "Block…", "Join"].map { NSButton(title: $0, target: nil, action: nil) }
        strip.installControls(buttons.map { .init($0) { CGSize(width: 80, height: 28) } })
        strip.showCaption(copy, styled: text, expands: false, actions: buttons)

        // Act
        let wide = strip.barHeight(forWidth: 700)
        let narrow = strip.barHeight(forWidth: 416)
        let image = try #require(ComponentGallery.bitmap(
            size: CGSize(width: 416, height: narrow), appearance: appearance
        ) { Self.backed(strip, appearance: $0) })
        try FrameGalleryPicture.write(image, named: "standing-invitation-narrow-\(appearance)")
        let frame = strip.caption.frame

        // Assert
        #expect(wide == 44)
        #expect(image.pixelsHigh == Int(narrow * 2) && frame.minX == 12 && frame.minY == 12 && frame.width == 416 - 24, "\(frame)")
        #expect(strip.caption.attributedStringValue.string == copy && strip.caption.maximumNumberOfLines == 0)
        #expect(strip.accessibilityLabel() == copy)
        #expect(buttons.map(\.frame.minX) == [148, 236, 324])
        #expect(buttons.allSatisfy { $0.frame.height == 28 && $0.frame.midY == narrow - 12 - 14 && $0.frame.minY >= frame.maxY + 8 }, "\(narrow) \(frame)")
    }

    /// A real invitation keeps the name emphasized and the warning and first-contact notes readable.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func invitationCaptionKeepsItsNameAndNotes(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let name = "Rowan Example"
        let identifier = "@rowan:example.org"
        let title = "\(name) (\(identifier)) invited you"
        let warning = "Check this user's account before accepting."
        let firstContact = "You share no conversations with them."
        let regular = NSFont.systemFont(ofSize: RoomStatusStrip.captionFontSize)
        let emphasized = NSFont.systemFont(ofSize: RoomStatusStrip.captionFontSize, weight: .semibold)
        let note = NSFont.systemFont(ofSize: RoomStatusStrip.invitationNoteFontSize)
        let mark = try #require(NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: RoomStatusStrip.invitationWarningSize, weight: .regular)
                .applying(NSImage.SymbolConfiguration(paletteColors: [.systemOrange]))))
        let strip = RoomStatusStrip(font: regular, ink: .labelColor)

        // Act
        let rendered = RoomStatusStrip.invitationCaption(
            title, name: name, identifier: identifier, warning: warning, firstContact: firstContact,
            fonts: (regular, emphasized, note), inks: (.labelColor, .secondaryLabelColor), warningGlyph: mark)
        strip.showCaption([title, warning, firstContact].joined(separator: "\n"), styled: rendered, expands: true, actions: [])
        let height = strip.barHeight(forWidth: 330)
        let picture = try #require(ComponentGallery.bitmap(size: CGSize(width: 330, height: height), appearance: appearance) {
            Self.backed(strip, appearance: $0)
        })
        try FrameGalleryPicture.write(picture, named: "standing-invitation-notes-\(appearance)")
        let attributed = try AttributedString(strip.caption.attributedStringValue, including: \.appKit)
        let nameFont = Self.run(containing: name, in: attributed)?.appKit.font
        let warningFont = Self.run(containing: warning, in: attributed)?.appKit.font
        let firstContactInk = Self.run(containing: firstContact, in: attributed)?.appKit.foregroundColor
        let idInk = Self.run(containing: identifier, in: attributed)?.appKit.foregroundColor
        let attachment = attributed.runs.compactMap { $0.appKit.attachment }.first
        let visibleLines = try Self.textBands(in: picture)

        // Assert
        #expect(nameFont == emphasized && nameFont?.pointSize == 14)
        #expect(warningFont == note && warningFont?.pointSize == 13)
        #expect(idInk == .secondaryLabelColor && firstContactInk == .secondaryLabelColor)
        #expect(attachment?.image == mark && String(attributed.characters).hasPrefix(title + "\n\u{FFFC} "))
        #expect(visibleLines == 4)
        #expect(strip.caption.frame.height == height - 24 && height >= 64)
    }

    /// Finds the style run that contains the fixture's fragment.
    private static func run(containing text: String, in attributed: AttributedString) -> AttributedString.Runs.Run? {
        attributed.runs.first { String(attributed[$0.range].characters).contains(text) }
    }

    /// Counts the separated bands of visible glyphs against the strip's solid gallery backing.
    private static func textBands(in picture: NSBitmapImageRep) throws -> Int {
        let background = try #require(picture.colorAt(x: 4, y: 4)?.usingColorSpace(.sRGB))
        let hasInk = (0..<picture.pixelsHigh).map { y in
            stride(from: 22, to: picture.pixelsWide - 22, by: 3).contains { x in
                guard let pixel = picture.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                return abs(pixel.redComponent - background.redComponent) > 0.30
            }
        }
        return zip([false] + hasInk, hasInk).reduce(0) { $0 + (!$1.0 && $1.1 ? 1 : 0) }
    }

    /// The refusal remains readable above the exact actions that can recover this invitation.
    @Test(arguments: ComponentGalleryAppearance.allCases, [false, true])
    func anInvitationRefusalKeepsItsChoicesBelowTheReason(_ appearance: ComponentGalleryAppearance, _ blocked: Bool) throws {
        // Arrange
        let font = NSFont.systemFont(ofSize: RoomStatusStrip.captionFontSize)
        let strip = Self.backed(RoomStatusStrip(font: font, ink: .labelColor), appearance: appearance)
        let decline = NSButton(title: "Decline Without Blocking", target: nil, action: nil)
        let retry = NSButton(title: blocked ? "Retry Decline" : "Try Again", target: nil, action: nil)
        strip.installControls([.init(decline) { CGSize(width: 166, height: 28) }, .init(retry) { CGSize(width: 98, height: 28) }])
        let reason = blocked
            ? "Blocked @river:example.org. You can’t decline this invitation. example.org isn’t responding."
            : "Couldn’t block @river:example.org. The invitation is still open. example.org refused the change."
        let glyph = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)

        // Act
        strip.showCaption(reason, styled: nil, expands: false, actions: blocked ? [retry] : [decline, retry], glyph: glyph, refusal: true)
        let width: CGFloat = 320
        let size = CGSize(width: width, height: strip.barHeight(forWidth: width))
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in strip })
        try FrameGalleryPicture.write(bitmap, named: "invitation-refusal-\(blocked)-\(appearance)")
        let labelSize = try #require(strip.caption.cell?.cellSize(forBounds: CGRect(x: 0, y: 0, width: strip.caption.frame.width, height: 1000)))

        // Assert
        #expect(strip.caption.stringValue == reason && strip.caption.maximumNumberOfLines == 0)
        #expect(strip.caption.frame.height >= labelSize.height && retry.frame.minY >= strip.caption.frame.maxY + 8)
        #expect(strip.statusMark.frame.width == 13 && strip.statusMark.frame.maxX < strip.caption.frame.minX)
        #expect(retry.frame.maxX == width - 12 && size.height - retry.frame.maxY == 12)
        #expect(decline.isHidden == blocked)
        if !blocked {
            #expect(decline.frame.maxX + 8 == retry.frame.minX && decline.frame.minX >= 12)
        }
    }

    /// The strip draws over the card background in the conversation.
    private static func backed(_ strip: RoomStatusStrip, appearance: ComponentGalleryAppearance) -> RoomStatusStrip {
        NSAppearance(named: appearance.appearance)?.performAsCurrentDrawingAppearance {
            strip.wantsLayer = true
            strip.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        }
        return strip
    }
}
