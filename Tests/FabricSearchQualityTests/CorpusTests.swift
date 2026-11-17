import FabricTestScratchTesting
import FabricTestSearchQuality
import Testing

/// The generated company's chat is what the yardstick says it is: the same from the same seed, the same truth at every
/// size, questions whose words no filler holds, and text with the shape of work chat. Each test names the mistake in
/// the generator it fails on.
@Suite(.scratchDirectory)
struct CorpusTests {
    /// Mistake: anything drawn from the system's randomness, or an order that depends on a dictionary's. The same seed
    /// gives the same messages, word for word; another seed gives other filler around the same planted messages.
    @Test func theSameSeedWritesTheSameCorpus() async throws {
        // Arrange
        let first = try CorpusGenerator.make(messageCount: 3_000, seed: 7)

        // Act
        let again = try CorpusGenerator.make(messageCount: 3_000, seed: 7)
        let other = try CorpusGenerator.make(messageCount: 3_000, seed: 8)

        let texts = Self.fillerTexts(first)
        let otherTexts = Self.fillerTexts(other)
        let alike = zip(texts, otherTexts).filter { $0 == $1 }.count

        // Assert
        #expect(first.messages == again.messages)
        #expect(first.people == again.people)
        #expect(texts.count == otherTexts.count)
        #expect(alike * 5 < texts.count, "\(alike) of \(texts.count) filler texts are the same under seeds 7 and 8")
        #expect(Self.planted(first) == Self.planted(other))
    }

    /// Mistake: planted messages or grades that depend on the size (a time or an id drawn after the filler). The
    /// questions, their grades and their planted messages are identical at 3,000 and 10,000 messages; the sizes differ
    /// by filler only.
    @Test func everyQuestionsTruthHoldsAtEverySize() async throws {
        // Arrange
        let small = try await SharedCorpus.corpus(.small)

        // Act
        let smaller = try CorpusGenerator.make(messageCount: 3_000)

        // Assert
        #expect(small.messages.count == CorpusSize.small.messages)
        #expect(smaller.messages.count == 3_000)
        #expect(small.queries.map(\.text) == smaller.queries.map(\.text))
        #expect(small.queries.map(\.grades) == smaller.queries.map(\.grades))
        #expect(Self.planted(small) == Self.planted(smaller))
    }

    /// Mistake: a filler word, a typing mistake or a name that is a question's own word ("search" in filler would make
    /// an ungraded message relevant). No message outside a question's planted set holds an own word of a graded
    /// question as a whole word or another form of it; in other scripts, not even as a sequence of characters; an
    /// identifier or a number not even inside other text.
    @Test func noFillerHoldsAQuestionsOwnWords() async throws {
        // Arrange
        let corpus = try await SharedCorpus.corpus(.small)
        let filler = corpus.messages.filter { $0.id.raw.hasPrefix("f") }
        let fillerWords = Set(filler.flatMap { ReferenceText.foldedWords(of: $0.text) })
        let fillerLemmas = Set(fillerWords.flatMap { ReferenceText.lemmas(of: $0) })
        let fillerText = filler.map { ReferenceText.fold($0.text) }.joined(separator: "\n")

        // Act
        var found: [String] = []
        for query in corpus.queries where [.identifier, .number].contains(query.queryClass) {
            if fillerText.contains(ReferenceText.fold(query.words[0])) {
                found.append("\(query.id) \(query.words[0])")
            }
        }
        let sharedWords: Set<QueryClass> = [.singleLetter, .orderPair, .oldFrequentWord, .commonWord, .prefixStar, .identifier, .number]
        for query in corpus.queries where !query.queryClass.isFiltered && !sharedWords.contains(query.queryClass) {
            for word in query.anchorWords {
                let heldAsWord = !ReferenceText.lemmas(of: word).isDisjoint(with: fillerLemmas)
                let heldAsSequence = !query.queryClass.hasWordBoundaries && query.queryClass != .identifier && fillerText.contains(word)
                if heldAsWord || heldAsSequence {
                    found.append("\(query.id) \(word)")
                }
            }
        }
        for query in corpus.queries where query.queryClass.isFiltered && fillerWords.contains(query.words[0]) {
            found.append("\(query.id) \(query.words[0])")
        }

        // Assert
        #expect(filler.count > 5_000)
        #expect(found == [])
    }

