import FabricAgentAccess
import Testing

/// The fewest tools of each kind the production catalog may hold: the fourteen tools agent access 15 names (six that
/// write, eight that read) and the framework's two operation tools (5.8). The tests read every tool from the catalog
/// itself; these floors only catch a tool going missing, so a new tool needs no change here (agent access 19.1). When a
/// tool is removed on purpose, lower its kind's floor in this one place.
enum ProductionToolFloor {
    /// Command tools, each at Read and Send.
    static let commandTools = 6
    /// Query and paged tools, each at Read Only.
    static let readingTools = 8

    /// The message of a floor that is not met.
    static func missing(_ kind: String, found: Int, floor: Int) -> Comment {
        let text = "the production catalog holds \(found) \(kind), fewer than \(floor): a tool file of Sources/FabricAgentAccess/Tools "
            + "went missing or changed kind; if that was on purpose, lower ProductionToolFloor in Tests/FabricAgentAccessTests/Support"
        return Comment(rawValue: text)
    }
}

extension AccessToolDescriptor {
    /// Whether the tool is a command tool.
    var isCommand: Bool {
        if case .command = kind {
            return true
        }
        return false
    }

    /// Whether the tool is a query or paged tool.
    var isReading: Bool {
        switch kind {
        case .query, .paged: true
        case .command, .operation: false
        }
    }
}
