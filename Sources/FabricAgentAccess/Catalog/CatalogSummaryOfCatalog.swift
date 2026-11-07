internal import FabricCrypto
internal import FabricJSON
internal import FabricMCP
package import FabricNotify
package import FabricRuntime
internal import FabricWork

extension AccessCatalog {
    /// The production catalog's entries (agent access 5.8), which the agent's composition builds its catalog from and
    /// the test host extends with the fixtures'.
    package static var productionEntries: [AccessCatalogEntry] {
        ProductionCatalogIndex.entries
    }

    /// The catalog summary the agent publishes at start (agent access 4.3): per tool its name, title, every class it
    /// may act in (its own, its plans' and each raising rule's, so the sheet's sentence names a raised class), whether
    /// it takes files and whether it is a command tool, in listing order; with the SHA-256 of the descriptors'
    /// canonical form and the publishing `build`. Absent only when the digest is not 32 bytes, which SHA-256 never makes.
    package func summary(build: BuildStamp) -> CatalogSummary? {
        let tools = descriptors.map { descriptor in
            CatalogSummaryTool(
                name: descriptor.name.rawValue, title: descriptor.title, classes: descriptor.allClasses,
                files: descriptor.inputFields.contains(where: FileFields.isFileInput) ? .takesFiles : .noFiles, kind: Self.summaryKind(of: descriptor.kind))
        }
        let canonical: [JSONValue] = descriptors.map { descriptor in
            [
                "name": .string(descriptor.name.rawValue), "title": .string(descriptor.title), "description": .string(descriptor.description),
                "scope": .string(descriptor.baseScope.rawValue), "classes": .array(ActionClass.allCases.filter(descriptor.allClasses.contains).map { $0.jsonValue() }),
                "input": descriptor.inputSchema, "output": descriptor.outputSchema,
            ]
        }
        let bytes = (try? CanonicalJSON.encode(.array(canonical))) ?? JSONValue.array(canonical).encoded()
        return CatalogDigest(bytes: SHA256Digest.hash(bytes)).map { CatalogSummary(digest: $0, build: build, tools: tools) }
    }

    /// The summary's kind of a tool kind: only a `CommandTool` submits commands.
    private static func summaryKind(of kind: ToolKind) -> CatalogToolKind {
        switch kind {
        case .command: .command
        case .query, .paged, .operation: .query
        }
    }
}
