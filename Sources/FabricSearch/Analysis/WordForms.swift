internal import Foundation
internal import NaturalLanguage
internal import Synchronization

/// The word forms of a text: for each word the data knows, its range in the text and its form ("searching" → "search",
/// "Häuser" → "Haus"). A word the data does not know is left out, never returned as itself
/// (search-word-forms-apple, finding 2). The system's tagger stands behind it in the app; tests use a fixed table.
package protocol WordForms: Sendable {
    /// The forms of the words of `text`, each with the word's range in `text`.
    func forms(in text: String) -> [(Range<String.Index>, String)]
    /// The forms of a query, with any available language context on the query side only.
    func queryForms(in text: String) -> [(Range<String.Index>, String)]
    /// The system build whose data gives the forms, recorded in `AnalyzerRevision`.
    var systemBuild: String { get }
}

extension WordForms {
    /// A form source without a separate query policy uses the same forms for queries and messages.
    package func queryForms(in text: String) -> [(Range<String.Index>, String)] {
        forms(in: text)
    }
}

/// Word forms from the system's tagger (`NLTagger`, the `lemma` scheme), the language chosen by the tagger itself
/// (search spec M13: the language recogniser does not run per message). Which languages give forms is the system's
/// data on this Mac at run time; on macOS 27.2 they are English, German, French, Spanish, Italian and Turkish
/// (search-word-forms-apple, finding 1). Nothing is downloaded: `requestAssets` is never called.
///
/// ```swift
/// SystemWordForms().forms(in: "searching")   // [(range of "searching", "search")]
/// ```
package struct SystemWordForms: WordForms {
    /// Only calls running at the same time need separate taggers. Allocate them on first use.
    private final class Lane: Sendable {
        private let automatic = Mutex<NLTagger?>(nil)

        func analyzeIfIdle(_ text: String) -> [(Range<String.Index>, String)]? {
            automatic.withLockIfAvailable { spare in
                let tagger = spare ?? NLTagger(tagSchemes: [.lemma])
                spare = tagger
                return SystemWordForms.forms(in: text, using: tagger)
            }
        }
    }

    /// Enough for a batch of history. A foreground query never queues behind those workers.
    private let lanes = (0..<SearchDrainShape.standard.analysisLanes).map { _ in Lane() }

    /// Preferred languages with lemma data, in the system's order.
    private let queryLanguages: [NLLanguage]

    /// The system's word forms, allowing short queries to use the person's preferred languages.
    package init(preferredLanguages: [String] = Locale.preferredLanguages) {
        var seen = Set<NLLanguage>()
        queryLanguages = preferredLanguages.compactMap { identifier in
            guard let code = Locale.Language(identifier: identifier).languageCode else {
                return nil
            }
            let language = NLLanguage(rawValue: code.identifier)
            guard seen.insert(language).inserted, NLTagger.availableTagSchemes(for: .word, language: language).contains(.lemma) else {
                return nil
            }
            return language
        }
    }

    /// This Mac's system build, whose tagger data gives the forms.
    package var systemBuild: String { Self.currentBuild }

    /// The tagger's forms of the words of `text`; a word with no form is left out.
    package func forms(in text: String) -> [(Range<String.Index>, String)] {
        guard !text.isEmpty else { return [] }
        // Initialising the lemma scheme can cost several times the analysis of a short message.
        for lane in lanes {
            if let forms = lane.analyzeIfIdle(text) {
                return forms
            }
        }
        return Self.forms(in: text, using: NLTagger(tagSchemes: [.lemma]))
    }

    /// A short query can have too little context for auto-detection. Ask the same tagger in each supported preferred
    /// language too, so it can find forms already written by the message's sentence-level analysis.
    package func queryForms(in text: String) -> [(Range<String.Index>, String)] {
        guard !text.isEmpty else { return [] }
        // Keep language overrides separate from the tagger that supplies index tokens.
        return forms(in: text) + queryLanguages.flatMap {
            Self.forms(in: text, using: NLTagger(tagSchemes: [.lemma]), language: $0)
        }
    }

    /// Release the message even when the analyser keeps the tagger for the next one.
    private static func forms(
        in text: String, using tagger: NLTagger, language: NLLanguage? = nil
    ) -> [(Range<String.Index>, String)] {
        tagger.string = text
        defer { tagger.string = nil }
        if let language {
            tagger.setLanguage(language, range: text.startIndex..<text.endIndex)
        }
        var forms: [(Range<String.Index>, String)] = []
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .lemma, options: [.omitWhitespace, .omitPunctuation]) {
            tag, range in
            if let form = tag?.rawValue, !form.isEmpty {
                forms.append((range, form))
            }
            return true
        }
        return forms
    }

    /// The build in the system's version string ("Version 27.2 (Build 26B123)" gives "26B123"), or the whole string
    /// when it has no build.
    static let currentBuild = build(in: ProcessInfo.processInfo.operatingSystemVersionString)

    /// The build named in a version string ("Version 27.2 (Build 26B123)" gives "26B123"), or the whole string.
    static func build(in version: String) -> String {
        guard let open = version.range(of: "(Build "), let close = version[open.upperBound...].firstIndex(of: ")") else {
            return version
        }
        return String(version[open.upperBound..<close])
    }
}
