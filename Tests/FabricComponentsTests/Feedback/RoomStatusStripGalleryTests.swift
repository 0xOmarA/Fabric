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
        strip.showCaption(state.text, styled: styled, expands: state == .notes, actions: offered, pendingGlyph: mark, actionsEnabled: state != .joining)
        let height = strip.barHeight(forWidth: state.width)
        let area = CGSize(width: state.width, height: height)
        let pixels = try #require(ComponentGallery.bitmap(size: area, appearance: appearance) { _ in strip })

        // Assert
        #expect(pixels.pixelsWide == Int(state.width * 2))
        #expect(strip.caption.frame.minX == (state == .pendingRequest ? 36 : 12) && strip.caption.frame.midY == height / 2)
        #expect(strip.pendingMark.isHidden == (state != .pendingRequest))
        if state == .pendingRequest {
            #expect(strip.pendingMark.frame == CGRect(x: 12, y: 14, width: 16, height: 16))
        }
        #expect(strip.caption.cell?.accessibilityRole() == .staticText)
        #expect(strip.accessibilityRole() == .group && strip.accessibilityLabel() == state.text)
        #expect(strip.caption.alignment == (offered.isEmpty ? .center : .natural))
        #expect(all.filter { !$0.isHidden } == offered)
        #expect(offered.allSatisfy { $0.isEnabled == (state != .joining) })
        if let first = offered.first, let last = offered.last {
            #expect(first.frame.minX == strip.caption.frame.maxX + 8)
            #expect(last.frame.maxX == state.width - 12 && last.frame.midY == height / 2)
            if offered.count == 2 {
                #expect(first.frame.maxX + 8 == last.frame.minX)
            }
        }
        switch state {
        case .passive, .invite, .joining, .banned, .departed, .pendingRequest, .successor:
            #expect(height == 44)
        case .wrapped:
            #expect(height == 64 && strip.caption.frame.height <= 40)
        case .notes:
            #expect(height > 64 && strip.caption.frame.height == height - 24)
            #expect(strip.caption.attributedStringValue.string == state.text && strip.caption.maximumNumberOfLines == 0)
        }
    }

    /// The narrow invite keeps its whole sender sentence beside the same three 28 pt actions.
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
        ) { _ in strip })
        let frame = strip.caption.frame

        // Assert
        #expect(wide == 44 && narrow == 78)
        #expect(image.pixelsHigh == 156 && frame == CGRect(x: 12, y: 12, width: 128, height: 54))
        #expect(strip.caption.attributedStringValue.string == copy && strip.caption.maximumNumberOfLines == 0)
        #expect(strip.accessibilityLabel() == copy)
        #expect(buttons.map(\.frame.minX) == [148, 236, 324])
        #expect(buttons.allSatisfy { $0.frame.height == 28 && $0.frame.midY == 39 })
    }
}
