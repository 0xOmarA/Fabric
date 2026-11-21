import Foundation
import Testing

/// Checks component ownership, live callers and direct drawing or binding bypasses.
struct ComponentInventoryTests {
    /// A catalogue entry shared with lint L52.
    private struct Component: Decodable {
        /// The diagnostic and catalogue name.
        let name: String
        /// The only files allowed to draw or bind this component directly.
        let owners: Set<String>
        /// Swift expressions at component entry points.
        let call: String
        /// Swift expressions that bypass the component.
        let bypass: String
    }

    /// Duplicate or missing owners, an unused component, and a local bypass must fail the inventory.
    @Test func cataloguedComponentsHaveOneOwnerAndLiveCallers() throws {
        // Arrange
        let root = GeneratedPictureInventoryTests.root
        let data = try Data(contentsOf: root.appendingPathComponent("docs/design/component-inventory.json"))
        let catalogue = try JSONDecoder().decode([Component].self, from: data)
        let sources = try GeneratedPictureInventoryTests.pictureSources(preservingWhitespace: true)

        // Act
        let names = catalogue.map(\.name)
        let paths = Set(sources.keys.map { "Sources/" + $0 })
        let discrepancies = try catalogue.flatMap { component in
            let call = try NSRegularExpression(pattern: component.call)
            let bypass = try NSRegularExpression(pattern: component.bypass)
            var externalCalls = 0
            var violations: [String] = []
            for (relative, code) in sources {
                let path = "Sources/" + relative
                guard !component.owners.contains(path) else { continue }
                let range = NSRange(code.startIndex..., in: code)
                externalCalls += call.numberOfMatches(in: code, range: range)
                if bypass.firstMatch(in: code, range: range) != nil {
                    violations.append("\(component.name) bypass in \(path)")
                }
            }
            if component.owners.isEmpty {
                violations.append("\(component.name) has no owner files")
            }
            violations += component.owners.subtracting(paths).map { "\(component.name) owner missing at \($0)" }
            if externalCalls == 0 {
                violations.append("\(component.name) has no caller outside its owner files")
            }
            return violations.sorted()
        }

        // Assert
        #expect(names.contains("PersonPicture"))
        #expect(Set(names).count == names.count, "A component must have one inventory entry for its owner files")
        #expect(discrepancies.isEmpty, "\(discrepancies.joined(separator: "\n"))")
    }
}
