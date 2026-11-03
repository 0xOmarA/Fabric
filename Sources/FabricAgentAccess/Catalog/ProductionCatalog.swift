extension AccessCatalog {
    /// Fabric's catalog (agent access 5.8): every tool in `Tools/`, every event kind in `Events/Kinds/` and every
    /// resource in `Resources/Production/`, from the generated `ProductionCatalogIndex`. Adding one is adding its file;
    /// this file names no tool.
    package static func production() throws(CatalogFailure) -> AccessCatalog {
        try AccessCatalog(entries: ProductionCatalogIndex.entries)
    }
}
