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

    /// The pictures `content` shows, at the size the timeline decodes them.
    @MainActor package static func photos(of content: PopoverListContent) -> Set<PersonPhoto> {
        Set(content.groups.flatMap(\.rows).compactMap(\.photo).map { PersonPhoto(uri: $0, pixels: TimelinePeoplePhotos.rowPixels) })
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
