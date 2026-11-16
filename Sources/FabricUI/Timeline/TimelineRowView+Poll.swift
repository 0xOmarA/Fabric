package import AppKit
internal import FabricPresentation

/// A poll's answers as controls over their rows (DESIGN C44): a button per answer while voting is offered, a disabled
/// one while the room's rules are not known, none to press where voting is denied. A vote is something other people
/// see, so a button votes only on its own click: never on hover or selection, and never on the click that only brings
/// Fabric forward from another app (`acceptsFirstMouse` answers false). The buttons are not elements of their own:
/// VoiceOver reads the poll as the row's one element and votes through the row's actions (`pollVoteActions`).
extension TimelineRowView {
    /// Shows a button over each of `controls`' rows, making more as needed.
    func layoutPollOptions(_ controls: [PollOptionControl]) {
        while pollButtons.count < controls.count {
            let button = PollOptionButton(frame: .zero)
            button.target = self
            button.action = #selector(choosePollOption(_:))
            addSubview(button)
            pollButtons.append(button)
        }
        for (index, button) in pollButtons.enumerated() {
            guard index < controls.count, controls[index].state != .display else {
                button.isHidden = true
                button.answer = nil
                continue
            }
            let control = controls[index]
            button.answer = control.answer
            button.frame = control.frame
            button.isEnabled = control.state == .pressable
            button.toolTip = control.label
            button.isHidden = false
        }
    }

    /// The answer buttons that show, in answer order (tests press them).
    package var pollOptionButtons: [PollOptionButton] {
        pollButtons.filter { !$0.isHidden }
    }

    /// An answer was clicked: the vote as it then stands goes to the handler; an answer past the poll's limit changes
    /// nothing.
    @objc private func choosePollOption(_ sender: PollOptionButton) {
        guard let answer = sender.answer, case .poll(let poll)? = configuration?.item.content,
            let selections = poll.selections(afterChoosing: answer)
        else {
            return
        }
        interact(.vote(selections), anchor: sender)
    }

    /// The row's vote actions for VoiceOver: one per answer while voting is offered (Vote for, Remove Vote for).
    var pollVoteActions: [NSAccessibilityCustomAction] {
        guard let configuration, case .poll(let poll) = configuration.item.content else {
            return []
        }
        let card = PollCard(item: poll, voting: PollCard.voting(of: poll, context: configuration.context))
        return card.voteActions.map { vote in
            NSAccessibilityCustomAction(name: vote.title) { [weak self] in
                self?.interact(.vote(vote.selections), anchor: nil)
                return true
            }
        }
    }
}

/// One poll answer's button: borderless and transparent over the row the card draws, which shows the answer.
package final class PollOptionButton: NSButton {
    /// The answer it votes for.
    package var answer: String?

    /// A titleless, borderless button that is not an element of its own: the row's vote actions stand in for it.
    override package init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        isTransparent = true
        title = ""
        setButtonType(.momentaryChange)
        hideFromVoiceOver(because: .rowAction)
        isHidden = true
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// A vote is seen by other people: the click that only brings Fabric forward from another app never casts one
    /// (`FirstClick.swift`).
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        false
    }
}
