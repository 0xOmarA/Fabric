import AppKit
@testable import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Testing

/// The Delete Message question over the production window, as VoiceOver meets it (asked through the app's sheet
/// prompts, which the scene otherwise records instead of showing): the dialog reads its question and
/// the message it is about (its sender, time and words) before its buttons, and while it is open the window's content
/// lists only the dialog, so VoiceOver cannot move into the conversation behind it and press something there. Once it
/// closes, the conversation is listed again.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct DeleteMessageVoiceOverTests {
    /// A message's Delete question, showing the message's preview as the window reads it; VoiceOver reaches only the modal's parts while it shows: ✕, the
    /// question, the message, Cancel and Delete, the texts framed where the card draws them. Cancel gives the content
    /// its children back.
    @Test func theQuestionAndTheMessageAreReadAndVoiceOverStaysInside() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showRoomWithRows(open.rooms[0])
        let window = try #require(open.window.window)
        let content = try #require(window.contentView as? FieldView)
        let events = open.window.timeline.displayed.compactMap { item -> EventId? in
            guard case .item(.event(let event)) = item.id, open.window.timeline.messagePreview(of: event) != nil else {
                return nil
            }
            return event
        }
        let event = try #require(events.first)
        let preview = try #require(open.window.timeline.messagePreview(of: event))
        let before = Self.elements(under: content)

        // Act
        SheetPrompts(sheets: QueuedSheets(), windows: .unrequested).confirmDelete(open.window.deletePreview(of: event), on: window) { _ in }
        let modal = try #require(DeleteMessageModal.showing(in: window))
        window.layoutIfNeeded()
        let card = modal.card
        let during = Self.elements(under: content)
        let texts = (card.accessibilityChildren() ?? []).compactMap { $0 as? any NSAccessibilityProtocol }
            .filter { $0.accessibilityRole() == .staticText }
        let frames = texts.map { window.convertFromScreen($0.accessibilityFrame()) }
        let cardFrame = card.convert(card.bounds, to: nil)
        card.cancelButton.performClick(nil)
        let after = Self.elements(under: content)
        await open.close()

        // Assert
        let read = during.map { Self.reading($0) }
        #expect(during.allSatisfy { Self.isInside($0, card) }, "VoiceOver reaches past the dialog: \(read)")
        #expect(
            read == [
                "dialog \(L10n.deleteModalTitle())", "button \(L10n.deleteModalClose())", "text \(L10n.deleteModalSentence())",
                "text " + AccessibilityAudit.normalised("\(preview.sender), \(preview.dated), \(preview.text)"), "button \(L10n.deleteModalCancel())",
                "button \(L10n.deleteModalConfirm())",
            ], "\(read)")
        #expect(!preview.sender.isEmpty && !preview.text.isEmpty)
        #expect(frames.count == 2 && frames.allSatisfy { !$0.isEmpty && cardFrame.contains($0) }, "\(frames) in \(cardFrame)")
        #expect(!modal.isShown)
        #expect(after.count == before.count && after.count > 10, "\(before.count) before, \(after.count) after")
    }

    /// What VoiceOver reads of `element`: its role and its name or value.
    static func reading(_ element: any NSAccessibilityProtocol) -> String {
        let role: String = switch element.accessibilityRole() {
        case .button: "button"
        case .staticText: "text"
        case .group where element.accessibilitySubrole() == .dialog: "dialog"
        default: element.accessibilityRole()?.rawValue ?? "nothing"
        }
        let name = element.accessibilityLabel().flatMap { $0.isEmpty ? nil : $0 } ?? (element.accessibilityValue() as? String) ?? ""
        return "\(role) \(AccessibilityAudit.normalised(name))"
    }

    /// Whether `element` is the card or inside it.
    static func isInside(_ element: any NSAccessibilityProtocol, _ card: NSView) -> Bool {
        if let view = element as? NSView {
            return view === card || view.isDescendant(of: card)
        }
        return (element.accessibilityParent() as? NSView).map { $0 === card || $0.isDescendant(of: card) } ?? false
    }

    /// Every element VoiceOver reaches under `root`, in tree order, through the children each lists.
    static func elements(under root: NSView) -> [any NSAccessibilityProtocol] {
        var found: [any NSAccessibilityProtocol] = []
        var pending: [Any] = root.accessibilityChildren() ?? []
        while !pending.isEmpty {
            let object = pending.removeFirst()
            guard let node = object as? any NSAccessibilityProtocol else {
                continue
            }
            if let view = object as? NSView, view.isHiddenOrHasHiddenAncestor {
                continue
            }
            if node.isAccessibilityElement() {
                found.append(node)
            }
            pending.insert(contentsOf: node.accessibilityChildren() ?? [], at: 0)
        }
        return found
    }
}
