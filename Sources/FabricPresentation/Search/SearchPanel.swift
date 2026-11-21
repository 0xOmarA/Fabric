package import FabricCore
package import FabricOrdering
package import FabricRichText
package import Foundation

// The suggestions panel of the owner's order on search (DESIGN.md 3.6.8.2; spec statements S2 to S9,
// Q13 to Q17, M17, R12, V4): what it shows for the field's text and caret, and what choosing a row does. Everything here
// is a value computed from the field's reading (`SearchTextReading`) and what the sources answered; the view draws it and
// the field controller acts on it.

/// A modifier the panel offers (Q10 to Q13, spec 2.3), in the filter list's order (S6, Slack's "More options").
nonisolated package enum SearchPanelModifier: String, Sendable, Hashable, CaseIterable {
    /// `from:` a person.
    case from
    /// `mentions:` a person.
    case mentions
    /// `with:` a person.
    case with
    /// `in:` a conversation.
    case `in`
    /// `has:` a kind of content.
    case has
    /// `is:` a state.
    case `is`
    /// `before:` a date.
    case before
    /// `after:` a date.
    case after
    /// `on:` a date.
    case on
    /// `during:` a month or year.
    case during
    /// `type:` a kind of file.
    case type
    /// `hasmy:` a reaction of the account's.
    case hasmy

    /// The modifier named `name`, case-insensitively.
    package init?(name: String) {
        self.init(rawValue: name.lowercased())
    }

    /// Its syntax as the field holds it: `from:`.
    package var syntax: String {
        rawValue + ":"
    }

    /// What its values are.
    package var values: SearchModifierValues {
        switch self {
        case .from, .mentions, .with: .people
        case .in: .conversations
        case .before, .after, .on, .during: .dates
        case .has, .is, .type: .fixed
        case .hasmy: .none
        }
    }
}

/// The kind of values a modifier takes.
nonisolated package enum SearchModifierValues: Sendable, Hashable {
    /// People: "Me" first, then the directory's people.
    case people
    /// Conversations and spaces.
    case conversations
    /// Dates: Today, Yesterday, Last 7 Days, Last 30 Days, the last six months.
    case dates
    /// A fixed list (`has:`, `is:`, `type:`).
    case fixed
    /// None offered (`hasmy:` takes an emoji typed).
    case none
}

/// A modifier Fabric does not have (Q13, S8), said once while its clause is typed.
nonisolated package enum SearchMissingModifier: Sendable, Hashable, CaseIterable {
    /// `to:`: "Fabric has no to:. Use with: or mentions:".
    case to
    /// `is:saved`: "Fabric has no saved messages."
    case isSaved
    /// `has:star`: as `is:saved`.
    case hasStar
    /// `creator:`: "Fabric has no canvases."
    case creator
}

/// What the field's text holds at the caret, as the query language reads it (part F's parser; `SearchTextReader`).
nonisolated package enum SearchCaretPlace: Sendable, Hashable {
    /// The field holds only spaces, or nothing.
    case nothing
    /// Plain words: the caret is in or after a term, or between clauses.
    case words
    /// The clause at the caret is two or more letters that begin these modifiers' names (Q16, S6), over `range`.
    case modifierName([SearchPanelModifier], range: Range<Int>)
    /// The clause at the caret is `modifier`'s name, its colon and `value` so far (Q15, S5), over `range` (the whole
    /// clause, a leading `-` included).
    case modifierValue(SearchPanelModifier, value: String, range: Range<Int>)
    /// The clause at the caret is a modifier Fabric does not have (Q13, S8).
    case missing(SearchMissingModifier)
    /// The clause at the caret is a term ending in `*` with fewer than three letters before it (M15, S9).
    case prefixTooShort
}

