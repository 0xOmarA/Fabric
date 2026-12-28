package import AppKit
package import FabricComponents
internal import FabricPresentation
internal import FabricStrings

/// A poll's controls inside the message (DESIGN C44): a button per answer while voting is offered (a disabled one while
/// the room's rules are not known, none where voting is denied or the poll has ended), then End Poll… where the card
/// offers it. A vote is something other people see, so an answer votes only when pressed: by a click, or by Space or
/// Return while it has the keyboard focus; never on hover, on selection, on moving the focus onto it, or on the click that
/// only brings Fabric forward from another app.
///
/// Keyboard (the lead's decision of 2026-11-16, Slack's message buttons): with the message chosen by the arrow keys,
/// Tab enters its controls in reading order (each answer, then End Poll…) and Shift-Tab enters at the last; Tab and
/// Shift-Tab move among them, past either end back to the message, and Escape returns to the message. The controls take
/// the focus only so: a click presses one and leaves the focus where it was, so a Space typed afterwards for the message
/// box never presses it again. To assistive tools a one-choice poll's answers are radio buttons and a several-choice
/// poll's checkboxes, each saying its text, whether it is the person's choice and, only while the card shows results,
/// its votes and share.
extension TimelineRowView {
    /// Shows a button over each of `controls`' rows, making more as needed.
    func layoutPollOptions(_ controls: [PollOptionControl]) {
        while pollButtons.count < controls.count {
            let button = PollOptionButton(frame: .zero)
            button.faceInk = FabricColor.color(.bodyText)
            button.windowResolver = FormKit.window(of:)
            button.target = self
            button.action = #selector(choosePollOption(_:))
            button.onKey = { [weak self] control, key in self?.pollControl(control, pressed: key) ?? false }
            // Below the voters' faces, so a click on a face never reaches the answer's button and votes.
            if let face = pollFaceViews.first {
                addSubview(button, positioned: .below, relativeTo: face)
            } else {
                addSubview(button)
            }
            pollButtons.append(button)
        }
        for (index, button) in pollButtons.enumerated() {
            guard index < controls.count, controls[index].state != .display else {
                button.leave(returnFocus: returnFocusToMessage)
                button.answer = nil
                continue
            }
            button.show(controls[index])
        }
    }

    /// Shows a 16 pt face at each of `faces`, making more as needed, each with its picture among `photos` once decoded,
    /// else the default avatar (C28). The faces lie above the answers' buttons, so a click on one never votes.
    func layoutPollFaces(_ faces: [PollFace], photos: [PersonPhoto: CGImage]) {
        while pollFaceViews.count < faces.count {
            let view = AvatarView(side: PollCard.faceSide, surface: .card)
            // Below the targets over the faces, which take their clicks.
            if let target = pollFaceTargets.first {
                addSubview(view, positioned: .below, relativeTo: target)
            } else {
                addSubview(view)
            }
            pollFaceViews.append(view)
        }
        for (index, view) in pollFaceViews.enumerated() {
            guard index < faces.count else {
                if view.content != .personNotKnown {
                    view.show(.personNotKnown)
                }
                view.isHidden = true
                continue
            }
            view.show(TimelinePeoplePhotos.content(of: faces[index].photo, user: faces[index].user, in: photos))
            view.frame = faces[index].frame
            view.isHidden = false
        }
    }

    /// Places a target over each answer's tally, its voters' faces and its count, which opens Poll Details and never votes
    /// (B-104).
    func layoutPollFaceTargets(_ groups: [NSRect]) {
        while pollFaceTargets.count < groups.count {
            let target = PollFacesTarget(frame: .zero)
            target.hideFromVoiceOver()
            target.target = self
            target.action = #selector(pollFacesPressed(_:))
            addSubview(target)
            pollFaceTargets.append(target)
        }
        for (index, target) in pollFaceTargets.enumerated() {
            guard index < groups.count else {
                target.isHidden = true
                continue
            }
            target.frame = groups[index]
            target.isHidden = false
        }
    }

    /// Where Poll Details springs from when its menu item opens it: the answers.
    package var pollDetailsAnchor: NSView? {
        pollOptionButtons.first
    }

    /// The targets over the voters' faces that show (tests press them).
    package var shownPollFaceTargets: [PollFacesTarget] {
        pollFaceTargets.filter { !$0.isHidden }
    }

