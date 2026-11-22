internal import FabricCore
internal import Synchronization

/// The account's message search while the search file is chosen (`docs/research/search-spec-proposal.md#the-search-engine-contract`,
/// `docs/research/search-spec-proposal.md#the-search-engine-contract`): each query is answered by the search file once every
/// conversation of its scope that the asker may see is moved, and by today's engine until then. The open conversation
/// is moved first, so a search inside it turns first; an account-wide search turns when the whole account is moved.
///
/// The lead's conditions of 2026-11-17 hold by construction here, and `SearchGateTests` proves each:
/// - one list never mixes the engines: a query's engine is decided at its first page, and every later page goes to
///   the engine its cursor names, whatever the gate says by then;
/// - a list that is open when its scope turns does not change: the gate publishes nothing and runs no query again;
///   only the next search asks the file;
/// - nothing here names an engine to the person: `answeredBy` is for tests and logs (the window never reads it,
///   `SearchSeamGuardTests`);
/// - each answer carries the coverage of the engine that answered it, unchanged, so the coverage note is true of it.
///
/// A first page that asks what today's engine cannot honour (a filter, an order other than newest, `OR`, an exclusion,
/// a beginning) goes to the search file as soon as the file answers at all, before it covers the scope, and the file
/// is what the window and the tool are told they may offer from then on: today's engine honours none of it, and one
/// conversation with a coverage gap kept the whole account from turning, so the results page offered no filter but In
/// for good (the owner's report 11 of 2026-11-22). That answer carries the file's coverage, so its note says what the
/// file does not hold yet.
///
/// Today's window (`view()`) keeps today's engine until it reads `pager()`.
struct GatedMessageSearch: AccountMessageSearch {
    /// Today's engine.
    let today: BlindIndexMessageSearch
    /// The search file's engine.
    let file: any SearchFileSearch

    /// The search file once it covers the whole account.
    var answering: SearchEngineChoice {
        get async {
            await answering(.account, visible: .everything)
        }
    }

    /// The search file once it covers `scope` as `visible` lets the asker see it.
    func answering(_ scope: SearchScope, visible: SearchVisibility) async -> SearchEngineChoice {
        await file.covers(scope, visible: visible) ? .searchFile : .blindIndex
    }

    /// Today's window: today's engine.
    func view() -> any MessageSearching {
        today.view()
    }

    /// One view's pages through the gate.
    func pager() -> any MessageSearchPaging {
        GatedPager(gate: self, today: today.pager(), file: file.pager(), newest: NewestSequence())
    }

    /// The engine a first page of `request` goes to: the file where it covers the request's scope, and also before
    /// that for a request today's engine cannot honour, once the file answers at all.
    func engine(for request: MessagePageRequest) async -> SearchEngineChoice {
        if await answering(request.scope, visible: request.visible) == .searchFile {
            return .searchFile
        }
        if !SearchAbilities.todaysIndex.honours(request), await file.answers {
            return .searchFile
        }
        return .blindIndex
    }

    /// Everything the search file honours once it covers the scope or answers at all; today's engine's nothing before.
    func abilities(_ scope: SearchScope, visible: SearchVisibility) async -> SearchAbilities {
        if await answering(scope, visible: visible) == .searchFile {
            return .searchFile
        }
        return await file.answers ? .searchFile : await today.abilities(scope, visible: visible)
    }

    /// The search file's words once it covers the whole account the asker may see; none before, since a word the file
    /// does not hold yet would be offered from half the history.
    func corrections(of typed: UserText, visible: SearchVisibility) async throws(SearchFailure) -> [SearchSuggestedWord] {
        switch await answering(.account, visible: visible) {
        case .searchFile: try await file.corrections(of: typed, visible: visible)
        case .blindIndex: []
        }
    }
}

/// One view's pages through the gate: both engines' pagers of the view, and the view's newest sequence across both,
/// so a newer query supersedes an older one whichever engine answers either (P4).
struct GatedPager: MessageSearchPaging {
    /// The gate.
    let gate: GatedMessageSearch
    /// Today's engine's pages of this view.
    let today: any MessageSearchPaging
    /// The search file's pages of this view.
    let file: any MessageSearchPaging
    /// The newest sequence this view started.
    let newest: NewestSequence

    /// A first page from the engine the gate names for it now; a later page from the engine its cursor names.
    func page(_ request: MessagePageRequest) async throws(SearchFailure) -> MessagePageOutcome {
        guard newest.begin(request.sequence) else {
            return .superseded
        }
        let engine: SearchEngineChoice
        if let after = request.after {
            engine = after.engine
        } else {
            engine = await gate.engine(for: request)
        }
        let outcome =
            switch engine {
            case .blindIndex: try await today.page(request)
            case .searchFile: try await file.page(request)
            }
        return newest.isNewest(request.sequence) ? outcome : .superseded
    }

    /// The counts from the engine a first page of `request` would be answered by.
    func counts(_ request: MessagePageRequest) async throws(SearchFailure) -> MessagePageCounts? {
        switch await gate.engine(for: request) {
        case .blindIndex: try await today.counts(request)
        case .searchFile: try await file.counts(request)
        }
    }
}

/// The newest sequence one view started.
final class NewestSequence: Sendable {
    /// The newest so far.
    private let newest = Mutex<UInt64?>(nil)

    /// None yet.
    init() {}

    /// Records `sequence` as the newest unless a newer one started; false when it is already older.
    func begin(_ sequence: UInt64) -> Bool {
        newest.withLock { newest in
            if let current = newest, current > sequence {
                return false
            }
            newest = sequence
            return true
        }
    }

    /// Whether `sequence` is still the newest.
    func isNewest(_ sequence: UInt64) -> Bool {
        newest.withLock { $0 == sequence }
    }
}