/// The field's text read at the caret: where the caret is and the query's plain terms. Offsets are UTF-16, as the field
/// editor's selection is.
nonisolated package struct SearchTextReading: Sendable, Hashable, KeyedEquatable {
    /// The field's text.
    package let text: String
    /// The caret.
    package let caret: Int
    /// What is at the caret.
    package let place: SearchCaretPlace
    /// The plain terms and phrases, outside every filter and exclusion, in order.
    package let terms: [String]
    /// The term the caret ends, which matches as a word's beginning while it is typed (M16, O1), and its range.
    package let lastTerm: (text: String, range: Range<Int>)?
    /// Whether the query holds an `in:` clause.
    package let hasConversationFilter: Bool

    /// A reading of these parts.
    package init(text: String, caret: Int, place: SearchCaretPlace, terms: [String], lastTerm: (text: String, range: Range<Int>)?, hasConversationFilter: Bool) {
        self.text = text
        self.caret = caret
        self.place = place
        self.terms = terms
        self.lastTerm = lastTerm
        self.hasConversationFilter = hasConversationFilter
    }

    /// The letters, digits and marks of the plain terms: a field of one or two of them shows no filter or message rows
    /// (M17, the owner's "sometimes it would match if a letter is there").
    package var termCharacters: Int {
        terms.reduce(0) { $0 + $1.filter { $0.isLetter || $0.isNumber }.count }
    }

    /// The trimmed text.
    package var trimmed: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// What equality compares: the text, the caret and everything read from them (`KeyedEquatable` owns the operator; the
    /// last term is a tuple, so it is compared by its parts).
    package struct ReadingKey: Hashable {
        /// The field's text.
        let text: String
        /// The caret.
        let caret: Int
        /// What is at the caret.
        let place: SearchCaretPlace
        /// The plain terms.
        let terms: [String]
        /// The text of the term the caret ends.
        let lastTermText: String?
        /// The range of the term the caret ends.
        let lastTermRange: Range<Int>?
        /// Whether the query holds an `in:` clause.
        let hasConversationFilter: Bool
    }

    /// Readings are equal when their text, caret and what was read are.
    package var equalityKey: ReadingKey {
        ReadingKey(
            text: text, caret: caret, place: place, terms: terms, lastTermText: lastTerm?.text, lastTermRange: lastTerm?.range,
            hasConversationFilter: hasConversationFilter)
    }

    /// Hashes what equality compares.
    package func hash(into hasher: inout Hasher) {
        hasher.combine(text)
        hasher.combine(caret)
        hasher.combine(place)
        hasher.combine(terms)
        hasher.combine(lastTerm?.text)
        hasher.combine(lastTerm?.range)
        hasher.combine(hasConversationFilter)
    }
}

/// A person as the panel lists them.
nonisolated package struct SearchPerson: Sendable, Hashable {
    /// The user.
    package let user: UserId
    /// The name shown: a display name, or the user ID.
    package let name: String
    /// Their picture (the store's by the one picture rule, or the user directory's), which takes their default avatar's
    /// place once decoded; nil for none.
    package let photo: MxcUri?

    /// A person of these facts.
    package init(user: UserId, name: String, photo: MxcUri? = nil) {
        self.user = user
        self.name = name
        self.photo = photo
    }
}

/// A conversation as the panel lists and writes it.
nonisolated package struct SearchPanelConversation: Sendable, Hashable {
    /// The conversation's facts.
    package let conversation: SearchConversation
    /// Its address, when it has one.
    package let alias: RoomAlias?

    /// A conversation with its address.
    package init(_ conversation: SearchConversation, alias: RoomAlias?) {
        self.conversation = conversation
        self.alias = alias
    }

    /// A selected conversation keeps its ID, even when other conversations share its name.
    package var written: String {
        conversation.room.rawValue
    }
}

/// The conversation the window shows, which "In This Conversation" and "Search in #name" scope to.
nonisolated package struct SearchOpenConversation: Sendable, Hashable {
    /// The conversation.
    package let conversation: SearchPanelConversation

    /// The open `conversation`.
    package init(_ conversation: SearchPanelConversation) {
        self.conversation = conversation
    }

    /// Its clause: `in:#design-review:example.org`.
    package var clause: String {
        SearchPanelModifier.in.syntax + conversation.written
    }
}

/// A message the panel previews (S3 row 6): its sender, where it is, its time, its body's line and the words marked.
nonisolated package struct SearchMessagePreview: Sendable, Hashable {
    /// The event.
    package let event: EventId
    /// Its room.
    package let room: RoomId
    /// The sender.
    package let sender: SearchSender
    /// Where it is.
    package let context: SearchCardContext
    /// Its time, in `RelativeTimeStyle.listTime`.
    package let time: String
    /// The body's text.
    package let body: String
    /// The words marked.
    package let marks: [String]
    /// The timeline it is in.
    package let thread: ThreadSelection

    /// A preview of these facts.
    package init(
        event: EventId, room: RoomId, sender: SearchSender, context: SearchCardContext, time: String, body: String, marks: [String], thread: ThreadSelection = .main
    ) {
        self.event = event
        self.room = room
        self.sender = sender
        self.context = context
        self.time = time
        self.body = body
        self.marks = marks
        self.thread = thread
    }
}