    /// A click on an answer's voters: Poll Details opens from them.
    @objc private func pollFacesPressed(_ sender: PollFacesTarget) {
        interact(.pollDetails, anchor: sender)
    }

    /// The voters' faces that show, in drawing order (tests read them).
    package var shownPollFaces: [AvatarView] {
        pollFaceViews.filter { !$0.isHidden }
    }

    /// Shows End Poll… at `frame`, or hides it.
    func layoutPollEnd(_ frame: NSRect?) {
        guard let frame else {
            pollEndButton?.leave(returnFocus: returnFocusToMessage)
            return
        }
        let button = pollEndButton ?? PollEndButton(
            title: L10n.actionEndPoll(), hint: L10n.timelineEndPollHelp(), font: RowLineStyle.failure.font, ink: FabricColor.color(.link))
        if pollEndButton == nil {
            button.windowResolver = FormKit.window(of:)
            button.target = self
            button.action = #selector(endPollPressed(_:))
            button.onKey = { [weak self] control, key in self?.pollControl(control, pressed: key) ?? false }
            pollEndButton = button
        }
        button.frame = frame
        button.isHidden = false
    }

    /// The answer buttons that show, in answer order (tests press them).
    package var pollOptionButtons: [PollOptionButton] {
        pollButtons.filter { !$0.isHidden }
    }

    /// End Poll…, while the card offers it (tests press it).
    package var pollEndControl: PollEndButton? {
        pollEndButton.flatMap { $0.isHidden ? nil : $0 }
    }

    /// The poll's controls the keyboard moves through, in reading order: each answer that takes a press, then End Poll…
    /// while the card offers it.
    package var pollControls: [PollKeyButton] {
        let answers: [PollKeyButton] = pollButtons.filter { !$0.isHidden && $0.isEnabled }
        return answers + (pollEndControl.map { [$0] } ?? [])
    }

    /// Tab (or Shift-Tab, `last`) from the message chosen by the arrow keys: the first (or last) of its poll's controls
    /// takes the keyboard focus; false when the row has none, and the key goes on as usual.
    package func enterPollControls(last: Bool) -> Bool {
        let controls = pollControls
        guard let target = last ? controls.last : controls.first else {
            return false
        }
        return target.takeKeyboardFocus()
    }

    /// A key on one of the poll's controls: Tab and Shift-Tab move to the next or previous control, past either end back
    /// to the message; Escape returns to the message. Answers whether it took the key.
    func pollControl(_ control: PollKeyButton, pressed key: PollControlKey) -> Bool {
        let controls = pollControls
        guard let index = controls.firstIndex(where: { $0 === control }) else {
            return false
        }
        switch key {
        case .escape:
            returnFocusToMessage()
        case .next where index + 1 < controls.count:
            _ = controls[index + 1].takeKeyboardFocus()
        case .previous where index > 0:
            _ = controls[index - 1].takeKeyboardFocus()
        case .next, .previous:
            returnFocusToMessage()
        }
        return true
    }

    /// The keyboard focus goes back to the transcript, where the message stays chosen.
    func returnFocusToMessage() {
        if let table = enclosingScrollView?.documentView as? TimelineTableView {
            FormKit.window(of: self)?.makeFirstResponder(table)
        }
    }

    /// The visible tally may predate a previous key or click. Send the pressed answer to the account.
    @objc private func choosePollOption(_ sender: PollOptionButton) {
        guard let answer = sender.answer, sender.isEnabled, case .poll? = configuration?.item.content else { return }
        interact(.vote(answer), anchor: sender)
    }

    /// End Poll… was pressed: the handler asks "End this poll?" first, as the message menu's item does.
    @objc private func endPollPressed(_ sender: PollEndButton) {
        perform(.endPoll)
    }

    /// The row's vote actions for VoiceOver: one per answer while voting is offered (Vote for, Remove Vote for).
    var pollVoteActions: [NSAccessibilityCustomAction] {
        guard let configuration, case .poll(let poll) = configuration.item.content else {
            return []
        }
        let card = PollCard(item: poll, voting: PollCard.voting(of: poll, context: configuration.context), locale: configuration.context.locale)
        let row = configuration.item.id
        return card.voteActions.map { vote in
            NSAccessibilityCustomAction(name: vote.title) { [weak self] in
                guard let self, self.configuration?.item.id == row else { return false }
                self.interact(.vote(vote.answer, selected: vote.selected), anchor: nil)
                return true
            }
        }
    }
}
