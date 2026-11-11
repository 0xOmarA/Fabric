import Foundation
import Testing

/// The graph rules of BB 1.2 that the manifest's preconditions do not check: G2's contracts are protocols declared at
/// the lowest level that consumes them.
struct GraphRuleTests {
    /// Every contract G2 names with its module ("`RequestSender` in FabricAPI") is declared as a protocol exactly once in
    /// Sources, and in that module, so a higher level implements it without the lower one importing the higher.
    @Test func everyContractOfGraphRuleTwoIsAProtocolOfItsModule() throws {
        // Arrange
        let backbone = try String(contentsOf: Tooling.repositoryRoot.appending(path: "docs/architecture/00-backbone.md"), encoding: .utf8)
        let rule = try #require(backbone.split(separator: "\n").first { $0.hasPrefix("| G2 |") })
        let named = try Regex(#"`([A-Z][A-Za-z]+)` in (Fabric[A-Za-z]+)"#)
        let contracts = rule.matches(of: named).map { match in
            (String(match.output[1].substring ?? ""), String(match.output[2].substring ?? ""))
        }
        let sources = Tooling.repositoryRoot.appending(path: "Sources")
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }

        let declarations = try contracts.map { name, _ in (name, try Regex(#"(^|\s)protocol \#(name)\b"#)) }

        // Act
        var declared: [String: [String]] = [:]
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            let module = file.path(percentEncoded: false).dropFirst(sources.path(percentEncoded: false).count)
                .split(separator: "/").first.map(String.init) ?? ""
            for (name, declaration) in declarations where text.contains(declaration) {
                declared[name, default: []].append(module)
            }
        }

        // Assert
        #expect(contracts.count == 9, "\(contracts)")
        for (name, module) in contracts {
            #expect(declared[name] == [module], "\(name): declared in \(declared[name] ?? [])")
        }
    }
}
