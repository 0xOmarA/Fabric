/// Which source owns the cursor for this page.
package enum SearchEngineChoice: String, Sendable, Hashable {
    case blindIndex = "blind-index"
    case searchFile = "search-file"
}
