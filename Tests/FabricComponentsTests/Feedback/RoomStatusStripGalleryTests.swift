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
        /// Accept is disabled while the request runs.
        case joining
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
        let size = CGSize(width: 84, height: 28)
        strip.installControls([.init(decline) { size }, .init(accept) { size }])
        let offered: [NSButton] = switch state {
        case .passive: []
        case .wrapped: [decline]
        case .invite, .joining, .notes: [decline, accept]
        }
        let styled = state == .notes ? NSAttributedString(string: state.text, attributes: [.font: font]) : nil
        accept.isEnabled = state != .joining

        // Act
        strip.showCaption(state.text, styled: styled, expands: state == .notes, actions: offered)
        let height = strip.barHeight(forWidth: state.width)
        let area = CGSize(width: state.width, height: height)
        let pixels = try #require(ComponentGallery.bitmap(size: area, appearance: appearance) { _ in strip })

        // Assert
        #expect(pixels.pixelsWide == Int(state.width * 2))
        #expect(strip.caption.frame.minX == 12 && strip.caption.frame.midY == height / 2)
        #expect(strip.caption.cell?.accessibilityRole() == .staticText)
        #expect(strip.accessibilityRole() == .group && strip.accessibilityLabel() == state.text)
        #expect(strip.caption.alignment == (offered.isEmpty ? .center : .natural))
        #expect(accept.isEnabled == (state != .joining))
        #expect(decline.isHidden == !offered.contains(decline) && accept.isHidden == !offered.contains(accept))
        if let first = offered.first, let last = offered.last {
            #expect(first.frame.minX == strip.caption.frame.maxX + 8)
            #expect(last.frame.maxX == state.width - 12 && last.frame.midY == height / 2)
            if offered.count == 2 {
                #expect(first.frame.maxX + 8 == last.frame.minX)
            }
        }
        switch state {
        case .passive, .invite, .joining:
            #expect(height == 44)
        case .wrapped:
            #expect(height == 64 && strip.caption.frame.height <= 40)
        case .notes:
            #expect(height > 64 && strip.caption.frame.height == height - 24)
            #expect(strip.caption.attributedStringValue.string == state.text && strip.caption.maximumNumberOfLines == 0)
        }
    }
}
