/// Typing mistakes (spec rule 8, T1 to T5), after every earlier question so their ids stay. Each question has words of
/// its own; a typed mistake is written nowhere unless the question says so.
enum TypoQuestions {
    /// Every typing-mistake question.
    static func all() -> [QueryDraft] {
        editLimits() + beyondBounds() + inventedCorrections() + foundRarely()
    }

    /// A message in the `index`th frequent conversation.
    private static func frequent(_ index: Int, age: Int, _ text: String, _ grade: Grade?, history: MessageHistory = .original) -> PlantedMessage {
        PlantedMessage(QueryBook.cycle(QueryBook.frequent, index), QueryBook.cycle(QueryBook.writers, index), age: age, text, grade, history: history)
    }

    /// A message in the `index`th medium conversation.
    private static func medium(_ index: Int, age: Int, _ text: String, _ grade: Grade?) -> PlantedMessage {
        PlantedMessage(QueryBook.cycle(QueryBook.medium, index), QueryBook.cycle(QueryBook.writers, index + 4), age: age, text, grade)
    }

    /// The edit limit depends on the typed length. Both camelion and hramonca are eight letters, two edits out.
    private static func editLimits() -> [QueryDraft] {
        let pairs: [(right: String, typed: String, correctable: Bool)] = [
            ("gazebo", "gazeebo", true),
            ("lantern", "lantrn", true),
            ("walrus", "walros", true),
            ("glacier", "glaicer", true),
            ("tulip", "tulpi", true),
            ("pinwheel", "pinwhel", true),
            ("compass", "compas", true),
            ("chameleon", "camelion", false),
            ("trampoline", "trampoleen", true),
            ("harmonica", "hramonca", false),
        ]
        return pairs.enumerated().map { index, pair in
            QueryDraft(pair.correctable ? .typoWithinBounds : .typoBeyondBounds, pair.typed, anchors: [pair.right, pair.typed], [
                frequent(index, age: 15 + index, "the \(pair.right) for the office party is booked, thanks all", pair.correctable ? .answer : .outsideQuery),
                medium(index, age: 120 + index, "does anyone still have the old \(pair.right) photos?", pair.correctable ? .about : .outsideQuery),
            ])
        }
    }

    /// T1's exclusions: a term too short, too many edits, a number, a compound, a word with a digit, a phrase, an
    /// excluded term, a prefix, Chinese or Japanese, a modifier's value. None is corrected: the messages holding the
    /// corrected word are outside the query, and only messages holding the term as typed are its answer (none, but for
    /// the excluded term, which then excludes nothing).
    private static func beyondBounds() -> [QueryDraft] {
        var drafts: [QueryDraft] = []
        let wrongOnly: [(typed: String, words: [String], anchors: [String], text: String)] = [
            ("klin", ["klin"], ["kiln", "klin"], "the kiln in the studio is fixed"),  // four letters
            ("bdagre", ["bdagre"], ["badger", "bdagre"], "the badger statue arrived"),  // six letters, two edits
            ("acordeom", ["acordeom"], ["accordion", "acordeom"], "the accordion folder is in the drive"),  // nine letters, three edits
            ("73518", ["73518"], ["73519"], "the order number is 73519, please check it"),  // a number
            ("pool_drain_timeou", ["pool_drain_timeou"], ["drain"], "set pool_drain_timeout to 30 in staging"),  // a compound
            ("h246", ["h246"], ["h264"], "the h264 encoder is the default now"),  // a word with a digit
            ("\"marimba leson\"", ["marimba", "leson"], ["marimba", "leson", "lesson"], "the marimba lesson moved to thursday"),  // a phrase
            ("trmbo*", ["trmbo"], ["trombone", "trmbo"], "the trombone case is in the hallway"),  // a prefix
            ("会儀室", ["会儀室"], ["会儀室"], "会議室を予約しました"),  // Japanese
            ("ptarmigan from:@prman", ["ptarmigan"], ["ptarmigan"], "ptarmigan kickoff notes are in the doc"),  // a modifier's value
        ]
        for (index, item) in wrongOnly.enumerated() {
            let message =
                item.typed.hasPrefix("ptarmigan")
                ? PlantedMessage("general", "praman", age: 12 + index, item.text, .outsideQuery)
                : frequent(index + 2, age: 12 + index, item.text, .outsideQuery)
            let phrases = item.typed.hasPrefix("\"") ? [item.words] : []
            drafts.append(QueryDraft(.typoBeyondBounds, item.typed, words: item.words, phrases: phrases, anchors: item.anchors, [message]))
        }
        drafts.append(
            QueryDraft(.typoBeyondBounds, "kayak", words: ["kayak"], excluded: ["paddel"], anchors: ["kayak", "paddel"], [
                frequent(3, age: 8, "kayak rental for the team day, paddle included", .answer),
                medium(3, age: 30, "kayak rental again, bring your own oars", .about),
            ]))
        return drafts
    }

    /// T2: the only correction is a word no indexed message holds (it was deleted, or edited away), so nothing is
    /// listed.
    private static func inventedCorrections() -> [QueryDraft] {
        [
            QueryDraft(.typoInventedCorrection, "marzipn", anchors: ["marzipan", "marzipn"], [
                frequent(1, age: 6, "", .removed, history: .deleted(previous: "the marzipan order is in"))
            ]),
            QueryDraft(.typoInventedCorrection, "glockenspeil", anchors: ["glockenspiel", "glockenspeil"], [
                frequent(2, age: 7, "the band order is in", .removed, history: .edited(previous: "the glockenspiel order is in"))
            ]),
        ]
    }

    /// An exact match for a typo takes precedence even when the correction is more common.
    private static func foundRarely() -> [QueryDraft] {
        let pairs: [(right: String, typed: String)] = [("ocarina", "ocarnia"), ("xylophone", "xylophnoe"), ("tambourine", "tamborine")]
        return pairs.enumerated().map { index, pair in
            QueryDraft(.typoFoundRarely, pair.typed, anchors: [pair.right, pair.typed], [
                medium(index, age: 40 + index, "who has the \(pair.typed) from the music room?", .answer)
            ] + (0..<4).map { offset in
                frequent(index + offset, age: 3 + offset, "the \(pair.right) is back in the cupboard, number \(offset + 1)", .outsideQuery)
            })
        }
    }
}
