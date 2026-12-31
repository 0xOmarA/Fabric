package import Foundation
internal import FabricRichText
internal import FabricCore

/// UTF-16 selection and reading line, saved inside the same sealed value as their draft.
nonisolated package struct DraftEditingPosition: Equatable, Sendable {
    let selection: NSRange
    let firstCharacter: Int
    let lineOffset: Double

    // Sending trims outer blank lines. A draft needs those lines and the final
    // paragraph's style, which has no character to carry it in the saved HTML.
    var leading = 0
    var trailing = 0
    var lastParagraph: ComposerParagraph?

    /// Start offsets in the saved body where an address occupied editable text instead of a single chip.
    var typedAddresses: Set<Int> = []

    /// Only the base names live in the account-sealed draft. A name grants no access to
    /// a file, and is never part of an outgoing message.
    var fileNames: [String] = []

    /// The question lives in the document. Choices can be written before the first word of the question.
    var poll: ComposerPollDraft?
    struct Answer: Equatable, Sendable {
        let index: Int
        let selection: NSRange
    }
    var answer: Answer?
    /// Unsent messages stay in local editing state, outside the outgoing document.
    var earlier: EarlierMessage?
    var needsReview = false
    var hasContent: Bool { poll != nil || !fileNames.isEmpty || earlier != nil }

    func keeping(_ earlier: EarlierMessage?) -> Self {
        var saved = self
        saved.earlier = earlier
        return saved
    }


    package static func including(_ names: [String], poll: ComposerPollDraft? = nil, in position: Self? = nil) -> Self? {
        guard !names.isEmpty || poll != nil || position != nil else { return nil }
        var saved = position ?? Self(selection: NSRange(location: 0, length: 0), firstCharacter: 0, lineOffset: 0)
        saved.fileNames = names
        saved.poll = poll
        if poll == nil { saved.answer = nil }
        return saved
    }

    private var marker: String {
        switch lastParagraph?.block {
        case .none: "plain"
        case .quote: lastParagraph?.keepsEmptyQuoteLine == true ? "explicit" : "quote"
        case .bulletedItem: "bullet"
        case .numberedItem(let start): "n\(start.value)"
        case .codeBlock(.unspecified): "code"
        case .codeBlock(.named(let name)): "code.\(Data(name.rawValue.utf8).base64EncodedString())"
        case .heading(let level): "h\(level.rawValue)"
        case .divider: "divider"
        }
    }

    private static func block(_ marker: Substring) -> ComposerBlock? {
        switch marker {
        case "quote", "explicit": return .quote
        case "bullet": return .bulletedItem
        case "code": return .codeBlock(.unspecified)
        case "divider": return .divider
        default:
            if marker.first == "n", let n = Int(marker.dropFirst()), let start = try? ListStart(n) { return .numberedItem(start) }
            if marker.first == "h", let n = Int(marker.dropFirst()), let level = HeadingLevel(rawValue: n) { return .heading(level) }
            if marker.hasPrefix("code."), let bytes = Data(base64Encoded: String(marker.dropFirst(5))),
               let name = try? CodeLanguageName(String(decoding: bytes, as: UTF8.self)) { return .codeBlock(.named(name)) }
            return nil
        }
    }

    private static let prefix = "<!--fabric-draft-position "
    private static let filesPrefix = "<!--fabric-draft-files "
    private static let addressesPrefix = "<!--fabric-draft-addresses "
    private static let pollPrefix = "<!--fabric-draft-poll "
    private static let reviewPrefix = "<!--fabric-draft-review"
    fileprivate static let earlierPrefix = "<!--fabric-earlier-draft "
    private static let answerPrefix = "<!--fabric-draft-answer "
    var header: String {
        // Separate comments keep the existing selection header and HTML readable on older builds.
        var result = editingHeader
        if !fileNames.isEmpty {
            let names = Data(fileNames.joined(separator: "\0").utf8).base64EncodedString()
            result += Self.filesPrefix + names + "-->"
        }
        if !typedAddresses.isEmpty {
            result += Self.addressesPrefix + typedAddresses.sorted().map(String.init).joined(separator: ",") + "-->"
        }
        if let poll {
            result += Self.pollPrefix + poll.storedFields + "-->"
            if let answer {
                result += Self.answerPrefix + "\(answer.index) \(answer.selection.location) \(answer.selection.length)-->"
            }
        }
        if needsReview { result += Self.reviewPrefix + "-->" }
        for entry in earlier?.entries ?? [] {
            result += Self.earlierPrefix + entry.revealForDisplay() + "-->"
        }
        return result
    }

    private var editingHeader: String {
        let base = "\(Self.prefix)\(selection.location) \(selection.length) \(firstCharacter) \(lineOffset)"
        guard leading > 0 || trailing > 0 else { return base + "-->" }
        return "\(base) \(leading) \(trailing) \(marker) \(lastParagraph?.depth ?? 0) \(lastParagraph?.quoted == true ? 1 : 0)-->"
    }

    static func unpack(_ value: String) -> (String, Self?) {
        guard value.hasPrefix(prefix), let boundary = value.prefix(180).range(of: "-->") else { return (value, nil) }
        let values = value[value.index(value.startIndex, offsetBy: prefix.count)..<boundary.lowerBound].split(separator: " ")
        var html = value[boundary.upperBound...]
        guard values.count == 4 || values.count == 9, let location = Int(values[0]), let length = Int(values[1]), let first = Int(values[2]),
              let offset = Double(values[3]), location >= 0, length >= 0, first >= 0, offset.isFinite else { return (String(html), nil) }
        var result = Self(selection: NSRange(location: location, length: length), firstCharacter: first, lineOffset: offset)
        if values.count == 9, let leading = Int(values[4]), let trailing = Int(values[5]), let depth = Int(values[7]),
           (0...65536).contains(leading), (0...65536 - leading).contains(trailing) {
            result.leading = leading
            result.trailing = trailing
            if let block = block(values[6]) {
                result.lastParagraph = ComposerParagraph(block, depth: depth, quoted: values[8] == "1", keepsEmptyQuoteLine: values[6] == "explicit")
            }
        }
        func take(_ prefix: String) -> Substring? {
            guard html.hasPrefix(prefix), let end = html.range(of: "-->") else { return nil }
            let content = html[..<end.lowerBound].dropFirst(prefix.count)
            html = html[end.upperBound...]
            return content
        }
        if let encoded = take(filesPrefix), let data = Data(base64Encoded: String(encoded)) {
            result.fileNames = String(decoding: data, as: UTF8.self).components(separatedBy: "\0")
        }
        if let offsets = take(addressesPrefix) {
            result.typedAddresses = Set(offsets.split(separator: ",").compactMap { Int($0) })
        }
        if let fields = take(pollPrefix) {
            // Never present a saved poll as a sendable plain message on an unknown options format.
            let poll = ComposerPollDraft(storedFields: fields) ?? ComposerPollDraft()
            result.poll = poll
            if let parts = take(answerPrefix)?.split(separator: " "), parts.count == 3,
               let index = Int(parts[0]), poll.choices.indices.contains(index),
               let start = Int(parts[1]), let length = Int(parts[2]), start >= 0, length >= 0,
               start <= poll.choices[index].utf16.count, length <= poll.choices[index].utf16.count - start {
                result.answer = Answer(index: index, selection: NSRange(location: start, length: length))
            }
        }
        result.needsReview = take(reviewPrefix) != nil
        var notes: [UserText] = []
        while let words = take(earlierPrefix) { notes.append(UserText(String(words))) }
        if !notes.isEmpty { result.earlier = EarlierMessage(entries: notes) }
        return (String(html), result)
    }
}

