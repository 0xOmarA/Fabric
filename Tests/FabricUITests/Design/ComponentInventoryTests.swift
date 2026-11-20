import Foundation
import Testing

/// Identifies the owner and every source path that calls each migrated component.
struct ComponentInventoryTests {
    /// A catalogue entry shared with lint L52.
    private struct Component: Decodable {
        /// The diagnostic and catalogue name.
        let name: String
        /// The only files allowed to draw or bind this component directly.
        let owners: Set<String>
        /// Swift expressions at component entry points, after stripping whitespace.
        let call: String
        /// Swift expressions that bypass the component.
        let bypass: String
        /// Source paths and the number of calls from each.
        let callers: [String: Int]
    }

    /// A new caller, a missing caller, or a local drawing or binding bypass must fail this inventory.
    @Test func cataloguedComponentsHaveOneOwnerAndRecordedCallers() throws {
        // Arrange
        let root = GeneratedPictureInventoryTests.root
        let data = try Data(contentsOf: root.appendingPathComponent("docs/design/component-inventory.json"))
        let catalogue = try JSONDecoder().decode([Component].self, from: data)
        let sources = try GeneratedPictureInventoryTests.pictureSources()

        // Act
        let names = catalogue.map(\.name)
        let discrepancies = try catalogue.flatMap { component in
            let call = try NSRegularExpression(pattern: component.call)
            let bypass = try NSRegularExpression(pattern: component.bypass)
            let paths = Set(sources.keys.map { "Sources/" + $0 })
            var found: [String: Int] = [:]
            var violations: [String] = []
            for (relative, code) in sources {
                let path = "Sources/" + relative
                let range = NSRange(code.startIndex..., in: code)
                let count = call.numberOfMatches(in: code, range: range)
                if count > 0 {
                    found[path] = count
                }
                if !component.owners.contains(path), bypass.firstMatch(in: code, range: range) != nil {
                    violations.append("\(component.name) bypass in \(path)")
                }
            }
            violations += component.owners.subtracting(paths).map { "\(component.name) owner missing at \($0)" }
            let callers = Set(found.keys).union(component.callers.keys)
            violations += callers.filter { found[$0] != component.callers[$0] }.map {
                "\(component.name) calls in \($0): expected \(component.callers[$0] ?? 0), found \(found[$0] ?? 0)"
            }
            return violations.sorted()
        }

        // Assert
        #expect(names.contains("PersonPicture"))
        #expect(Set(names).count == names.count)
        #expect(discrepancies.isEmpty, "\(discrepancies.joined(separator: "\n"))")
    }
}
