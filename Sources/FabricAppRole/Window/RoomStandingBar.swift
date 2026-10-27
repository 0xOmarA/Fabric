package import AppKit
package import FabricPresentation
internal import FabricUI

/// The bar that takes the composer's place when the account cannot send in the shown room (DESIGN C14, ES 1.4.7): an
/// invite with Accept and Decline, an Accept the server refused (its sentence, the invite kept with Decline), or the
/// line of a room the account left. Wave 14 gives it its final look (W14.7); this is its behaviour: the sentence the
/// typed reason words, and buttons that act.
///
/// ```swift
/// let bar = RoomStandingBar(actions: RoomStandingActions(accept: { ... }, decline: { ... }))
/// bar.show(RoomStandingBar.content(of: .invited(.open)))
/// ```
package final class RoomStandingBar: NSView {
    /// The line.
    package let line = NSTextField(wrappingLabelWithString: "")
    /// Accept (join the room the invite names).
    package let acceptButton = NSButton(title: AppCopy.acceptInvite, target: nil, action: nil)
    /// Decline (reject the invite, which also settles a refused Accept).
    package let declineButton = NSButton(title: AppCopy.declineInvite, target: nil, action: nil)
    /// What the buttons do.
    private let actions: RoomStandingActions
    /// What the bar shows.
    package private(set) var shown = StandingBarContent(line: "", buttons: [])

    /// A bar whose buttons do `actions`.
    package init(actions: RoomStandingActions) {
        self.actions = actions
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: RoomPaneController.composerHeight))
        line.alignment = .center
        line.textColor = FabricColor.color(.secondaryLabel)
        line.setAccessibilityRole(.staticText)
        acceptButton.target = self
        acceptButton.action = #selector(accept(_:))
        acceptButton.setAccessibilityLabel(AppCopy.acceptInvite)
        declineButton.target = self
        declineButton.action = #selector(decline(_:))
        declineButton.setAccessibilityLabel(AppCopy.declineInvite)
        addSubview(line)
        addSubview(acceptButton)
        addSubview(declineButton)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// What the pane shows below the timeline for `standing`: the composer while joined, not read yet, or for a
    /// standing the bar has nothing to say about; the bar otherwise.
    package static func content(of standing: RoomStanding) -> PaneStanding {
        switch standing {
        case .notRead, .joined, .other:
            .composer
        case .invited(.open):
            .bar(StandingBarContent(line: AppCopy.invitedLine, buttons: [.accept, .decline]))
        case .invited(.acceptRefused(let refusal)):
            .bar(StandingBarContent(line: GuestCopy.joinRefusal(refusal), buttons: [.decline]))
        case .left(let departure):
            .bar(StandingBarContent(line: GuestCopy.departureLine(departure), buttons: []))
        }
    }

    /// Shows `content`.
    package func show(_ content: StandingBarContent) {
        shown = content
        line.stringValue = content.line
        line.setAccessibilityLabel(content.line)
        setAccessibilityLabel(content.line)
        acceptButton.isHidden = !content.buttons.contains(.accept)
        declineButton.isHidden = !content.buttons.contains(.decline)
        needsLayout = true
    }

    /// The line on top, the buttons centred below it.
    package override func layout() {
        super.layout()
        let buttons = [acceptButton, declineButton].filter { !$0.isHidden }
        let lineHeight: CGFloat = buttons.isEmpty ? bounds.height : 24
        line.frame = NSRect(x: 12, y: bounds.height - lineHeight, width: max(bounds.width - 24, 0), height: lineHeight)
        let widths = buttons.map { max($0.fittingSize.width, 80) }
        var x = (bounds.width - widths.reduce(0, +) - CGFloat(max(buttons.count - 1, 0)) * 8) / 2
        for (button, width) in zip(buttons, widths) {
            button.frame = NSRect(x: x, y: 6, width: width, height: 28)
            x += width + 8
        }
    }

    /// Accept.
    @objc package func accept(_ sender: Any?) {
        actions.accept()
    }

    /// Decline.
    @objc package func decline(_ sender: Any?) {
        actions.decline()
    }
}

/// What the pane shows below the timeline.
package enum PaneStanding: Equatable {
    /// The composer.
    case composer
    /// The standing bar with this content.
    case bar(StandingBarContent)
}

/// What the standing bar shows.
package struct StandingBarContent: Equatable {
    /// The sentence.
    package let line: String
    /// The buttons beside it.
    package let buttons: Set<StandingBarButton>

    /// Content from its parts.
    package init(line: String, buttons: Set<StandingBarButton>) {
        self.line = line
        self.buttons = buttons
    }
}

/// A button of the standing bar.
package enum StandingBarButton: Hashable {
    /// Accept the invite.
    case accept
    /// Decline the invite.
    case decline
}

/// What the standing bar's buttons do.
package struct RoomStandingActions {
    /// Accepts the invite.
    package let accept: () -> Void
    /// Declines the invite.
    package let decline: () -> Void

    /// Actions from their closures.
    package init(accept: @escaping () -> Void, decline: @escaping () -> Void) {
        self.accept = accept
        self.decline = decline
    }
}
