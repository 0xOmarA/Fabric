import FabricTestSearchQuality
import Foundation

/// The corpora of the test process: the 10,000-message corpus every run uses, and the larger ones only when asked.
/// Each static task starts on first access and shares the result, including any failure.
enum SharedCorpus {
    /// The 10,000-message corpus of the default seed.
    static let small = Task { try CorpusGenerator.make(size: .small) }
    /// The planted messages alone, without filler: every trap of every question, for the checks that need no filler.
    static let planted = Task { try CorpusGenerator.make(messageCount: 0) }
    /// The 100,000-message corpus.
    static let medium = Task { try CorpusGenerator.make(size: .medium) }
    /// The 1,000,000-message corpus.
    static let large = Task { try CorpusGenerator.make(size: .large) }

    /// The corpus of `size`.
    static func corpus(_ size: CorpusSize) async throws -> Corpus {
        switch size {
        case .small: try await small.value
        case .medium: try await medium.value
        case .large: try await large.value
        }
    }

    /// The larger sizes this run asked for with `FABRIC_SEARCH_YARDSTICK_SIZES` (`100k`, `1m` or `100k,1m`): the
    /// lead's check runs 100,000, and 1,000,000 runs only on request.
    static let requestedLargeSizes: [CorpusSize] = {
        let asked = (ProcessInfo.processInfo.environment["FABRIC_SEARCH_YARDSTICK_SIZES"] ?? "").split(separator: ",").map(String.init)
        return [CorpusSize.medium, .large].filter { asked.contains($0.description) }
    }()
}
