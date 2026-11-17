/// The questions with modifiers (bar rule 2): each alone and combined. Each question has a project codename of its own
/// and eleven messages about it, spread over two look-alike people, two look-alike channels, a direct conversation, a
/// thread, both sides of a day's boundary, links, files and the excluded word; the modifier picks some of them. The
/// generator grades the eleven by the modifier's own rule (`QueryFilter.admits`) on the facts it placed, so the right set
/// is known exactly: a filter is right or wrong. Every admitted message is an answer.
enum FilterQuestions {
    /// Every filter question.
    static func all() -> [QueryDraft] {
        var drafts: [QueryDraft] = []
        var index = 0
        func add(_ queryClass: QueryClass, _ count: Int, _ filter: (Spread) -> (FilterDraft, [String])) {
            for _ in 0..<count {
                let spread = Spread(index: index)
                let (draft, excluded) = filter(spread)
                drafts.append(
                    QueryDraft(queryClass, spread.codename, filter: draft, words: [spread.codename], excluded: excluded, spread.messages))
                index += 1
            }
        }
        var flip = 0
        func alternate() -> Bool {
            flip += 1
            return flip % 2 == 0
        }
        add(.fromFilter, 8) { spread in (FilterDraft(from: alternate() ? spread.person : spread.lookAlike), []) }
        add(.inFilter, 8) { spread in
            (FilterDraft(conversation: [spread.channel, spread.lookAlikeChannel, "@" + spread.person][spread.index % 3]), [])
        }
        add(.withFilter, 6) { spread in (FilterDraft(with: [spread.person, spread.third, spread.other][spread.index % 3]), []) }
        add(.beforeDate, 5) { spread in (FilterDraft(before: spread.age), []) }
        add(.afterDate, 5) { spread in (FilterDraft(after: spread.age), []) }
        add(.onDate, 5) { spread in (FilterDraft(on: spread.index % 2 == 0 ? spread.age : spread.age - 1), []) }
        add(.duringDate, 5) { spread in
            spread.index % 2 == 0 ? (FilterDraft(duringMonth: spread.age), []) : (FilterDraft(duringYear: spread.age), [])
        }
        add(.hasLink, 4) { _ in (FilterDraft(hasLink: true), []) }
        add(.hasFile, 4) { _ in (FilterDraft(hasFile: true), []) }
        add(.isThread, 4) { _ in (FilterDraft(isThread: true), []) }
        add(.exclusion, 6) { _ in (FilterDraft(), ["draft"]) }
        var combined = 0
        add(.combinedFilters, 12) { spread in
            defer { combined += 1 }
            switch combined {
            case 0: return (FilterDraft(from: spread.person, conversation: spread.channel), [])
            case 1: return (FilterDraft(conversation: spread.channel, before: spread.age - 2), [])
            case 2: return (FilterDraft(from: spread.person, hasLink: true), [])
            case 3: return (FilterDraft(with: spread.person, after: spread.age), [])
            case 4: return (FilterDraft(conversation: spread.channel), ["draft"])
            case 5: return (FilterDraft(from: spread.third, isThread: true), [])
            case 6: return (FilterDraft(conversation: "@" + spread.person, hasFile: true), [])
            case 7: return (FilterDraft(from: spread.lookAlike, on: spread.age), [])
            case 8: return (FilterDraft(before: spread.age - 2, after: spread.age + 1), [])
            case 9: return (FilterDraft(conversation: spread.otherChannel, after: spread.age, hasLink: true), [])
            case 10: return (FilterDraft(with: spread.person, duringMonth: spread.age), [])
            default: return (FilterDraft(from: spread.lookAlike), ["draft"])
            }
        }
        return drafts
    }

    /// Project codenames, one per question; none is a word of filler or of another question.
    static let codenames = [
        "kestrel", "halyard", "basalt", "juniper", "marlin", "osprey", "quartz", "tamarind", "saffron", "cobalt", "heron", "lynx",
        "puffin", "raven", "sparrow", "wren", "yarrow", "zephyr", "alder", "birch", "cedar", "cypress", "hazel", "larch", "maple",
        "rowan", "spruce", "willow", "beryl", "garnet", "jasper", "onyx", "topaz", "coral", "pebble", "cinder", "flint", "granite",
        "marble", "obsidian", "cormorant", "egret", "falcon", "gannet", "jackdaw", "kingfisher", "lapwing", "magpie", "nightjar",
        "oriole", "pelican", "plover", "quail", "skylark", "starling", "thrush", "vireo", "warbler", "curlew", "dunlin", "fulmar",
        "godwit", "harrier", "kittiwake", "bittern", "condor", "dipper", "finch", "grebe", "hoopoe", "kakapo", "linnet",
        "merganser", "sanderling", "shearwater", "turnstone",
    ]