    /// Mistake: a question without an answer, a filter question whose filter admits all or none of its messages, a
    /// pair naming a message that does not exist, a class left out. At least 200 graded questions, every class
    /// present, every graded question with exactly one answer (a filter question at least one: all it admits), every
    /// filter question with messages on both sides.
    @Test func everyQuestionHasItsTruth() async throws {
        // Arrange
        let corpus = try await SharedCorpus.corpus(.small)

        // Act
        let graded = corpus.queries.filter { $0.queryClass.isGraded }
        let answers = graded.filter { query in
            let count = query.grades.values.filter { $0 == .answer }.count
            return query.queryClass.isFiltered ? count < 1 : count != 1
        }.map(\.id)
        let oneSided = corpus.queries.filter(\.queryClass.isFiltered).filter { $0.relevant.isEmpty || $0.forbidden.isEmpty }.map(\.id)
        let pairs = corpus.queries.flatMap(\.orderedPairs)
        let missing = pairs.filter { corpus.message($0.first) == nil || corpus.message($0.second) == nil }

        // Assert
        #expect(graded.count >= 200)
        #expect(Set(corpus.queries.map(\.queryClass)) == Set(QueryClass.allCases))
        #expect(answers == [])
        #expect(oneSided == [])
        #expect(pairs.count >= 15)
        #expect(missing == [])
        #expect(Set(corpus.queries.map(\.id)).count == corpus.queries.count)
        #expect(Set(corpus.messages.map(\.id)).count == corpus.messages.count)
    }

    /// Mistake: a boundary moved by a day or a time zone (`before:` taking the day typed, a message at 23:59 counted
    /// on the next day). The truth of the date filters follows the spec (Q12, choice O2): `before:D` is before D began,
    /// `after:D` after D ended, `on:D` within D; a message at 23:59 of D and one at 00:00 of the next day fall on each
    /// side.
    @Test func dateFiltersPlaceMidnightOnTheRightSide() async throws {
        // Arrange
        let corpus = try await SharedCorpus.corpus(.small)
        let threads = ThreadIndex(corpus)
        let day = CivilDay(year: 2025, month: 3, day: 10)
        let clock = corpus.clock
        let lateOnDay = Message(id: MessageID("x1"), conversation: ConversationID(0), sender: PersonID(1), time: clock.start(of: day.adding(1)) - 1_000, text: "")
        let midnightAfter = Message(id: MessageID("x2"), conversation: ConversationID(0), sender: PersonID(1), time: clock.start(of: day.adding(1)), text: "")
        var on = QueryFilter()
        on.on = day
        var before = QueryFilter()
        before.before = day.adding(1)
        var after = QueryFilter()
        after.after = day

        // Act
        let onDay = [lateOnDay, midnightAfter].map { on.admits($0, in: corpus, threads: threads) }
        let beforeNext = [lateOnDay, midnightAfter].map { before.admits($0, in: corpus, threads: threads) }
        let afterDay = [lateOnDay, midnightAfter].map { after.admits($0, in: corpus, threads: threads) }

        // Assert
        #expect(onDay == [true, false])
        #expect(beforeNext == [true, false])
        #expect(afterDay == [false, true])
        #expect(day.description == "2025-03-10")
        #expect(clock.day(containing: clock.start(of: day) - 1).description == "2025-03-09")
        #expect(clock.start(of: day) == day.start - 3_600_000)
        #expect(clock.start(of: CivilDay(year: 2025, month: 7, day: 1)) == CivilDay(year: 2025, month: 7, day: 1).start - 7_200_000)
    }

