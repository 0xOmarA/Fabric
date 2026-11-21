package import AppKit
internal import FabricComponents
internal import FabricCore
package import FabricPresentation
internal import FabricStrings
internal import FabricSync

/// What Poll Details lists for a poll (DESIGN.md C44, C66): "Poll Details" over one group per answer in vote order (the
/// most votes first, ties in the poll's order), each with its count and its voters, the latest vote first, then "No
/// Votes" with the members who have not voted, when the room is small enough to list them and someone has not.
///
/// ```swift
/// let content = PollDetailsContent.content(of: poll, list: details)
/// ```
nonisolated package enum PollDetailsContent {
    /// The list of `poll` from `list`.
    package static func content(of poll: PollItem, list: PollDetailsList) -> PopoverListContent {
        let ranked = poll.answers.enumerated().sorted { left, right in
            let leftVotes = list.voters[left.element.id]?.count ?? 0
            let rightVotes = list.voters[right.element.id]?.count ?? 0
            return leftVotes != rightVotes ? leftVotes > rightVotes : left.offset < right.offset
        }
        var groups = ranked.map { answer in
            let voters = list.voters[answer.element.id] ?? []
            return PopoverListGroup(title: answer.element.text.revealForDisplay(), count: voters.count, rows: voters.map(row))
        }
        if let absent = list.noVotes, !absent.isEmpty {
            groups.append(PopoverListGroup(title: L10n.pollDetailsNoVotes(), count: absent.count, rows: absent.map(row)))
        }
        return PopoverListContent(title: L10n.pollDetailsTitle(), groups: groups)
    }

    /// A slow read shows the same progress indicator and quiet type as the timeline.
    @MainActor package static func loading(in appearance: DesignAppearance) -> (view: NSView, height: CGFloat) {
        let words = L10n.pollDetailsLoading()
        let spinner = SlackSpinnerView()
        spinner.contrast = ContrastSetting(appearance)
        let label = stateLabel(words, role: .popoverRow, colour: .fixed(.metaText), appearance: appearance)
        let body = ContentStateView(placement: .card, spokenText: words, illustration: spinner, details: [label])
        return (body, PopoverListController.rowHeight * 2)
    }

    /// An unavailable tally leaves an explanation in the open popover.
    @MainActor package static func empty(in appearance: DesignAppearance) -> (view: NSView, height: CGFloat) {
        let body = TextStateView(title: nil, body: L10n.pollDetailsEmpty(), appearance: appearance)
        return (body, PopoverListController.rowHeight * 2)
    }

    /// A failed read uses the same native retry as other content states.
    @MainActor package static func failed(in appearance: DesignAppearance, retry: @escaping () -> Void) -> (view: NSView, height: CGFloat) {
        let body = TextStateView(
            title: nil, body: L10n.pollDetailsFailed(), actions: [.tryAgain(perform: retry)], appearance: appearance)
        return (body, PopoverListController.rowHeight * 3)
    }

    /// `person`'s row: their name in the room, else their user ID.
    private static func row(_ person: PollDetailsPerson) -> PopoverListRow {
        let name =
            switch person.name {
            case .named(let named): named.revealForDisplay()
            case .notNamed: person.user.rawValue
            }
        return PopoverListRow(user: person.user.rawValue, name: name, photo: person.avatar)
    }
}
