package import FabricCore
package import FabricE2EE
package import FabricStore

/// The account store remains searchable while its separate index is being built or repaired. Each view gets
/// an independent blind-index session. The file reader can be shared because its continuation lives in the cursor.
package struct AccountMessageSearch: Sendable {
    let parts: AccountSearchParts
    let file: (any SearchFileSearch)?

    package init(_ parts: AccountSearchParts, configuration: SearchFileConfiguration?) {
        self.init(parts, file: configuration.map { FileSearch(parts: parts, configuration: $0) })
    }

    init(_ parts: AccountSearchParts, file: (any SearchFileSearch)?) {
        self.parts = parts
        self.file = file
    }

    package var answering: SearchEngineChoice {
        get async { await answering(.account, visible: .everything) }
    }

    package func answering(_ scope: SearchScope, visible: SearchVisibility) async -> SearchEngineChoice {
        await file?.covers(scope, visible: visible) == true ? .searchFile : .blindIndex
    }

    package func pager() -> any MessageSearchPaging {
        let fallback = BlindIndexPager(session: SearchSession(readers: parts.readers, plaintext: parts.plaintext, file: parts.searchFile))
        guard let file else { return fallback }
        return GatedPager(fallback: fallback, file: file)
    }

    package func abilities(_ scope: SearchScope, visible: SearchVisibility) async -> SearchAbilities {
        if await file?.answers == true { return .searchFile }
        return await answering(scope, visible: visible) == .searchFile ? .searchFile : .todaysIndex
    }

    package func corrections(of typed: UserText, visible: SearchVisibility) async throws(SearchFailure) -> [SearchSuggestedWord] {
        guard let file, await file.covers(.account, visible: visible) else { return [] }
        return try await file.corrections(of: typed, visible: visible)
    }
}

package struct AccountSearchParts: Sendable {
    package let user: UserId
    package let readers: ReaderPool
    package let plaintext: any EventPlaintextSource
    package let searchFile: @Sendable () async -> SearchFileHandle?

    package init(
        user: UserId, readers: ReaderPool, plaintext: any EventPlaintextSource,
        searchFile: @escaping @Sendable () async -> SearchFileHandle? = { nil }
    ) {
        self.user = user
        self.readers = readers
        self.plaintext = plaintext
        self.searchFile = searchFile
    }
}

protocol SearchFileSearch: MessageSearchPaging {
    func covers(_ scope: SearchScope, visible: SearchVisibility) async -> Bool
    var answers: Bool { get async }
    func corrections(of typed: UserText, visible: SearchVisibility) async throws(SearchFailure) -> [SearchSuggestedWord]
}

package protocol MessageSearchPaging: Sendable {
    /// One page of `request`: the first when it has no cursor, else the page after it from the cursor's engine.
    func page(_ request: MessagePageRequest) async throws(SearchFailure) -> MessagePageOutcome
    /// The counts of `request`'s matches (S16, P3) from the engine that would answer its first page; nil from an
    /// engine that cannot count.
    func counts(_ request: MessagePageRequest) async throws(SearchFailure) -> MessagePageCounts?
}