/// A quick filter of the focused, empty panel (Q17).
nonisolated package enum SearchQuickFilter: Sendable, Hashable, CaseIterable {
    /// "In This Conversation": `in:` the open conversation; offered only while one is open.
    case inConversation
    /// "From Me": `from:me`.
    case fromMe
    /// "Mentions Me": `mentions:me`.
    case mentionsMe
    /// "Has a Link": `has:link`.
    case hasLink
    /// "In a Thread": `is:thread`.
    case inThread
    /// "More": the filter list.
    case more

    /// The clause the chip writes; nil for More, and for In This Conversation without `open`.
    package func clause(open: SearchOpenConversation?) -> String? {
        switch self {
        case .inConversation: open?.clause
        case .fromMe: "from:me"
        case .mentionsMe: "mentions:me"
        case .hasLink: "has:link"
        case .inThread: "is:thread"
        case .more: nil
        }
    }
}

/// A date the panel offers after a date modifier (S5).
nonisolated package enum SearchDateOffer: Sendable, Hashable {
    /// "Today".
    case today
    /// "Yesterday".
    case yesterday
    /// "Last 7 Days": written as `after:` the day before the seventh day back.
    case lastSevenDays
    /// "Last 30 Days".
    case lastThirtyDays
    /// A month by name.
    case month(year: Int, month: Int)
    /// A date typed in a form the language reads (`2026-10-02`, `2026-10`, `2026`), offered as typed.
    case typed(String)
}

/// A fixed value of `has:`, `is:` or `type:` (spec 2.3).
nonisolated package enum SearchFixedOffer: String, Sendable, Hashable, CaseIterable {
    /// `has:link`.
    case link
    /// `has:file`.
    case file
    /// `has:image`.
    case image
    /// `has:video`.
    case video
    /// `has:audio`.
    case audio
    /// `has:poll`.
    case poll
    /// `has:location`.
    case location
    /// `has:pin`.
    case pin
    /// `has:reaction`.
    case reaction
    /// `is:thread`.
    case thread
    /// `is:dm`.
    case dm
    /// `type:images`.
    case images
    /// `type:videos`.
    case videos
    /// `type:audio`.
    case audioFiles = "audiofiles"
    /// `type:documents`.
    case documents
    /// `type:pdfs`.
    case pdfs
    /// `type:spreadsheets`.
    case spreadsheets
    /// `type:presentations`.
    case presentations
    /// `type:archives`.
    case archives
    /// `type:code`.
    case code

    /// The values of `modifier`, in the panel's order.
    package static func values(of modifier: SearchPanelModifier) -> [SearchFixedOffer] {
        switch modifier {
        case .has: [.link, .file, .image, .video, .audio, .poll, .location, .pin, .reaction]
        case .is: [.thread, .dm]
        case .type: [.images, .videos, .audioFiles, .documents, .pdfs, .spreadsheets, .presentations, .archives, .code]
        case .from, .mentions, .with, .in, .before, .after, .on, .during, .hasmy: []
        }
    }

    /// The value as the field writes it.
    package var written: String {
        switch self {
        case .audioFiles: "audio"
        default: rawValue
        }
    }
}

/// A value offered after a modifier's colon (S5).
nonisolated package enum SearchValueOffer: Sendable, Hashable {
    /// "Me" (`from:me`).
    case me
    /// A person: the clause writes the user ID (Q10).
    case person(SearchPerson)
    /// A conversation or space (Q11).
    case conversation(SearchPanelConversation)
    /// A date.
    case date(SearchDateOffer)
    /// A fixed value.
    case fixed(SearchFixedOffer)
}

/// A one-line notice of the panel (S7, S8, S9): never selectable.
nonisolated package enum SearchPanelNotice: Sendable, Hashable {
    /// "No person named “Avva”".
    case noPerson(String)
    /// "No conversation named “desgn”".
    case noConversation(String)
    /// "Can't read the date “someday”".
    case unreadableDate(String)
    /// "“Ava” could be several people".
    case severalPeople(String)
    /// A modifier Fabric does not have.
    case missing(SearchMissingModifier)
    /// "Type at least 3 letters before *".
    case prefixTooShort
}

/// A filter the typed term names (S3 row 3): "From Ava Chen" or "In #design-review", with the clause it writes.
nonisolated package enum SearchFilterOffer: Sendable, Hashable {
    /// `from:` the person.
    case from(SearchPerson)
    /// `in:` the conversation.
    case inConversation(SearchPanelConversation)

    /// The clause it writes.
    package var clause: String {
        switch self {
        case .from(let person): SearchPanelModifier.from.syntax + person.user.rawValue
        case .inConversation(let conversation): SearchPanelModifier.in.syntax + conversation.written
        }
    }
}

/// The parsed address row (S3 row 1).
nonisolated package enum SearchAddressOffer: Sendable, Hashable {
    /// "Go to message", "Go to conversation" or "Go to profile": the text is a link (`PastedLink`).
    case openLink(PastedLink)
    /// "Open #room:server".
    case openRoom(RoomAlias)
    /// "Message @user:server".
    case message(UserId)
}

