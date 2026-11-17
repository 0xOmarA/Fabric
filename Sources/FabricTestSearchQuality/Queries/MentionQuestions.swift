/// Mentions (spec M5 and the `mentions:` modifier), after every earlier question so their ids stay. A mention pill
/// shows a display name; two people can share one, so only the message's structured mentions (`Message.mentions`) tell
/// them apart. The grades are written by hand, and `CorpusTests` checks the modifiers' rule against them.
enum MentionQuestions {
    /// Every mention question.
    static func all() -> [QueryDraft] {
        byUserID() + mentionsModifier() + mentionsMe()
    }

    /// M5: a pill is found by its person's user ID and by the ID's local part, not only by the name it shows. Each
    /// question's answer is a pill of the person; the same text pilling the look-alike is outside the query.
    private static func byUserID() -> [QueryDraft] {
        let items: [(typed: String, person: String, lookAlike: String, shown: String, text: String)] = [
            ("jberg", "jberg", "johnb", "Jon Berg", "can you take the quokka review this week?"),
            ("@slopez:fabric.example", "slopez", "sarahl", "Sara Lopez", "please check the wombat numbers before friday"),
            ("dkim2", "dkim2", "dkim", "Daniel Kim", "the numbat deck is ready for you"),
            ("@weili", "weili", "liwei", "Wei Li", "the platypus budget needs your okay"),
        ]
        return items.enumerated().map { index, item in
            QueryDraft(.mentionByUserID, item.typed, words: [item.typed], anchors: [], [
                PlantedMessage(QueryBook.cycle(QueryBook.frequent, index), QueryBook.cycle(QueryBook.writers, index), age: 10 + index,
                    "@\(item.shown) \(item.text)", .answer, mentions: [item.person]),
                PlantedMessage(QueryBook.cycle(QueryBook.frequent, index + 1), QueryBook.cycle(QueryBook.writers, index + 1), age: 2,
                    "@\(item.shown) \(item.text)", .outsideQuery, mentions: [item.lookAlike]),
            ])
        }
    }

    /// `mentions:@handle`: the pills of that person (alone or with others) are in; the look-alike's pill with the same
    /// shown name, the name written without a pill, and a message with no mention are out.
    private static func mentionsModifier() -> [QueryDraft] {
        let items: [(codename: String, person: String, lookAlike: String, shown: String)] = [
            ("bobolink", "dkim", "dkim2", "Daniel Kim"), ("chiffchaff", "slopez", "sarahl", "Sara Lopez"),
            ("dotterel", "liwei", "weili", "Li Wei"), ("eider", "acosta", "annac", "Ana Costa"),
        ]
        return items.enumerated().map { index, item in
            QueryDraft(.mentionsFilter, item.codename, filter: FilterDraft(mentions: item.person), words: [item.codename], [
                PlantedMessage("general", "praman", age: 20 + index, "@\(item.shown) the \(item.codename) plan is yours now", .answer,
                    mentions: [item.person]),
                PlantedMessage("general", "tortega", age: 18 + index, "@\(item.shown) and @Priya Raman: \(item.codename) dates moved", .answer,
                    mentions: [item.person, "praman"]),
                PlantedMessage("general", "gokafor", age: 4, "@\(item.shown) the \(item.codename) plan is yours now", .outsideQuery,
                    mentions: [item.lookAlike]),
                PlantedMessage("general", "lweber", age: 3, "\(item.shown) said the \(item.codename) plan is fine", .outsideQuery),
                PlantedMessage("general", "cmartin", age: 2, "the \(item.codename) plan is fine", .outsideQuery),
            ])
        }
    }

    /// `mentions:me`: the viewer's pill, an `@room`, and the viewer's name as a word (the highlight Fabric already
    /// decides, owner decision 17) are in; the name inside a longer word and someone else's pill are out.
    private static func mentionsMe() -> [QueryDraft] {
        ["fieldfare", "garganey"].enumerated().map { index, codename in
            QueryDraft(.mentionsMe, codename, filter: FilterDraft(mentionsMe: true), words: [codename], [
                PlantedMessage("general", "praman", age: 15 + index, "@Robin Hale can you own the \(codename) review?", .answer, mentions: ["robin"]),
                PlantedMessage("general", "tortega", age: 14 + index, "@room the \(codename) review starts at noon", .answer, mentionsEveryone: true),
                PlantedMessage("general", "gokafor", age: 13 + index, "Robin, the \(codename) review notes are up", .answer),
                PlantedMessage("general", "lweber", age: 3, "the Robinson office has the \(codename) review notes", .outsideQuery),
                PlantedMessage("general", "cmartin", age: 2, "@Priya Raman can you own the \(codename) review?", .outsideQuery, mentions: ["praman"]),
            ])
        }
    }
}
