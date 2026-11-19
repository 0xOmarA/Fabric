package import AppKit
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
                button.leave(returningFocusTo: self)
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

    /// Places a target over each answer's faces, which opens Poll Details: the faces of one answer are those whose frames
    /// share a row.
    func layoutPollFaceTargets(_ faces: [PollFace]) {
        let groups = Dictionary(grouping: faces) { $0.frame.midY }.values.map { $0.map(\.frame).reduce(NSRect.null) { $0.union($1) } }
            .sorted { $0.minY < $1.minY }
        while pollFaceTargets.count < groups.count {
            let target = PollFacesTarget(frame: .zero)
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
            pollEndButton.leave(returningFocusTo: self)
            return
        }
        if pollEndButton.target == nil {
            pollEndButton.target = self
            pollEndButton.action = #selector(endPollPressed(_:))
            pollEndButton.onKey = { [weak self] control, key in self?.pollControl(control, pressed: key) ?? false }
        }
        pollEndButton.frame = frame
        pollEndButton.isHidden = false
    }

    /// The answer buttons that show, in answer order (tests press them).
    package var pollOptionButtons: [PollOptionButton] {
        pollButtons.filter { !$0.isHidden }
    }

    /// End Poll…, while the card offers it (tests press it).
    package var pollEndControl: PollEndButton? {
        pollEndButton.isHidden ? nil : pollEndButton
    }

    /// The poll's controls the keyboard moves through, in reading order: each answer that takes a press, then End Poll…
    /// while the card offers it.
    package var pollControls: [PollKeyButton] {
        let answers: [PollKeyButton] = pollButtons.filter { !$0.isHidden && $0.isEnabled }
        return answers + (pollEndButton.isHidden ? [] : [pollEndButton])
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

    /// An answer was pressed: the vote as it then stands goes to the handler; an answer past the poll's limit changes
    /// nothing.
    @objc private func choosePollOption(_ sender: PollOptionButton) {
        guard let answer = sender.answer, case .poll(let poll)? = configuration?.item.content,
            let selections = poll.selections(afterChoosing: answer)
        else {
            return
        }
        interact(.vote(selections), anchor: sender)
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
        return card.voteActions.map { vote in
            NSAccessibilityCustomAction(name: vote.title) { [weak self] in
                self?.interact(.vote(vote.selections), anchor: nil)
                return true
            }
        }
    }
}

/// A key on one of a poll's controls that moves the focus.
package enum PollControlKey: Equatable {
    /// Tab.
    case next
    /// Shift-Tab.
    case previous
    /// Escape.
    case escape
}