    /// Mistake: words drawn uniformly, which makes term statistics meaningless. Filler's components follow Zipf's law:
    /// the first of the list ("api") is far more common than the hundredth ("captcha").
    @Test func commonWordsAreCommonAndRareWordsRare() async throws {
        // Arrange
        let corpus = try await SharedCorpus.corpus(.small)
        let words = corpus.messages.filter { $0.id.raw.hasPrefix("f") }.flatMap { ReferenceText.foldedWords(of: $0.text) }

        // Act
        var counts: [String: Int] = [:]
        for word in words {
            counts[word, default: 0] += 1
        }
        let common = counts["api"] ?? 0
        let rare = max(1, counts["captcha"] ?? 0)

        // Assert
        #expect(common >= 20 * rare, "api \(common), captcha \(rare)")
        #expect((counts["the"] ?? 0) > common)
    }

    /// Mistake: no typing mistakes, or mistakes everywhere. Of English filler words of five letters or more, between
    /// 0.5% and 4% are not words of the lexicon (the writer aims at 2%).
    @Test func typingMistakesComeAtARealisticRate() async throws {
        // Arrange
        let corpus = try await SharedCorpus.corpus(.small)
        let english = corpus.messages.filter { $0.id.raw.hasPrefix("f") && $0.text.unicodeScalars.allSatisfy(\.isASCII) && !$0.text.hasPrefix(">") }
        let words = english.flatMap { ReferenceText.foldedWords(of: $0.text) }.filter { $0.count >= 5 && $0.allSatisfy(\.isLetter) }

        // Act
        let mistaken = words.filter { !FillerLexicon.vocabulary.contains($0) }
        let rate = Double(mistaken.count) / Double(max(1, words.count))

        // Assert
        #expect(words.count > 10_000)
        #expect(rate > 0.005 && rate < 0.04, "rate \(rate)")
    }

    /// Mistake: a feature of real chat left out, or a fact a filter runs on missing from the data. The filler holds every
    /// language, threads (their first messages counting their replies), files and images, reactions, pins, links read
    /// into data, edits, deletions,
    /// mentions, quotes, links, emoji and code, and no template slot is left unfilled; two people share a name; the
    /// viewer uses some conversations and not others.
    @Test func theChatHasEveryFeatureOfWorkChat() async throws {
        // Arrange
        let corpus = try await SharedCorpus.corpus(.small)
        let filler = corpus.messages.filter { $0.id.raw.hasPrefix("f") }

        // Act
        let replies = filler.filter { $0.threadRoot != nil }.count
        let scripts = [("ü", "German"), ("é", "French"), ("¿", "Spanish"), ("ال", "Arabic"), ("了", "Chinese"), ("す", "Japanese")]
        let missingScripts = scripts.filter { script in !filler.contains { $0.text.contains(script.0) } }.map(\.1)
        let names = Dictionary(grouping: corpus.people, by: \.displayName).filter { $0.value.count > 1 }.keys

        // Assert
        #expect(Double(replies) / Double(filler.count) > 0.08)
        #expect(missingScripts == [])
        #expect(filler.contains { !$0.attachments.isEmpty })
        #expect(filler.contains { $0.attachments.contains { $0.kind == .image } })
        #expect(filler.contains { !$0.reactions.isEmpty })
        #expect(filler.contains { $0.isPinned })
        #expect(filler.contains { $0.replyCount > 0 && $0.threadRoot == nil })
        #expect(filler.filter { $0.text.contains("https://") }.allSatisfy { !$0.links.isEmpty })
        #expect(filler.contains { if case .edited = $0.history { true } else { false } })
        #expect(filler.contains { if case .deleted = $0.history { $0.text.isEmpty } else { false } })
        #expect(filler.contains { !$0.mentions.isEmpty })
        #expect(filler.contains { $0.text.hasPrefix("> ") })
        #expect(filler.contains { $0.hasLink })
        #expect(filler.contains { $0.text.contains("👍") })
        #expect(!filler.contains { $0.text.contains("{") }, "a template slot was left unfilled")
        let availabilities = Set(corpus.messages.map { $0.availability })
        #expect(availabilities == [.onThisMac, .notDownloaded, .waitingForKeys, .neverReadable])
        #expect(corpus.conversations.contains { $0.isEncrypted } && corpus.conversations.contains { !$0.isEncrypted })
        #expect(filler.contains { $0.text.contains("PR-") && $0.text.contains("_") || $0.text.contains("src/") })
        #expect(names.contains("Daniel Kim"))
        #expect(corpus.conversations.contains { $0.openDays >= 3 } && corpus.conversations.contains { $0.openDays == 0 })
        #expect(corpus.messages.map(\.time) == corpus.messages.map(\.time).sorted())
    }

