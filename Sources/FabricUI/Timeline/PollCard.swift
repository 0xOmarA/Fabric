internal import FabricAccount
internal import FabricCore
package import FabricPresentation
internal import FabricSync
internal import FabricStrings
package import AppKit
internal import FabricComponents

/// What a poll's card shows and offers (DESIGN.md C44; MSC3381): the question, "Choose one" or "Choose up to 3", the
/// answers as 32 pt rows 4 pt apart, each with its mark, its words and, while results show, its first three voters' 16 pt
/// faces (the latest first), its count and a `pollShareFill` bar in proportion to its share of the voters, then the
/// footer.
///
/// Results show on a disclosed poll, and on an undisclosed one (or one whose kind is absent or unknown) only once it has
/// ended; until then its footer reads "Results show when the poll ends" and the user's own choice still shows filled. An
/// ended poll marks each winning answer with an accent star and a bold label. The user's choice
/// is filled `accent` with a white check and its label Semibold; a vote still on its way is filled `metaText` and the
/// footer says it is being sent; a vote that failed to send leaves the vote the server has and a line in the failure
/// colour.
///
/// Voting is offered (`PollVoting`) only on an open poll whose results were read, where the account may send the
/// response's type on the wire (`RoomCapabilities.send`, `m.room.encrypted` in an encrypted room) and is offered polls
/// (a guest on a server before v1.2 is not). While the room's rules are not known the rows are disabled buttons; where
/// voting is denied they are display only, with no empty marks, and the card has no vote actions.
///
/// ```swift
/// let card = PollCard(item: poll, voting: PollCard.voting(of: poll, context: context), locale: context.locale)
/// card.draw(top: 30, textWidth: 520, into: &drawing)
/// ```
nonisolated package struct PollCard: Equatable {
    /// The card's widest (`pollCard`, C44).
    package static let widest: CGFloat = 420
    /// The padding inside the card.
    static let padding: CGFloat = 12
    /// A question line.
    static let questionLine: CGFloat = 20
    /// The hint and footer lines.
    static let metaLine: CGFloat = 16
    /// An answer's row.
    package static let optionHeight = PollResultSpacing.pitch
    /// Between two answer rows.
    static let optionGap: CGFloat = 4
    /// The mark's side.
    static let markSide: CGFloat = 16
    /// A voter's face.
    package static let faceSide = PollResultSpacing.portrait
    /// Between two faces, as between the replies bar's repliers.
    static let faceGap = PollResultSpacing.faceGap
    /// Between the last face and the count.
    static let faceToCount = PollResultSpacing.countGap

    /// The poll.
    package let item: PollItem
    /// Whether the user may vote.
    package let voting: PollVoting
    /// Whether the card offers End Poll… (its sender, or a member who may remove other people's messages, where the room
    /// takes the end): the same answer as the message menu's item.
    package let ending: PollEnding
    /// The locale an answer's share is written in: the timeline's, never the Mac's own.
    package let locale: Locale

    /// The card of `item` with `voting`, offering End Poll… as `ending` says, its shares written in `locale`.
    package init(item: PollItem, voting: PollVoting, ending: PollEnding = .notOffered, locale: Locale) {
        self.item = item
        self.voting = voting
        self.ending = ending
        self.locale = locale
    }

    /// Whether the message menu offers End Poll… on `item` in a row of `context`, and so the card does.
    package static func ending(of item: TimelineItem, context: TimelineRowContext) -> PollEnding {
        TimelineRowAction.available(for: item, in: context).contains(.endPoll) ? .offered : .notOffered
    }

    /// Whether the account may vote in `item` in a row of `context`.
    package static func voting(of item: PollItem, context: TimelineRowContext) -> PollVoting {
        guard item.tally != nil, !item.hasEnded,
            context.capabilities.availability(of: .poll, in: context.room.encryption) != .needsFullAccount
        else {
            return .denied
        }
        guard case .read(let capabilities) = context.room, let type = try? EventType(SendRoomEventCommand.pollResponseType) else {
            return .unknown
        }
        // An upgraded room takes no more votes, whatever the person's power (DESIGN 3.8.5, CR-W14-20); End Poll… keeps its
        // own gate there, so the poll's sender can still close it.
        guard capabilities.upgrade == .notUpgraded else {
            return .denied
        }
        switch capabilities.send(type) {
        case .allowed: return .offered
        case .denied: return .denied
        case .unknown: return .unknown
        }
    }

    /// The card's width in a text column of `textWidth`.
    static func width(in textWidth: CGFloat) -> CGFloat {
        min(widest, textWidth)
    }

    /// The question's lines, one or two, in a card `width` wide.
    private static func questionLines(of item: PollItem, width: CGFloat) -> Int {
        let available = max(width - 2 * padding, 1)
        return TimelineRowLines.measure(item.question.revealForDisplay(), font: RowLineStyle.pollQuestion.font) > available ? 2 : 1
    }

    /// The card's height in a text column of `textWidth` for a reader whose `voting` it is: the answers' choice marks a
    /// reader who may vote sees narrow their words, which may wrap where they would not without them (N28F-2).
    package static func height(of item: PollItem, textWidth: CGFloat, voting: PollVoting = .denied) -> CGFloat {
        let width = width(in: textWidth)
        let card = PollCard(item: item, voting: voting, locale: .current)
        let options = item.answers.reduce(CGFloat(0)) { height, answer in
            height + card.resultRow(answer.id, text: answer.text.revealForDisplay(), inner: width - 2 * padding).layout.height
        } + CGFloat(max(item.answers.count - 1, 0)) * optionGap
        let failure: CGFloat = if case .notSent? = item.tally?.ownVote { 2 + metaLine } else { 0 }
        return padding + CGFloat(questionLines(of: item, width: width)) * questionLine + 2 + metaLine + 8 + options + 8 + metaLine + failure
            + padding
    }

    /// Draws the card from `top` in a text column of `textWidth`, with the answers' controls.
    package func draw(top: CGFloat, textWidth: CGFloat, into drawing: inout RowDrawing) {
        let leading = TimelineRowMetrics.textLeading
        let width = Self.width(in: textWidth)
        let box = NSRect(x: leading, y: top, width: width, height: Self.height(of: item, textWidth: textWidth, voting: voting))
        drawing.marks.append(RowMark(frame: box, shape: .rounded(radius: 8, fill: .cardBackground, edge: .hairline)))
        let inner = box.width - 2 * Self.padding
        let x = box.minX + Self.padding
        var y = box.minY + Self.padding
        let questionHeight = CGFloat(Self.questionLines(of: item, width: width)) * Self.questionLine
        drawing.lines.append(RowLine(text: item.question.revealForDisplay(), frame: NSRect(x: x, y: y, width: inner, height: questionHeight), style: .pollQuestion))
        y += questionHeight + 2
        if let hint {
            drawing.lines.append(RowLine(text: hint, frame: NSRect(x: x, y: y, width: inner, height: Self.metaLine), style: .pollHint))
        }
        y += Self.metaLine + 8
        let tally = item.tally
        let total = max(tally?.voters ?? 0, 1)
        for answer in item.answers {
            let label = answer.text.revealForDisplay()
            let result = resultRow(answer.id, text: label, inner: inner)
            let row = NSRect(x: x, y: y, width: inner, height: result.layout.height)
            let center = y + result.layout.marksMidY
            let votes = votes(of: answer.id)
            let radius = PollResultSpacing.optionRadius
            let inset = PollResultSpacing.inset
            drawing.marks.append(RowMark(frame: row, shape: .rounded(radius: radius, fill: nil, edge: .hairline)))
            if item.showsResults, votes > 0 {
                let share = NSRect(x: row.minX, y: row.minY, width: (row.width * CGFloat(votes) / CGFloat(total)).rounded(), height: row.height)
                drawing.marks.append(RowMark(frame: share, shape: .rounded(radius: radius, fill: .pollShareFill, edge: nil)))
            }
            if result.chosen || voting != .denied {
                let mark = NSRect(x: row.minX + inset, y: center - Self.markSide / 2, width: Self.markSide, height: Self.markSide)
                drawMark(in: mark, chosen: result.chosen, into: &drawing)
            }
            if item.showsResults {
                drawing.lines.append(
                    RowLine(
                        text: String(votes),
                        frame: NSRect(
                            x: row.maxX - inset - result.countWidth, y: center - Self.metaLine / 2, width: result.countWidth, height: Self.metaLine),
                        style: .pollCount, alignment: .trailing))
            }
            let faces = item.showsResults ? (item.faces[answer.id] ?? []).prefix(PollVoter.shownLimit) : []
            var faceX = row.maxX - inset - result.countWidth - result.facesWidth
            if item.showsResults {
                // The faces, the gap and the count are one target: a click anywhere on the tally opens Poll Details.
                let height = max(Self.faceSide, Self.metaLine)
                drawing.pollTallies.append(NSRect(x: faceX, y: center - height / 2, width: row.maxX - inset - faceX, height: height))
            }
            for face in faces {
                drawing.pollFaces.append(
                    PollFace(
                        user: face.user.rawValue, photo: face.avatar,
                        frame: NSRect(x: faceX, y: center - Self.faceSide / 2, width: Self.faceSide, height: Self.faceSide)))
                faceX += Self.faceSide + Self.faceGap
            }
            for (index, words) in result.layout.words.enumerated() {
                let frame = result.layout.frame(ofLine: index).offsetBy(dx: x, dy: y)
                drawing.lines.append(RowLine(text: words, frame: frame, style: result.style))
            }
            if result.style == .pollOptionWinner {
                let markX = row.maxX - inset - result.countWidth - result.facesWidth - PollResultSpacing.winnerWidth
                drawing.marks.append(
                    RowMark(
                        frame: NSRect(x: markX, y: center - Self.markSide / 2, width: Self.markSide, height: Self.markSide),
                        shape: .symbol(.starFill, size: 13, weight: .regular, colour: .accent)))
            }
            drawing.pollOptions.append(
                PollOptionControl(
                    answer: answer.id, frame: row, label: label, chosen: result.chosen,
                    state: voting == .offered ? .pressable : voting == .unknown ? .disabled : .display,
                    kind: item.maxSelections > 1 ? .checkbox : .radio, result: self.result(of: answer.id)))
            y += result.layout.height + Self.optionGap
        }
        y += 8 - Self.optionGap
        var footerWidth = inner
        if ending == .offered {
            // End Poll… at the footer's trailing end, a control of the message, which asks before it ends the poll.
            let font = RowLineStyle.failure.font
            let width = min(ceil(TimelineRowLines.measure(L10n.actionEndPoll(), font: font)) + 2, inner)
            let height = ceil(font.ascender - font.descender) + 3
            drawing.pollEnd = NSRect(x: x + inner - width, y: y + (Self.metaLine - height) / 2, width: width, height: height)
            footerWidth = max(inner - width - 8, 0)
        }
        drawing.lines.append(RowLine(text: footer, frame: NSRect(x: x, y: y, width: footerWidth, height: Self.metaLine), style: .pollHint))
        if case .notSent? = tally?.ownVote {
            y += Self.metaLine + 2
            drawing.lines.append(RowLine(text: L10n.pollVoteNotSent(), frame: NSRect(x: x, y: y, width: inner, height: Self.metaLine), style: .pollFailure))
        }
    }

    /// Measures an answer using the same choice, winner, and results slots for height and drawing. An answer that does not
    /// fit beside its mark, faces and count wraps above them, open or ended (A49: in a narrow conversation two answers
    /// that start alike were cut to the same words while the poll was open).
    private func resultRow(_ id: String, text: String, inner: CGFloat) -> (
        layout: PollResultLayout, style: RowLineStyle, chosen: Bool, countWidth: CGFloat, facesWidth: CGFloat
    ) {
        let chosen = item.tally?.ownVote.chosen.contains(id) == true
        let winner = winners.contains(id)
        let style: RowLineStyle = winner ? .pollOptionWinner : chosen ? .pollOptionChosen : .pollOption
        let countWidth = item.showsResults ? ceil(TimelineRowLines.measure(String(votes(of: id)), font: RowLineStyle.pollCount.font)) + 2 : 0
        let faces = item.showsResults ? min(item.faces[id]?.count ?? 0, PollVoter.shownLimit) : 0
        let facesWidth = faces > 0 ? CGFloat(faces) * Self.faceSide + CGFloat(faces - 1) * Self.faceGap + Self.faceToCount : 0
        return (
            PollResultLayout(
                text: text, font: style.font, width: inner, ornaments: countWidth + facesWidth,
                showsChoice: item.hasEnded || chosen || voting != .denied, winner: winner, preservesLabel: true),
            style, chosen, countWidth, facesWidth)
    }

    /// An answer's mark: a circle for one choice, a rounded square for several; filled `accent` with a white check when
    /// chosen (`metaText` while the vote is on its way), an empty outline otherwise.
    private func drawMark(in frame: NSRect, chosen: Bool, into drawing: inout RowDrawing) {
        let radius: CGFloat = item.maxSelections > 1 ? 4 : Self.markSide / 2
        guard chosen else {
            drawing.marks.append(RowMark(frame: frame.insetBy(dx: 1, dy: 1), shape: .rounded(radius: radius - 1, fill: nil, edge: .metaText)))
            return
        }
        let fill: ColourRole = if case .sending? = item.tally?.ownVote { .metaText } else { .accent }
        drawing.marks.append(RowMark(frame: frame, shape: .rounded(radius: radius, fill: fill, edge: nil)))
        drawing.marks.append(RowMark(frame: frame, shape: .symbol(.checkmark, size: 10, weight: .bold, colour: .onPrimary)))
    }

    /// Closed status just below the question, or voting instructions while an answer can be chosen.
    private var hint: String? {
        if item.hasEnded { return L10n.pollEnded() }
        guard voting == .offered else { return nil }
        return item.maxSelections > 1 ? L10n.pollChooseUpTo(count: item.maxSelections) : L10n.pollChooseOne()
    }

    /// The footer: the vote total, or "Results show when the poll ends" on an open undisclosed poll.
    /// "Sending your vote…" follows it while the user's vote is on its way.
    package var footer: String {
        let voters = item.tally?.voters ?? 0
        let base: String =
            if item.showsResults {
                L10n.pollVoteCount(count: voters)
            } else {
                L10n.pollResultsWhenEnded()
            }
        guard case .sending? = item.tally?.ownVote, !item.hasEnded else {
            return base
        }
        return base + " · " + L10n.pollSendingVote()
    }

    /// What an answer's control says of its results after its text, "2 votes, 40%", only while the card shows results.
    private func result(of answer: String) -> String? {
        guard item.showsResults else {
            return nil
        }
        let votes = votes(of: answer)
        let total = max(item.tally?.voters ?? 0, 1)
        let share = (Double(votes) / Double(total)).formatted(.percent.precision(.fractionLength(0)).locale(locale))
        return L10n.a11yPollAnswerResult(count: votes, share: share)
    }

    /// The voters of `answer`.
    private func votes(of answer: String) -> Int {
        item.tally?.answers.first { $0.answerID == answer }?.voters ?? 0
    }

    /// The answers with the most votes of an ended poll that has votes; none while it is open.
    package var winners: Set<String> {
        guard item.hasEnded, let answers = item.tally?.answers, let most = answers.map(\.voters).max(), most > 0 else {
            return []
        }
        return Set(answers.filter { $0.voters == most }.map(\.answerID))
    }

    /// What VoiceOver reads for the poll after its sender and time: "Poll, Which day works?, 3 options, Wednesday, 5
    /// votes, …, you voted Wednesday, ended"; counts only where the card shows them.
    package var spoken: String {
        var parts = [L10n.a11yPoll(question: item.question), L10n.a11yPollAnswerCount(count: item.answers.count)]
        if item.showsResults {
            parts += item.answers.map { L10n.a11yPollAnswerVotes(answer: $0.text, count: votes(of: $0.id)) }
        }
        let chosen = item.tally?.ownVote.chosen ?? []
        let names = item.answers.filter { chosen.contains($0.id) }.map { $0.text.revealForDisplay() }
        if !names.isEmpty {
            parts.append(L10n.a11yPollYouVoted(answers: UserText(ListFormatter.localizedString(byJoining: names))))
        }
        parts.append(footer)
        if item.hasEnded {
            parts.append(L10n.a11yPollEnded())
            let won = item.answers.filter { winners.contains($0.id) }.map { $0.text.revealForDisplay() }
            if !won.isEmpty {
                parts.append(L10n.a11yPollWinner(answers: UserText(ListFormatter.localizedString(byJoining: won))))
            }
        }
        return parts.joined(separator: ", ")
    }

    /// The vote actions VoiceOver offers while voting is offered: per answer, Vote for it, or Remove Vote from a chosen
    /// one, with the selections each sends; none otherwise.
    package var voteActions: [PollVoteAction] {
        guard voting == .offered else {
            return []
        }
        let chosen = item.tally?.ownVote.chosen ?? []
        return item.answers.compactMap { answer in
            guard let selections = item.selections(afterChoosing: answer.id) else {
                return nil
            }
            let title = chosen.contains(answer.id) ? L10n.actionRemoveVote(answer: answer.text) : L10n.actionVoteFor(answer: answer.text)
            return PollVoteAction(title: title, selections: selections)
        }
    }
}

/// Whether the account may vote in a poll shown in a row.
nonisolated package enum PollVoting: Sendable, Equatable {
    /// It may: the answers are buttons and VoiceOver offers a vote action per answer.
    case offered
    /// The room's rules or encryption that decide it are not known yet: the answers are disabled buttons.
    case unknown
    /// It may not (an ended poll, a member below the level, a guest without polls): the answers are display only.
    case denied
}

/// Whether a poll's card offers End Poll….
nonisolated package enum PollEnding: Sendable, Equatable {
    /// It does.
    case offered
    /// It does not: the poll has ended, or the person may not end it, or the room does not take the end.
    case notOffered
}

/// One vote action VoiceOver offers on a poll.
nonisolated package struct PollVoteAction: Equatable {
    /// Its name: Vote for Wednesday, Remove Vote for Wednesday.
    package let title: String
    /// The selections it sends.
    package let selections: [String]
}
