internal import FabricCore
package import FabricPresentation
package import Foundation
internal import FabricStrings

/// The account status the results page shows when it covers the sidebar.
nonisolated package struct SearchAccountConnection: Equatable, Sendable {
    /// The server whose remote search is unavailable.
    package let server: String
    /// The account's ordinary status text for an already complete search.
    package let summary: String

    /// Carries the same account status into search.
    package init(server: String, summary: String) {
        self.server = server
        self.summary = summary
    }
}

/// The words of the results page (DESIGN.md 3.6.3, 3.6.6; spec S12 to S17, C4 to C10), from the strings, so the page
/// and its checks read the same text.
nonisolated package enum SearchPageWords {
    /// A kind's name.
    package static func kind(_ kind: SearchResultKind) -> String {
        switch kind {
        case .messages: L10n.searchTabMessages()
        case .files: L10n.searchTabFiles()
        case .conversations: L10n.searchTabConversations()
        case .people: L10n.searchPageKindPeople()
        }
    }

    /// The visible name and count of a category, preserving the locale's ordering.
    package static func category(_ kind: SearchResultKind, count: SearchCount?, locale: Locale) -> String {
        L10n.searchPageKindCount(kind: Self.kind(kind), count: categoryCount(count, locale: locale))
    }

    /// The digits in a category: "248", "1,000+", "…" until known.
    package static func categoryCount(_ count: SearchCount?, locale: Locale) -> String {
        switch count {
        case .none: "…"
        case .exact(let number): grouped(number, locale: locale)
        case .atLeast(let number): "\(grouped(number, locale: locale))+"
        }
    }

    /// A sort's name.
    package static func sort(_ sort: SearchPageSort) -> String {
        switch sort {
        case .relevance: L10n.searchPageSortRelevant()
        case .newest: L10n.searchPageSortNewest()
        case .oldest: L10n.searchPageSortOldest()
        }
    }

    /// The count line: "1 result", "248 results", "1,000+ results"; `nil` while not known ("Searching…").
    package static func count(_ count: SearchCount?, locale: Locale) -> String {
        switch count {
        case .none: L10n.searchPageSearching()
        case .exact(1): L10n.searchPageCountOne()
        case .exact(let number): L10n.searchPageCountMany(count: grouped(number, locale: locale))
        case .atLeast(let number): L10n.searchPageCountAtLeast(count: grouped(number, locale: locale))
        }
    }

    /// A quick toggle's words.
    package static func toggle(_ toggle: SearchQuickToggle) -> String {
        switch toggle {
        case .mentionsMe: L10n.searchPageMentionsMe()
        case .hasLink: L10n.searchPageHasLink()
        case .inThread: L10n.searchPageInThread()
        case .lastSevenDays: L10n.searchPageLastSevenDays()
        }
    }

    /// The From chip: "From", "From Ava Chen", "From 2 People".
    package static func from(_ names: [String]) -> String {
        switch names.count {
        case 0: L10n.searchPageFrom()
        case 1: L10n.searchPageFromOne(person: UserText(names[0]))
        default: L10n.searchPageFromMany(count: names.count)
        }
    }

    /// The In chip: "In", "In #design-review", "In 2 Conversations".
    package static func `in`(_ names: [String]) -> String {
        switch names.count {
        case 0: L10n.searchPageIn()
        case 1: L10n.searchPageInOne(conversation: UserText(names[0]))
        default: L10n.searchPageInMany(count: names.count)
        }
    }

    /// The coverage note's sentences, in 3.6.3's order, one each; empty when everything in scope was searched.
    package static func coverage(
        _ facts: SearchCoverageFacts, now: Date, calendar: Calendar, locale: Locale, connection: SearchAccountConnection? = nil
    ) -> [SearchCoverageSentence] {
        var sentences: [SearchCoverageSentence] = []
        var server = facts.server
        if let connection {
            let canUseOfflineCoverage: Bool = switch server {
            case .searching, .failed, .offline: true
            case .notNeeded: facts.downloading != nil || facts.indexingPercent != nil || facts.incomplete.contains { conversation in
                switch conversation.limit {
                case .searchedBack, .notDownloaded: true
                case .waitingForKeys: false
                }
            }
            case .unsupported: false
            }
            if canUseOfflineCoverage {
                sentences.append(SearchCoverageSentence(text: L10n.searchPageCoverageOffline(server: connection.server), link: nil, warns: true))
                server = .notNeeded
            } else {
                sentences.append(SearchCoverageSentence(text: connection.summary, link: nil, warns: true))
            }
        }
        if let downloading = facts.downloading {
            let text = L10n.searchPageCoverageDownloading(
                date: coverageDate(downloading.oldest, now: now, calendar: calendar, locale: locale), conversations: conversations(downloading.conversations, locale: locale))
            sentences.append(SearchCoverageSentence(text: text, link: .showConversations))
        }
        if let waiting = facts.waitingForKeys {
            sentences.append(
                SearchCoverageSentence(
                    text: L10n.searchPageCoverageWaiting(messages: messages(waiting.messages, locale: locale), conversations: conversations(waiting.conversations, locale: locale)),
                    link: facts.downloading == nil ? .showConversations : nil))
        }
        if let never = facts.neverReadable {
            sentences.append(
                SearchCoverageSentence(
                    text: L10n.searchPageCoverageNeverReadable(messages: messages(never.messages, locale: locale), conversations: conversations(never.conversations, locale: locale)), link: nil))
        }
        if facts.publicStillReading {
            sentences.append(SearchCoverageSentence(text: L10n.searchPageCoveragePublicReading(), link: nil))
        }
        if let percent = facts.indexingPercent {
            let share = (Double(percent) / 100).formatted(.percent.precision(.fractionLength(0)).locale(locale))
            sentences.append(SearchCoverageSentence(text: L10n.searchPageCoverageIndexing(share: share), link: nil))
        }
        switch server {
        case .notNeeded: break
        case .searching(let server): sentences.append(SearchCoverageSentence(text: L10n.searchPageCoverageServerSearching(server: server), link: nil, spinner: true))
        case .failed(let server):
            sentences.append(SearchCoverageSentence(text: L10n.searchPageCoverageServerFailed(server: server), link: .tryAgain, warns: true))
        case .offline(let server): sentences.append(SearchCoverageSentence(text: L10n.searchPageCoverageOffline(server: server), link: nil, warns: true))
        case .unsupported(let server, let before, let count):
            sentences.append(
                SearchCoverageSentence(
                    text: L10n.searchPageCoverageUnsupported(
                        server: server, date: coverageDate(before, now: now, calendar: calendar, locale: locale), conversations: conversations(count, locale: locale)), link: nil))
        }
        return sentences
    }

    /// An incomplete conversation's limit in the menu Show Conversations opens (C4): "Searched back to 12 March 2024",
    /// "History not downloaded", "12 messages can't be read yet".
    package static func limit(_ limit: SearchCoverageLimit, now: Date, calendar: Calendar, locale: Locale) -> String {
        switch limit {
        case .searchedBack(let date): L10n.searchPageIncompleteSearchedBack(date: coverageDate(date, now: now, calendar: calendar, locale: locale))
        case .notDownloaded: L10n.searchPageIncompleteNotDownloaded()
        case .waitingForKeys(let count): L10n.searchPageIncompleteWaiting(messages: messages(count, locale: locale))
        }
    }

    /// The quiet line at the end of the list when only the newest matches were ranked (O9; the lead's decision of
    /// 2026-11-17: above 200,000 matches): what is shown, and how to narrow it. Nil when every match was ranked.
    package static func rankedLine(_ ranked: SearchRankingBound, locale: Locale) -> String? {
        guard case .newest(let bound) = ranked else {
            return nil
        }
        return L10n.searchPageRankedLine(count: grouped(bound, locale: locale))
    }

    /// A file's second line under a result: "Shared by Sara Chen today", "… yesterday", "… on Aug 21st".
    package static func sharedBy(_ person: String, on date: Date, now: Date, style: RelativeTimeStyle) -> String {
        switch style.day(of: date, now: now) {
        case .today: L10n.searchPageSharedByToday(person: UserText(person))
        case .yesterday: L10n.searchPageSharedByYesterday(person: UserText(person))
        case .thisWeek, .thisYear, .earlier: L10n.searchPageSharedBy(person: UserText(person), date: style.resultDay(of: date, now: now))
        }
    }

    /// The note's date (C6): month and year before this year, day and month this year.
    package static func coverageDate(_ date: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .omitted, locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        if calendar.isDate(date, equalTo: now, toGranularity: .year) {
            style = style.day().month(.wide)
        } else {
            style = style.month(.wide).year()
        }
        return date.formatted(style)
    }

    /// A result card's date, beside the sender's name on every card (the owner's report of 2026-11-24): the day in
    /// `resultDay`'s words, " at ", the time in the system's 12 or 24 hour form: "Today at 12:22 PM", "Yesterday at
    /// 8:45 AM", "Jun 15th at 5:51 PM", "Jun 15th, 2025 at 5:51 PM".
    package static func cardTime(_ date: Date, now: Date, style: RelativeTimeStyle, formatter: TimeFormatter) -> String {
        let time = date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: formatter.locale, calendar: formatter.calendar, timeZone: formatter.calendar.timeZone))
        return CardTimeLabel.text(of: date, now: now, time: time, style: style)
    }

    /// The replies line's count: "1 reply", "4 replies".
    package static func replies(_ count: Int) -> String {
        count == 1 ? L10n.searchPageRepliesOne() : L10n.searchPageRepliesMany(count: count)
    }

    /// The replies line's last reply: "Last reply 3 days ago".
    package static func lastReply(_ date: Date, now: Date, locale: Locale) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.unitsStyle = .full
        formatter.dateTimeStyle = .named
        return L10n.searchPageLastReply(when: formatter.localizedString(for: date, relativeTo: now))
    }

    /// "1 message", "12 messages".
    private static func messages(_ count: Int, locale: Locale) -> String {
        count == 1 ? L10n.searchPageMessagesOne() : localizedCount(.searchPageMessagesMany, count, locale: locale)
    }

    /// "1 conversation", "3 conversations".
    private static func conversations(_ count: Int, locale: Locale) -> String {
        count == 1 ? L10n.searchPageConversationsOne() : localizedCount(.searchPageConversationsMany, count, locale: locale)
    }

    /// Preserves the translator's integer slot and plural form while displaying the page's grouped digits.
    private static func localizedCount(_ key: L10nFormat, _ count: Int, locale: Locale) -> String {
        let arguments = [L10nArgument.integer(count)]
        let template = L10nResolver.main.template(forKey: key, arguments: arguments)
        return L10nFormatter.format(template, arguments: arguments, integerText: { grouped($0, locale: locale) })
    }

    /// `number` in the locale's grouping.
    private static func grouped(_ number: Int, locale: Locale) -> String {
        number.formatted(.number.grouping(.automatic).locale(locale))
    }
}