/// One selectable row of the panel.
nonisolated package enum SearchPanelRow: Sendable, Hashable {
    /// A recent search: Return or a click runs it; its `xmark` removes it.
    case recentSearch(String)
    /// A recently opened conversation.
    case recentConversation(SearchConversation)
    /// The parsed address.
    case address(SearchAddressOffer)
    /// "Search for" the query.
    case query(String)
    /// "Search in #name": the query run in the open conversation.
    case queryIn(String, SearchOpenConversation)
    /// A term turned into a filter.
    case filter(SearchFilterOffer)
    /// A matching conversation, its name's matched letters marked by `query`.
    case conversation(SearchConversation, query: String)
    /// A matching person.
    case person(SearchPerson, query: String)
    /// A message.
    case message(SearchMessagePreview)
    /// A modifier: offered while its name is begun (S6), or listed by More.
    case modifier(SearchPanelModifier)
    /// A modifier's value.
    case value(SearchPanelModifier, SearchValueOffer)
}

/// A section header of the panel.
nonisolated package enum SearchPanelHeader: Sendable, Hashable {
    /// "Recent Searches", with "Clear" trailing.
    case recentSearches
    /// "Recent Conversations".
    case recentConversations
    /// "Filters".
    case filters
    /// "Conversations".
    case conversations
    /// "People".
    case people
    /// "Messages".
    case messages
    /// "Filters" over the whole list of modifiers (More).
    case filterList
}

/// A section: an optional header, its notice and its rows.
nonisolated package struct SearchPanelSection: Sendable, Hashable {
    /// The header.
    package let header: SearchPanelHeader?
    /// A one-line notice above the rows.
    package let notice: SearchPanelNotice?
    /// The rows.
    package let rows: [SearchPanelRow]

    /// A section of these parts.
    package init(header: SearchPanelHeader?, notice: SearchPanelNotice? = nil, rows: [SearchPanelRow]) {
        self.header = header
        self.notice = notice
        self.rows = rows
    }
}

/// What the new panel shows.
nonisolated package struct SearchPanelContent: Sendable, Hashable {
    /// The quick-filter chips (S2 only).
    package let chips: [SearchQuickFilter]
    /// The sections, top to bottom.
    package let sections: [SearchPanelSection]
    /// Whether the key-hint footer shows.
    package let footer: Bool

    /// Content of these parts.
    package init(chips: [SearchQuickFilter], sections: [SearchPanelSection], footer: Bool) {
        self.chips = chips
        self.sections = sections
        self.footer = footer
    }

    /// No panel.
    package static let hidden = SearchPanelContent(chips: [], sections: [], footer: false)

    /// Whether nothing shows.
    package var isHidden: Bool {
        chips.isEmpty && sections.allSatisfy { $0.rows.isEmpty && $0.notice == nil }
    }

    /// The selectable rows, top to bottom.
    package var rows: [SearchPanelRow] {
        sections.flatMap(\.rows)
    }
}

/// What the panel reads, besides the field's reading: the sources' answers for that text.
nonisolated package struct SearchPanelInputs {
    /// The conversation the window shows, if any.
    package var open: SearchOpenConversation?
    /// Recent searches, newest first; empty when the setting is off.
    package var recentSearches: [String] = []
    /// Recently opened conversations, newest first.
    package var recentConversations: [SearchConversation] = []
    /// Conversations matching the terms, in R12's order.
    package var conversations: [SearchPanelConversation] = []
    /// People matching the terms, in R12's order.
    package var people: [SearchPerson] = []
    /// A person the last term names, for the Filters section.
    package var namedPerson: SearchPerson?
    /// A conversation the last term names, for the Filters section.
    package var namedConversation: SearchPanelConversation?
    /// Up to three message previews.
    package var messages: [SearchMessagePreview] = []
    /// At a modifier: the people or conversations its value matches, in R12's order.
    package var valuePeople: [SearchPerson] = []
    /// At a modifier: the conversations its value matches.
    package var valueConversations: [SearchPanelConversation] = []
    /// Whether the answering search engine honours mentions.
    package var supportsMentions = false
    /// Whether More's filter list is showing.
    package var showsFilterList = false
    /// Whether "Message @user:server" may be offered for a user.
    package var canMessage: (UserId) -> Bool = { _ in true }
    /// Today, which the date offers count from.
    package var now = Date(timeIntervalSince1970: 0)
    /// The calendar dates are read in.
    package var calendar = Calendar(identifier: .gregorian)

    /// Inputs naming the open conversation.
    package init(open: SearchOpenConversation? = nil) {
        self.open = open
    }
}