/// Newest first. Repeat the existing entry inside the same sealed row so a
/// new interruption never re-encodes all the older drafts inside another one.
nonisolated struct EarlierMessage: Equatable, Sendable {
    fileprivate let entries: [UserText]
    var count: Int { entries.count }

    init?(_ document: RichDocument, position: DraftEditingPosition?) {
        let active = position?.keeping(nil)
        guard !document.blocks.isEmpty || active?.hasContent == true, active?.needsReview != true else { return nil }
        let html = (active?.header ?? "") + HTMLSerializer.draft(document)
        let value = Data(html.utf8).base64EncodedString()
        let older = position?.earlier?.entries ?? []
        let overhead = DraftEditingPosition.earlierPrefix.utf8.count + "-->".utf8.count
        let size = older.reduce(value.utf8.count) { $0 + $1.revealForDisplay().utf8.count + overhead }
        guard size < ComposerLimits.draftCap / 2 else { return nil }
        entries = [UserText(value)] + older
    }

    fileprivate init(entries: [UserText]) { self.entries = entries }

    /// A newer note can sit above a file without gaining access to it.
    func includes(_ earlier: Self) -> Bool {
        entries.suffix(earlier.count).elementsEqual(earlier.entries)
    }

    /// Read just the chosen message, without decoding any other draft into its editor.
    func entry(at index: Int) -> (document: RichDocument, position: DraftEditingPosition?)? {
        guard entries.indices.contains(index), let bytes = Data(base64Encoded: entries[index].revealForDisplay()),
              let text = String(data: bytes, encoding: .utf8) else { return nil }
        let (body, position) = DraftEditingPosition.unpack(text)
        guard position?.earlier == nil else { return nil }
        return (RichContent.draft(html: body), position)
    }

    func removing(_ index: Int) -> Self? {
        removing(IndexSet(integer: index))
    }

    func removing(_ indices: IndexSet) -> Self? {
        guard !indices.isEmpty else { return self }
        let rest = entries.enumerated().compactMap { indices.contains($0.offset) ? nil : $0.element }
        return rest.isEmpty ? nil : Self(entries: rest)
    }

    func read() -> (document: RichDocument, position: DraftEditingPosition?)? {
        guard let first = entry(at: 0) else { return nil }
        return (first.document, removing(0)?.appending(to: first.position) ?? first.position)
    }

    func appending(to position: DraftEditingPosition?) -> DraftEditingPosition {
        (position ?? DraftEditingPosition(selection: NSRange(location: 0, length: 0), firstCharacter: 0, lineOffset: 0)).keeping(self)
    }
}

package typealias PositionedDraftRead = (read: DraftRead, position: DraftEditingPosition?)