    /// The filler texts of `corpus`, oldest first.
    private static func fillerTexts(_ corpus: Corpus) -> [String] {
        corpus.messages.filter { $0.id.raw.hasPrefix("f") }.map(\.text)
    }

    /// Mistake: a modifier's rule that differs from what its questions were written for (`mentions:me` without `@room`,
    /// `mentions:` read from the text). For the mention questions, whose grades are written by hand, the modifier admits
    /// exactly the messages graded relevant.
    @Test func theMentionModifiersAdmitWhatTheirQuestionsWereWrittenFor() async throws {
        // Arrange
        let corpus = try await SharedCorpus.corpus(.small)
        let threads = ThreadIndex(corpus)
        let questions = corpus.queries.filter { [.mentionsFilter, .mentionsMe, .timeZoneDates].contains($0.queryClass) }

        // Act
        let disagreements = questions.filter { query in
            let admitted = Set(query.grades.keys.filter { id in corpus.message(id).map { query.filter.admits($0, in: corpus, threads: threads) } ?? false })
            return admitted != query.relevant
        }.map(\.id)

        // Assert
        #expect(questions.count == 11)
        #expect(disagreements == [])
    }

    /// Mistake: the old frequent word drawn at every age, or too rarely to load the first page's bound. "trello" is in
    /// 8% to 12% of the filler messages, and every message holding it is more than a year old.
    @Test func aFrequentWordAppearsOnlyInOldMessages() async throws {
        // Arrange
        let corpus = try await SharedCorpus.corpus(.small)
        let yearAgo = corpus.now - 365 * 86_400_000

        // Act
        let holding = corpus.messages.filter { ReferenceText.foldedWords(of: $0.text).contains("trello") }
        let filler = corpus.messages.filter { $0.id.raw.hasPrefix("f") }.count
        let share = Double(holding.count) / Double(filler)

        // Assert
        #expect(share > 0.08 && share < 0.12, "share \(share)")
        #expect(holding.allSatisfy { $0.time < yearAgo })
    }

    /// Mistake: the very common word of the speed questions too rare to load the first page. It is in more than 39% of
    /// the filler messages (the engine's designer measured with a word in 39%; "the" is in about 62%).
    @Test func theCommonWordIsInAtLeastTwoMessagesInFive() async throws {
        // Arrange
        let corpus = try await SharedCorpus.corpus(.small)
        let filler = corpus.messages.filter { $0.id.raw.hasPrefix("f") }
        let common = try #require(corpus.queries.first { $0.queryClass == .commonWord }?.text)

        // Act
        let share = Double(filler.filter { ReferenceText.foldedWords(of: $0.text).contains(common) }.count) / Double(filler.count)

        // Assert
        #expect(share > 0.39 && share < 0.75, "share \(share)")
    }

    /// The planted messages of `corpus`, in order.
    private static func planted(_ corpus: Corpus) -> [Message] {
        corpus.messages.filter { $0.id.raw.hasPrefix("p") }.sorted { $0.id < $1.id }
    }
}