    /// The modifiers on what a message is and holds (`has:image`, `has:reaction`, `has:pin`, `is:dm`), one question
    /// each, after every other question so the earlier questions keep their ids.
    static func kindFilters() -> [QueryDraft] {
        let filters = [FilterDraft(hasImage: true), FilterDraft(hasReaction: true), FilterDraft(hasPin: true), FilterDraft(isDirect: true)]
        return filters.enumerated().map { offset, filter in
            let spread = Spread(index: 72 + offset)
            return QueryDraft(.kindFilter, spread.codename, filter: filter, words: [spread.codename], spread.messages)
        }
    }

    /// People who share or nearly share a name.
    static let lookAlikePeople = [("dkim", "dkim2"), ("slopez", "sarahl"), ("jberg", "johnb"), ("mhaddad", "muhammadh"), ("liwei", "weili"), ("acosta", "annac")]
    /// Channels with nearly the same name.
    static let lookAlikeChannels = [
        ("eng-backend", "eng-backend-alerts"), ("infra", "infra-costs"), ("design", "design-crit"), ("support", "support-escalations"),
        ("sales", "sales-ops"), ("data", "data-eng"),
    ]

    /// The ten messages of one filter question.
    struct Spread {
        /// The question's position among the filter questions.
        let index: Int
        /// Its codename.
        let codename: String
        /// The person most messages are from.
        let person: String
        /// Someone with nearly the same name.
        let lookAlike: String
        /// Another writer, who starts the thread.
        let other: String
        /// A third writer, who replies in it.
        let third: String
        /// The channel most messages are in.
        let channel: String
        /// A channel with nearly the same name.
        let lookAlikeChannel: String
        /// Another channel.
        let otherChannel: String
        /// Days before the end of the first message's day.
        let age: Int

        /// The spread of question `index`.
        init(index: Int) {
            self.index = index
            codename = codenames[index]
            (person, lookAlike) = lookAlikePeople[index % lookAlikePeople.count]
            other = QueryBook.cycle(QueryBook.writers, index)
            third = QueryBook.cycle(QueryBook.writers, index + 5)
            (channel, lookAlikeChannel) = lookAlikeChannels[(index / 2) % lookAlikeChannels.count]
            otherChannel = QueryBook.cycle(["general", "product", "platform", "docs"], index)
            age = 45 + 8 * index
        }

        /// The eleven messages: a thread in the channel (rooted by `other`, replies from `person` and `third`), the
        /// look-alikes, both sides of midnight after the first day, a link, a file, a direct conversation and the word
        /// "draft" twice, a pinned message, a reaction, an image, and one a year away (so a `during:` year leaves something out).
        var messages: [PlantedMessage] {
            let farAge = age + 90 <= 725 ? age + 90 : age - 25
            return [
                PlantedMessage(channel, other, age: age, minute: 600, "\(codename) kickoff is set for next week, plan in the doc", nil),
                PlantedMessage(lookAlikeChannel, lookAlike, age: age, minute: 1_439, "late update on \(codename): still on track", nil),
                PlantedMessage(channel, other, age: age - 1, minute: 0, "midnight deploy for \(codename) went fine", nil, pinned: true),
                PlantedMessage(otherChannel, person, age: age - 1, minute: 720, "\(codename) tracker: https://wiki.example.com/projects/\(codename)", nil,
                    reactions: ["👍"]),
                PlantedMessage("@" + person, person, age: age + 1, minute: 600, "sending you the \(codename) budget sheet", nil,
                    files: ["\(codename)-budget.xlsx"]),
                PlantedMessage(channel, person, age: age - 2, minute: 800, "\(codename) looks good from my side", nil, thread: .reply(0)),
                PlantedMessage(lookAlikeChannel, third, age: age - 30, minute: 600, "\(codename) retro deck: https://docs.example.com/\(codename)-retro", nil,
                    files: ["\(codename)-retro.png"]),
                PlantedMessage(otherChannel, lookAlike, age: age + 40, minute: 600, "first draft of the \(codename) brief is up", nil),
                PlantedMessage(channel, third, age: age - 2, minute: 900, "left comments on the \(codename) draft", nil, thread: .reply(0)),
                PlantedMessage(QueryBook.cycle(QueryBook.rare, index), other, age: farAge, minute: 600, "\(codename) came up in the leads meeting", nil),
                PlantedMessage(otherChannel, third, age: age + 365 <= 725 ? age + 365 : age - 330, minute: 600, "\(codename) planning, first notes", nil),
            ]
        }
    }
}