/// One sentence of the coverage note and its link.
nonisolated package struct SearchCoverageSentence: Sendable, Hashable {
    /// The words.
    package let text: String
    /// The link after it.
    package let link: SearchCoverageLink?
    /// Whether the arc spinner leads the note in place of the shield.
    package let spinner: Bool
    /// Whether the sentence says something is out of reach or failed, so the note leads with the warning sign, never the
    /// shield and check, which reads as safe or done (N28L-4).
    package let warns: Bool

    /// A sentence of these parts.
    package init(text: String, link: SearchCoverageLink?, spinner: Bool = false, warns: Bool = false) {
        self.text = text
        self.link = link
        self.spinner = spinner
        self.warns = warns
    }
}

/// The coverage note's leading glyph.
nonisolated package enum SearchCoverageGlyph: Sendable, Hashable {
    /// The shield and check: every sentence says how far search reached, none that something is out of reach.
    case shield
    /// The warning sign: a sentence says the server is out of reach or a search failed.
    case warning

    /// The glyph of a note of `sentences`; a filter that failed while results stay warns too.
    package static func of(_ sentences: [SearchCoverageSentence], failedFilter: Bool = false) -> SearchCoverageGlyph {
        failedFilter || sentences.contains(where: \.warns) ? .warning : .shield
    }
}

/// A coverage note's link.
nonisolated package enum SearchCoverageLink: Sendable, Hashable {
    /// "Show Conversations": the popover of every incomplete conversation (C4).
    case showConversations
    /// "Try Again": the server search once more.
    case tryAgain

    /// Its words.
    package var words: String {
        switch self {
        case .showConversations: L10n.searchPageShowConversations()
        case .tryAgain: L10n.searchTryAgain()
        }
    }
}
