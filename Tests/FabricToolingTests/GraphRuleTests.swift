import Foundation
import Testing

/// The graph rules of BB 1.2 that the manifest's preconditions do not check: G2's contracts are protocols declared at
/// the lowest level that consumes them.
struct GraphRuleTests {
    /// Every contract G2 names with its module ("`RequestSender` in FabricAPI") is declared as a protocol exactly once
    /// among the modules G2 names, in its own, so a higher level implements it without the lower one importing the
    /// higher.
    @Test func everyContractOfGraphRuleTwoIsAProtocolOfItsModule() throws {
        // Arrange
        let backbone = try String(contentsOf: Tooling.repositoryRoot.appending(path: "docs/architecture/00-backbone.md"), encoding: .utf8)
        let rule = try #require(backbone.split(separator: "\n").first { $0.hasPrefix("| G2 |") })
        let named = try Regex(#"`([A-Z][A-Za-z0-9]+)` in (Fabric[A-Za-z0-9]+)"#)
        let contracts = rule.matches(of: named).map { match in
            (String(match.output[1].substring ?? ""), String(match.output[2].substring ?? ""))
        }
        let sources = Tooling.repositoryRoot.appending(path: "Sources")
        let files = try Set(contracts.map { $0.1 }).sorted().flatMap { module in
            try #require(FileManager.default.enumerator(at: sources.appending(path: module), includingPropertiesForKeys: nil))
                .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        }

        // Act
        var declared: [String: [String]] = [:]
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            let module = file.path(percentEncoded: false).dropFirst(sources.path(percentEncoded: false).count)
                .split(separator: "/").first.map(String.init) ?? ""
            for (name, _) in contracts where Self.declaresProtocol(name, in: text) {
                declared[name, default: []].append(module)
            }
        }

        // Assert
        #expect(contracts.count == 9, "\(contracts)")
        for (name, module) in contracts {
            #expect(declared[name] == [module], "\(name): declared in \(declared[name] ?? [])")
        }
    }

    /// Whether `text` declares `protocol <name>`: the keyword at the start of a line or after a space, the name not the
    /// start of a longer one.
    private static func declaresProtocol(_ name: String, in text: String) -> Bool {
        var rest = text[...]
        while let found = rest.range(of: "protocol \(name)") {
            let before = found.lowerBound == text.startIndex ? nil : text[text.index(before: found.lowerBound)]
            let after = found.upperBound == text.endIndex ? nil : text[found.upperBound]
            if before.map({ $0 == " " || $0 == "\n" }) ?? true, after.map({ !$0.isLetter && !$0.isNumber && $0 != "_" }) ?? true {
                return true
            }
            rest = text[found.upperBound...]
        }
        return false
    }
}
