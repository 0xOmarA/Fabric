import FabricStore

/// Production code that clones a test template.
enum Fresh {
    /// A store.
    static func store() throws(StoreTemplateFailure) -> URL {
        try StoreTemplates.clone()
    }
}
