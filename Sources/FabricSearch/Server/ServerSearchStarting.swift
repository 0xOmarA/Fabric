/* Declared here, beside the type that conforms, not in FabricPresentation: a conformance of another module's type is
   an extension of it, and every declaration edit in the extending module then recompiles every file that uses the type. */

/// Where server searches start: the view's `ServerSearchSession`.
nonisolated package protocol ServerSearchStarting: Sendable {
    /// The pager of `query`'s server search over the eligible rooms of its scope.
    func pager(for query: SearchQuery) async throws(SearchFailure) -> ServerSearchPager
    /// The listed hits of a page the server search stored (`ServerSearchHitReader`).
    func hits(of page: ServerSearchPage) async throws(SearchFailure) -> [SearchHit]
}

/// The server search session serves the search field.
extension ServerSearchSession: ServerSearchStarting {}
