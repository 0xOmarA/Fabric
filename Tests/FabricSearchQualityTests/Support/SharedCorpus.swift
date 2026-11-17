import FabricTestSearchQuality
import Foundation

/// A value one test process builds once, for the first test that asks, and every later test reuses (the corpora, and
/// each engine's run over them). A failed build is kept: every test that needs it fails with the same error.
actor ProcessOnce<Value: Sendable> {
    /// The build.
    private let build: @Sendable () async throws -> Value
    /// The build once started.
    private var started: Task<Value, any Error>?

    /// A value that `build` makes on first request.
    init(_ build: @escaping @Sendable () async throws -> Value) {
        self.build = build
    }

    /// The value, built by the first request.
    func value() async throws -> Value {
        if let started {
            return try await started.value
        }
        let task = Task { try await build() }
        started = task
        return try await task.value
    }
}

/// The corpora of the test process: the 10,000-message corpus every run uses, and the larger ones only when asked.
enum SharedCorpus {
    /// The 10,000-message corpus of the default seed.
    static let small = ProcessOnce { try CorpusGenerator.make(size: .small) }
    /// The planted messages alone, without filler: every trap of every question, for the checks that need no filler.
    static let planted = ProcessOnce { try CorpusGenerator.make(messageCount: 0) }
    /// The 100,000-message corpus.
    static let medium = ProcessOnce { try CorpusGenerator.make(size: .medium) }
    /// The 1,000,000-message corpus.
    static let large = ProcessOnce { try CorpusGenerator.make(size: .large) }

    /// The corpus of `size`.
    static func corpus(_ size: CorpusSize) async throws -> Corpus {
        switch size {
        case .small: try await small.value()
        case .medium: try await medium.value()
        case .large: try await large.value()
        }
    }

    /// The larger sizes this run asked for with `FABRIC_SEARCH_YARDSTICK_SIZES` (`100k`, `1m` or `100k,1m`): the
    /// lead's check runs 100,000, and 1,000,000 runs only on request.
    static let requestedLargeSizes: [CorpusSize] = {
        let asked = (ProcessInfo.processInfo.environment["FABRIC_SEARCH_YARDSTICK_SIZES"] ?? "").split(separator: ",").map(String.init)
        return [CorpusSize.medium, .large].filter { asked.contains($0.description) }
    }()
}