/// A control inside a poll's message: borderless, refusing the click that only brings Fabric forward, taking the keyboard
/// focus only when the row moves it there by the keyboard, drawing the system's focus ring round its own shape, pressed by
/// Space or Return, and handing Tab, Shift-Tab and Escape to the row.
package class PollKeyButton: NSButton {
    /// Takes Tab, Shift-Tab and Escape for the row; answers whether it took the key.
    var onKey: (PollKeyButton, PollControlKey) -> Bool = { _, _ in false }
    /// Whether the keyboard brought the focus here: only then does the control take it, so a click never moves it.
    private var focusFromKeyboard = false

    /// A borderless button.
    override package init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        focusRingType = .exterior
        isHidden = true
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Takes the keyboard focus, as the row's Tab and Shift-Tab do; false when it cannot.
    func takeKeyboardFocus() -> Bool {
        guard let window = FormKit.window(of: self) else {
            return false
        }
        focusFromKeyboard = true
        let taken = window.makeFirstResponder(self)
        if !taken {
            focusFromKeyboard = false
        }
        return taken
    }

    /// Hides the control, giving the focus back to `row`'s message if it held it.
    func leave(returningFocusTo row: TimelineRowView) {
        if FormKit.window(of: self)?.firstResponder === self {
            row.returnFocusToMessage()
        }
        isHidden = true
    }

    /// The control acts for others or asks first: the click that only brings Fabric forward from another app never presses
    /// it (`FirstClick.swift`).
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        false
    }

    /// Only while the keyboard brings the focus, and only while it can be pressed.
    override package var acceptsFirstResponder: Bool {
        focusFromKeyboard && isEnabled && !isHidden
    }

    /// Never a stop of the window's key-view loop: Tab reaches it only from its message.
    override package var canBecomeKeyView: Bool {
        false
    }

    /// The focus comes only from the keyboard: a window asked to make the control first responder otherwise (a click's
    /// focus, a test, an assistive tool's focus request goes through `takeKeyboardFocus`) is refused.
    override package func becomeFirstResponder() -> Bool {
        focusFromKeyboard && isEnabled && !isHidden && super.becomeFirstResponder()
    }

    /// Losing the focus ends the keyboard's claim on it.
    override package func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            focusFromKeyboard = false
        }
        return resigned
    }

    /// Space and Return press the control; Tab, Shift-Tab and Escape go to the row.
    override package func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty, let key = event.charactersIgnoringModifiers else {
            super.keyDown(with: event)
            return
        }
        let moving: PollControlKey? =
            switch key {
            case "\t": event.modifierFlags.contains(.shift) ? .previous : .next
            case "\u{19}": .previous
            case "\u{1b}": .escape
            default: nil
            }
        if let moving {
            if !onKey(self, moving) {
                super.keyDown(with: event)
            }
            return
        }
        if key == " " || key == "\r" || key == "\u{3}" {
            performClick(nil)
            return
        }
        super.keyDown(with: event)
    }

    /// The ring follows the control's rounded shape.
    override package func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }

    /// The ring's extent: the control.
    override package var focusRingMaskBounds: NSRect {
        bounds
    }
}

/// The click target over one answer's voters' faces: transparent, above the answer's button so a click on the faces
/// opens Poll Details and never votes; the click that only brings Fabric forward does nothing. VoiceOver reaches Poll
/// Details through the message's actions, so the target is not an element of its own.
package final class PollFacesTarget: NSButton {
    /// A titleless, transparent button.
    override package init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        isTransparent = true
        title = ""
        hideFromVoiceOver(because: .rowAction)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The first click from another app only brings Fabric forward (`FirstClick.swift`).
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        false
    }

    /// Never a stop of the keyboard: the message menu's Poll Details is the keyboard's way.
    override package var acceptsFirstResponder: Bool {
        false
    }
}

/// One poll answer's button: transparent over the row the card draws, which shows the answer.
package final class PollOptionButton: PollKeyButton {
    /// The answer it votes for.
    package var answer: String?

    /// A titleless, transparent button.
    override package init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isTransparent = true
        title = ""
        setButtonType(.momentaryChange)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Shows `control`: its frame, whether it takes a press, and what assistive tools are told it is.
    func show(_ control: PollOptionControl) {
        answer = control.answer
        frame = control.frame
        isEnabled = control.state == .pressable
        toolTip = control.label
        setVoiceOverRole(control.kind == .radio ? .radioButton : .checkBox)
        setVoiceOverLabel(control.label)
        setVoiceOverValue(control.chosen ? 1 : 0)
        setVoiceOverHelp(control.result)
        isHidden = false
        noteFocusRingMaskChanged()
    }
}

/// A poll's End Poll… in its footer: the link colour, asking "End this poll?" before anything is sent.
package final class PollEndButton: PollKeyButton {
    /// End Poll… in the link colour at the failure line's size.
    override package init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        attributedTitle = NSAttributedString(
            string: L10n.actionEndPoll(), attributes: [.font: RowLineStyle.failure.font, .foregroundColor: FabricColor.color(.link)])
        setVoiceOverLabel(L10n.actionEndPoll())
        toolTip = L10n.timelineEndPollHelp()
        setVoiceOverHelp(L10n.timelineEndPollHelp())
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }
}
