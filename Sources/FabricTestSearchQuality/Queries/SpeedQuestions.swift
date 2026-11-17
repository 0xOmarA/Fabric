/// The questions the first page's bound is measured on (spec P2; search-engine-options section 4): the word that is
/// frequent and old ("trello", in about one filler message in ten, every one older than a year, which the newest-first
/// walk must pass over), the very common word, and a common word's beginning with `*`. They plant nothing: their
/// matches are the filler's. They are judged by the hard rules and by the first page's counted work at each size.
enum SpeedQuestions {
    /// The three questions.
    static func all() -> [QueryDraft] {
        [
            QueryDraft(.oldFrequentWord, "trello", []),
            QueryDraft(.commonWord, commonWord, []),
            QueryDraft(.prefixStar, "upd*", words: ["upd"], []),
        ]
    }

    /// The very common word: "the", in about 62% of filler messages, more than the 39% the engine's designer measured
    /// with (`CorpusTests` checks its share).
    static let commonWord = "the"
}
