internal import FabricCore
internal import Synchronization

/// Pick an index for the first page. If coverage changes while a list is open, its cursor still belongs
/// to the original index. A newer query can supersede either index while the page is in flight.
final class GatedPager: MessageSearchPaging {
    let fallback: BlindIndexPager
    let file: any SearchFileSearch
    private let newest = Mutex<UInt64?>(nil)

    init(fallback: BlindIndexPager, file: any SearchFileSearch) {
        self.fallback = fallback
        self.file = file
    }

    private func engine(for request: MessagePageRequest) async -> SearchEngineChoice {
        if !SearchAbilities.todaysIndex.honours(request), await file.answers { return .searchFile }
        return await file.covers(request.scope, visible: request.visible) ? .searchFile : .blindIndex
    }

    func page(_ request: MessagePageRequest) async throws(SearchFailure) -> MessagePageOutcome {
        let current = newest.withLock { sequence in
            if let sequence, sequence > request.sequence { return false }
            sequence = request.sequence
            return true
        }
        guard current else {
            return .superseded
        }
        let engine: SearchEngineChoice
        if let after = request.after {
            engine = after.engine
        } else {
            engine = await self.engine(for: request)
        }
        let outcome =
            switch engine {
            case .blindIndex: try await fallback.page(request)
            case .searchFile: try await file.page(request)
            }
        return newest.withLock({ $0 == request.sequence }) ? outcome : .superseded
    }

    /// The counts from the engine a first page of `request` would be answered by.
    func counts(_ request: MessagePageRequest) async throws(SearchFailure) -> MessagePageCounts? {
        switch await self.engine(for: request) {
        case .blindIndex: try await fallback.counts(request)
        case .searchFile: try await file.counts(request)
        }
    }
}
