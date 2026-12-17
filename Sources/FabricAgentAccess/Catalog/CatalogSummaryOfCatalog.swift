internal import FabricCrypto
internal import FabricJSON
internal import FabricMCP
package import FabricNotify
package import FabricRuntime
internal import FabricWork

extension AccessCatalog {
    /// Hash the shipped tool descriptions and permissions in listing order, independently of the build.
    package func summary(build: BuildStamp) -> CatalogSummary? {
        let tools = descriptors.map { descriptor in
            CatalogSummaryTool(
                name: descriptor.name.rawValue, title: descriptor.title, classes: descriptor.allClasses,
                kind: Self.summaryKind(of: descriptor.kind))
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