/// An edit the panel makes to the field: the new text and the caret after it.
nonisolated package struct SearchFieldEdit: Sendable, Hashable {
    /// The new text.
    package let text: String
    /// The caret, in UTF-16.
    package let caret: Int

    /// An edit of these parts.
    package init(text: String, caret: Int) {
        self.text = text
        self.caret = caret
    }
}

/// What choosing a row or a chip does.
nonisolated package enum SearchPanelAction: Sendable, Hashable {
    /// The text becomes `edit` and the panel stays open for it.
    case write(SearchFieldEdit)
    /// The field shows `text` and the search runs.
    case run(String)
    /// The results open for `text` with this message chosen beside them (3.6.8.5).
    case openMessage(String, SearchMessagePreview)
    /// The conversation opens.
    case openConversation(RoomId)
    /// The address opens.
    case openAddress(RoomAlias)
    /// The link opens, as a `matrix:` URI opened from another app does.
    case openLink(MatrixLink)
    /// A direct conversation with the user.
    case message(UserId)
    /// The person's profile opens (3.13).
    case openProfile(UserId)
    /// More: the filter list shows.
    case showFilterList
}

/// The rules of the new panel (DESIGN.md 3.6.8.2): what it shows for a reading and inputs, and what a choice does.
///
/// ```swift
/// let reading = SearchTextReaderStandIn().read("from:", caret: 5)
/// let content = SearchPanelRules.content(reading: reading, inputs: inputs) { _ in "" }
/// ```
nonisolated package enum SearchPanelRules {
    /// The most recent searches listed (O6, V4).
    package static let recentSearchLimit = 10
    /// The most recent conversations listed.
    package static let recentConversationLimit = 6
    /// The most conversations listed while typing.
    package static let conversationLimit = 5
    /// The most people listed while typing.
    package static let peopleLimit = 3
    /// The most messages previewed.
    package static let messageLimit = 3
    /// The most values listed after a modifier's colon.
    package static let valueLimit = 8
    /// The most closest matches under an unresolved filter (S7).
    package static let closestLimit = 5
    /// The most letters of a field that shows no filters and no messages (M17).
    package static let shortQuery = 2

    /// What the panel shows: the quick filters directly under the field in every state (Slack keeps them there while a
    /// query is typed, `search/008`; the lead's decision of 2026-11-16), then the state's sections. `label` names a value
    /// as the panel draws it, which date and fixed values are filtered by.
    package static func content(reading: SearchTextReading, inputs: SearchPanelInputs, label: (SearchValueOffer) -> String) -> SearchPanelContent {
        let state = sections(reading: reading, inputs: inputs, label: label)
        return SearchPanelContent(chips: chips(open: inputs.open, supportsMentions: inputs.supportsMentions), sections: state.sections, footer: true)
    }

    /// In This Conversation needs an open conversation. Mentions Me needs an engine that answers it.
    package static func chips(open: SearchOpenConversation?, supportsMentions: Bool = false) -> [SearchQuickFilter] {
        SearchQuickFilter.allCases.filter { chip in
            switch chip {
            case .inConversation: open != nil
            case .mentionsMe: supportsMentions
            default: true
            }
        }
    }

    /// The state's sections, below the quick filters.
    static func sections(reading: SearchTextReading, inputs: SearchPanelInputs, label: (SearchValueOffer) -> String) -> SearchPanelContent {
        if inputs.showsFilterList {
            let modifiers = offeredModifiers(SearchPanelModifier.allCases, inputs: inputs)
            return SearchPanelContent(chips: [], sections: [SearchPanelSection(header: .filterList, rows: modifiers)], footer: true)
        }
        switch reading.place {
        case .nothing:
            return focusedEmpty(inputs: inputs)
        case .modifierValue(let modifier, let value, _):
            guard modifier != .mentions || inputs.supportsMentions else {
                return .hidden
            }
            return values(of: modifier, value: value, inputs: inputs, label: label)
        case .missing(let missing):
            return SearchPanelContent(chips: [], sections: [SearchPanelSection(header: nil, notice: .missing(missing), rows: [])], footer: false)
        case .prefixTooShort:
            return SearchPanelContent(chips: [], sections: [SearchPanelSection(header: nil, notice: .prefixTooShort, rows: [])], footer: false)
        case .modifierName(let modifiers, _):
            let typing = typing(reading: reading, inputs: inputs)
            let offered = SearchPanelSection(header: nil, rows: offeredModifiers(modifiers, inputs: inputs))
            return SearchPanelContent(chips: [], sections: [offered] + typing.sections, footer: true)
        case .words:
            return typing(reading: reading, inputs: inputs)
        }
    }

    /// The requested modifiers the panel can offer as completions.
    private static func offeredModifiers(_ modifiers: [SearchPanelModifier], inputs: SearchPanelInputs) -> [SearchPanelRow] {
        modifiers.filter { $0 != .mentions || inputs.supportsMentions }.map(SearchPanelRow.modifier)
    }

    /// Focused and empty (S2): the quick filters, Recent Searches, Recent Conversations.
    static func focusedEmpty(inputs: SearchPanelInputs) -> SearchPanelContent {
        let chips = chips(open: inputs.open, supportsMentions: inputs.supportsMentions)
        var sections: [SearchPanelSection] = []
        let recents = Array(inputs.recentSearches.prefix(recentSearchLimit))
        if !recents.isEmpty {
            sections.append(SearchPanelSection(header: .recentSearches, rows: recents.map(SearchPanelRow.recentSearch)))
        }
        let conversations = inputs.recentConversations.filter { $0.membership != .other }.prefix(recentConversationLimit)
        if !conversations.isEmpty {
            sections.append(SearchPanelSection(header: .recentConversations, rows: conversations.map(SearchPanelRow.recentConversation)))
        }
        return SearchPanelContent(chips: chips, sections: sections, footer: true)
    }

    /// Typing a term (S3): the address, the query rows, Conversations, Filters, Messages, People. Filters and message
    /// previews become eligible at three letters (M17), below the conversations that can already be on screen. The
    /// homeserver can add to People after the local answer, so People goes last.
    static func typing(reading: SearchTextReading, inputs: SearchPanelInputs) -> SearchPanelContent {
        let query = reading.trimmed
        var top: [SearchPanelRow] = []
        if let address = address(of: query, canMessage: inputs.canMessage) {
            top.append(.address(address))
        }
        top.append(.query(query))
        if let open = inputs.open, !reading.hasConversationFilter {
            top.append(.queryIn(query, open))
        }
        var sections = [SearchPanelSection(header: nil, rows: top)]
        let terms = reading.terms.joined(separator: " ")
        let conversations = inputs.conversations.filter { $0.conversation.membership != .other }.prefix(conversationLimit)
        if !conversations.isEmpty {
            sections.append(SearchPanelSection(header: .conversations, rows: conversations.map { .conversation($0.conversation, query: terms) }))
        }
        let short = reading.termCharacters <= shortQuery
        if !short {
            var filters: [SearchPanelRow] = []
            if let person = inputs.namedPerson {
                filters.append(.filter(.from(person)))
            }
            if let conversation = inputs.namedConversation {
                filters.append(.filter(.inConversation(conversation)))
            }
            if !filters.isEmpty {
                sections.append(SearchPanelSection(header: .filters, rows: filters))
            }
        }
        if !short {
            let messages = inputs.messages.prefix(messageLimit)
            if !messages.isEmpty {
                sections.append(SearchPanelSection(header: .messages, rows: messages.map(SearchPanelRow.message)))
            }
        }
        let people = inputs.people.prefix(peopleLimit)
        if !people.isEmpty {
            sections.append(SearchPanelSection(header: .people, rows: people.map { .person($0, query: terms) }))
        }
        let recents = inputs.recentSearches.prefix(recentSearchLimit).filter { beginsAWord(of: $0, with: query) }
        if !recents.isEmpty {
            sections.append(SearchPanelSection(header: .recentSearches, rows: recents.map(SearchPanelRow.recentSearch)))
        }
        return SearchPanelContent(chips: [], sections: sections, footer: true)
    }

    /// At a modifier (S5): its values only, up to eight, filtered by `value`; an unresolved value says so (S7).
    static func values(of modifier: SearchPanelModifier, value: String, inputs: SearchPanelInputs, label: (SearchValueOffer) -> String) -> SearchPanelContent {
        let typed = value.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”"))
        var offers: [SearchValueOffer] = []
        var notice: SearchPanelNotice?
        switch modifier.values {
        case .people:
            let me = typed.isEmpty || beginsAWord(of: label(.me), with: typed) || "me".hasPrefix(fold(typed))
            offers = (me ? [.me] : []) + inputs.valuePeople.map(SearchValueOffer.person)
            if !typed.isEmpty {
                let exact = inputs.valuePeople.filter { fold($0.name) == fold(typed) }
                if offers.isEmpty {
                    notice = .noPerson(typed)
                } else if exact.count > 1 {
                    notice = .severalPeople(typed)
                }
            }
        case .conversations:
            offers = inputs.valueConversations.filter { $0.conversation.membership != .other }.map(SearchValueOffer.conversation)
            if !typed.isEmpty, offers.isEmpty {
                notice = .noConversation(typed)
            }
        case .dates:
            let all = dateOffers(now: inputs.now, calendar: inputs.calendar).map(SearchValueOffer.date)
            offers = typed.isEmpty ? all : all.filter { beginsAWord(of: label($0), with: typed) }
            if !typed.isEmpty, offers.isEmpty {
                if readsAsDate(typed) {
                    offers = [.date(.typed(typed))]
                } else {
                    notice = .unreadableDate(typed)
                }
            }
        case .fixed:
            let all = SearchFixedOffer.values(of: modifier).map(SearchValueOffer.fixed)
            offers = typed.isEmpty ? all : all.filter { beginsAWord(of: label($0), with: typed) || $0.fixedWritten?.hasPrefix(fold(typed)) == true }
        case .none:
            offers = []
        }
        let limit = notice == nil ? valueLimit : closestLimit
        let rows = offers.prefix(limit).map { SearchPanelRow.value(modifier, $0) }
        guard !rows.isEmpty || notice != nil else {
            return .hidden
        }
        return SearchPanelContent(chips: [], sections: [SearchPanelSection(header: nil, notice: notice, rows: rows)], footer: true)
    }

    /// The dates offered: Today, Yesterday, Last 7 Days, Last 30 Days and the last six months, this one first.
    package static func dateOffers(now: Date, calendar: Calendar) -> [SearchDateOffer] {
        var offers: [SearchDateOffer] = [.today, .yesterday, .lastSevenDays, .lastThirtyDays]
        let components = calendar.dateComponents([.year, .month], from: now)
        guard let year = components.year, let month = components.month else {
            return offers
        }
        for back in 0..<6 {
            let index = year * 12 + (month - 1) - back
            offers.append(.month(year: index / 12, month: index % 12 + 1))
        }
        return offers
    }

    /// Whether `text` is a date the language reads by its digits: `2026`, `2026-10` or `2026-10-02`.
    static func readsAsDate(_ text: String) -> Bool {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count), parts[0].count == 4 else {
            return false
        }
        return parts.allSatisfy { !$0.isEmpty && $0.count <= 4 && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }
    }

    /// The address row of `text` (3.6.8.2 row 1): a pasted link first, then a room address or a user ID. A text longer
    /// than any link (`PastedLink.maximumLength`) offers none, and is not read.
    package static func address(of text: String, canMessage: (UserId) -> Bool) -> SearchAddressOffer? {
        guard !PastedLink.isTooLong(text), text.contains(":"), !text.contains(where: \.isWhitespace) else {
            return nil
        }
        if let link = PastedLink(text) {
            return .openLink(link)
        }
        if text.hasPrefix("#"), let alias = try? RoomAlias(text) {
            return .openRoom(alias)
        }
        if text.hasPrefix("@"), let user = try? UserId(text), canMessage(user) {
            return .message(user)
        }
        return nil
    }

    // MARK: Choosing

    /// What choosing `row` does for `reading`.
    package static func action(of row: SearchPanelRow, reading: SearchTextReading, now: Date, calendar: Calendar) -> SearchPanelAction {
        switch row {
        case .recentSearch(let query): return .run(query)
        case .recentConversation(let conversation): return .openConversation(conversation.room)
        case .conversation(let conversation, _): return .openConversation(conversation.room)
        case .address(.openRoom(let alias)): return .openAddress(alias)
        case .address(.openLink(let link)): return .openLink(link.link)
        case .address(.message(let user)): return .message(user)
        case .query: return .run(reading.trimmed)
        case .queryIn(let query, let open): return .run(open.clause + " " + query)
        case .person(let person, _): return .openProfile(person.user)
        case .message(let preview): return .openMessage(reading.trimmed, preview)
        case .filter(let offer):
            let range = reading.lastTerm?.range ?? (utf16Count(reading.text)..<utf16Count(reading.text))
            return .write(replacing(range, in: reading.text, with: offer.clause, spaced: true))
        case .modifier(let modifier):
            let range: Range<Int> =
                if case .modifierName(_, let range) = reading.place { range } else { appendRange(in: reading) }
            return .write(replacing(range, in: reading.text, with: modifier.syntax, spaced: false))
        case .value(let modifier, let offer):
            let range: Range<Int> =
                if case .modifierValue(_, _, let range) = reading.place { range } else { appendRange(in: reading) }
            let negated = slice(reading.text, range).hasPrefix("-")
            let clause = (negated ? "-" : "") + Self.clause(of: offer, after: modifier, now: now, calendar: calendar)
            return .write(replacing(range, in: reading.text, with: clause, spaced: true))
        }
    }

    /// What choosing quick filter `chip` does: More shows the filter list; any other writes its clause at the end of the
    /// text, the panel staying open (Q17).
    package static func action(of chip: SearchQuickFilter, reading: SearchTextReading, open: SearchOpenConversation?) -> SearchPanelAction? {
        guard chip != .more else {
            return .showFilterList
        }
        guard let clause = chip.clause(open: open) else {
            return nil
        }
        return .write(replacing(appendRange(in: reading), in: reading.text, with: clause, spaced: true))
    }

    /// Whether Tab completes `row`: a modifier, a value, or a term turned into a filter.
    package static func completes(_ row: SearchPanelRow) -> Bool {
        switch row {
        case .modifier, .value, .filter: true
        case .recentSearch, .recentConversation, .address, .query, .queryIn, .conversation, .person, .message: false
        }
    }

    /// The clause `offer` writes after `modifier` (Q10 to Q12, O2).
    package static func clause(of offer: SearchValueOffer, after modifier: SearchPanelModifier, now: Date, calendar: Calendar) -> String {
        switch offer {
        case .me: return modifier.syntax + "me"
        case .person(let person): return modifier.syntax + person.user.rawValue
        case .conversation(let conversation): return modifier.syntax + conversation.written
        case .fixed(let value): return modifier.syntax + value.written
        case .date(let date):
            switch date {
            case .today: return modifier.syntax + "today"
            case .yesterday: return modifier.syntax + "yesterday"
            case .lastSevenDays: return "after:" + day(back: 7, from: now, calendar: calendar)
            case .lastThirtyDays: return "after:" + day(back: 30, from: now, calendar: calendar)
            case .month(let year, let month):
                let name = modifier == .on ? SearchPanelModifier.during : modifier
                return name.syntax + padded(year, 4) + "-" + padded(month, 2)
            case .typed(let text): return modifier.syntax + text
            }
        }
    }

    /// The day `back` days before `now`, as `2026-11-09`.
    static func day(back: Int, from now: Date, calendar: Calendar) -> String {
        let date = calendar.date(byAdding: .day, value: -back, to: now) ?? now
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return padded(parts.year ?? 0, 4) + "-" + padded(parts.month ?? 0, 2) + "-" + padded(parts.day ?? 0, 2)
    }

    /// `number` written with at least `digits` digits.
    static func padded(_ number: Int, _ digits: Int) -> String {
        let written = String(number)
        return String(repeating: "0", count: max(digits - written.count, 0)) + written
    }

    /// `text` with `range` replaced by `clause`, a space after it when `spaced` (and none doubled), the caret after
    /// both; a space before it when the text before does not end in one.
    package static func replacing(_ range: Range<Int>, in text: String, with clause: String, spaced: Bool) -> SearchFieldEdit {
        let string = text as NSString
        let lower = min(max(range.lowerBound, 0), string.length)
        let upper = min(max(range.upperBound, lower), string.length)
        let before = string.substring(to: lower)
        var after = string.substring(from: upper)
        let lead = before.isEmpty || before.last?.isWhitespace == true ? "" : " "
        if spaced, after.first?.isWhitespace == true {
            after.removeFirst()
        }
        let inserted = lead + clause + (spaced ? " " : "")
        let caret = (before as NSString).length + (inserted as NSString).length
        return SearchFieldEdit(text: before + inserted + after, caret: caret)
    }

    /// Where a clause chosen with no clause at the caret goes: the end of the text.
    static func appendRange(in reading: SearchTextReading) -> Range<Int> {
        let length = utf16Count(reading.text)
        return length..<length
    }

    /// The UTF-16 length of `text`.
    static func utf16Count(_ text: String) -> Int {
        (text as NSString).length
    }

    /// The UTF-16 `range` of `text`.
    static func slice(_ text: String, _ range: Range<Int>) -> String {
        let string = text as NSString
        let lower = min(range.lowerBound, string.length)
        let upper = min(range.upperBound, string.length)
        return string.substring(with: NSRange(location: lower, length: upper - lower))
    }

    /// `text` folded for matching: case and accents do not matter.
    package static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// Whether a word of `name` begins with `typed`, or the name does (M26's name rule, the first letter on).
    package static func beginsAWord(of name: String, with typed: String) -> Bool {
        let folded = fold(typed)
        guard !folded.isEmpty else {
            return true
        }
        let words = fold(name).split { !$0.isLetter && !$0.isNumber }
        return fold(name).hasPrefix(folded) || words.contains { $0.hasPrefix(folded) }
    }
}

extension SearchValueOffer {
    /// The written value of a fixed offer.
    nonisolated fileprivate var fixedWritten: String? {
        if case .fixed(let value) = self { value.written } else { nil }
    }
}
