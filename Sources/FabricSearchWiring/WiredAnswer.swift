internal import FabricCore
internal import FabricSearch
internal import FabricSearchEngine

/// The reader's answers in the seam's terms (`docs/research/search-spec-proposal.md#the-search-engine-contract`).
enum WiredAnswer {
    /// The cap a total is counted up to ("1,000+").
    static let countCap = 1_000

    /// The reader's `page` as the seam's answer, in the order asked (the reader honours every sort).
    static func answer(_ page: RankedPage, coverage: SearchCoverageReport, sort: SearchSort, moment: MessagePageMoment) -> MessagePageAnswer {
        MessagePageAnswer(
            answeredBy: .searchFile, sort: sort, hits: page.hits.map { hit(of: $0, sort: sort) },
            next: page.next.map { MessagePageCursor(engine: .searchFile, snapshot: moment, token: WiredCursor.encode($0)) }, snapshot: moment,
            ranked: page.ranked, coverage: coverage, withheld: page.refused.count,
            work: MessagePageWork(statementSteps: page.work.statementSteps, pageRequests: page.work.pageRequests, matchesExamined: page.work.matchesScored))
    }

    /// One ranked hit as the seam's hit: its record's facts, its graded spans, and what the account store said of it.
    static func hit(of hit: RankedHit, sort: SearchSort) -> MessagePageHit {
        let record = hit.record
        let conversation: MessageHitStanding.Conversation =
            switch hit.standing.conversation {
            case .joined: .joined
            case .left: .left
            case .notJoined: .notJoined
            }
        let event: MessageHitStanding.Event =
            switch hit.standing.event {
            case .held: .held
            case .evicted: .evicted
            }
        return MessagePageHit(
            event: record.event, room: record.room, sender: record.sender, threadRoot: record.threadRoot, kinds: record.kinds, text: record.text,
            key: record.key, score: sort == .relevance ? hit.score : nil, marks: .spans(hit.matches),
            standing: MessageHitStanding(conversation: conversation, event: event), olderMention: hit.olderMention)
    }

    /// The reader's counts and total as the seam's counts.
    static func counts(_ counts: SearchCounts, total: SearchTotal) -> MessagePageCounts {
        var conversations: [RoomId: Int] = [:]
        var senders: [UserId: Int] = [:]
        for (facet, count) in counts.counts {
            switch facet {
            case .conversation(let room): conversations[room, default: 0] += count
            case .sender(let user): senders[user, default: 0] += count
            }
        }
        return MessagePageCounts(conversations: conversations, senders: senders, total: total.count, exact: total.exact)
    }

    /// The clause or shape a query's gap names, as the consumer shows it (Q6).
    static func unsupported(_ gap: SearchQueryGap) -> SearchUnsupported {
        switch gap {
        case .exclusionInsideOr: .exclusionInsideOr
        case .dateInsideOr: .dateInsideOr
        case .excludedDateRange: .excludedDateRange
        case .nothingToMatch: .nothingToMatch
        case .notInIndex(let test):
            switch test {
            case .mentions: .mentions
            case .reaction: .emojiReaction
            case .fileType: .typeFilter
            case .has(.video): .hasVideo
            case .has(.audio): .hasAudio
            case .has(.poll): .hasPoll
            case .has(.location): .hasLocation
            case .term, .phrase, .sender, .with, .conversation, .time, .has, .inThread, .inDirectConversation: .nothingToMatch
            }
        }
    }
}

/// The reader's continuation as a cursor's bytes: a tag, then its numbers big-endian.
enum WiredCursor {
    /// The bytes of `cursor`.
    static func encode(_ cursor: EngineCursor) -> [UInt8] {
        switch cursor {
        case .afterKey(let key):
            return [0] + bytes(key.after.rawValue) + bytes(key.asOf)
        case .ranked(let ranked):
            return [1] + bytes(ranked.rankedAt) + ranked.shown.flatMap { bytes($0.rawValue) }
        }
    }

    /// The cursor of `token`; nil for bytes this wiring did not write.
    static func decode(_ token: [UInt8]) -> EngineCursor? {
        guard let tag = token.first else {
            return nil
        }
        let numbers = Array(token.dropFirst())
        guard numbers.count % 8 == 0 else {
            return nil
        }
        let values = stride(from: 0, to: numbers.count, by: 8).map { start in
            Int64(bitPattern: numbers[start..<start + 8].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) })
        }
        switch (tag, values.count) {
        case (0, 2):
            return .afterKey(KeyCursor(after: SearchDocKey(rawValue: values[0]), asOf: values[1]))
        case (1, 1...):
            return .ranked(RankedCursor(rankedAt: values[0], shown: values.dropFirst().map(SearchDocKey.init(rawValue:))))
        default:
            return nil
        }
    }

    /// `value` big-endian.
    static func bytes(_ value: Int64) -> [UInt8] {
        let bits = UInt64(bitPattern: value)
        return (0..<8).map { UInt8(truncatingIfNeeded: bits >> (56 - 8 * $0)) }
    }
}
