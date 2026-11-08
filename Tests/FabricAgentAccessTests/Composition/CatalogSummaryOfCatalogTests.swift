import FabricAgentAccess
import FabricNotify
import FabricRuntime
import FabricWork
import Testing

/// The catalog summary the agent publishes (agent access 4.3): per tool its name, title, every class it may act in, its
/// file intake and whether it is a command tool, in listing order, with a digest that tells two catalogs apart and
/// names nothing about the build.
struct CatalogSummaryOfCatalogTests {
    /// The production catalog's summary lists its tools with their titles, as the activity pane shows them; the writing
    /// tools of agent access 15 are its command tools, and none takes files.
    @Test func productionSummaryListsEveryToolWithItsTitle() throws {
        // Arrange
        let catalog = try AccessCatalog(entries: AccessCatalog.productionEntries)
        let commands = ["join_conversation", "message_person", "rename_conversation", "respond_to_invite", "send_message", "set_display_name"]

        // Act
        let summary = try #require(catalog.summary(build: BuildStamp(bytes: [1])))

        // Assert
        #expect(summary.tools.map(\.name) == catalog.descriptors.map(\.name.rawValue))
        #expect(summary.tools.map(\.title) == catalog.descriptors.map(\.title))
        #expect(summary.tools.filter { $0.kind == .command }.map(\.name).sorted() == commands)
        #expect(summary.tools.allSatisfy { $0.files == .noFiles })
    }

    /// A command tool reads `command`, a raised class counts among the tool's classes, and two builds of one catalog
    /// share its digest while another catalog's differs.
    @Test func summaryNamesCommandToolsAndTheDigestFollowsTheCatalog() throws {
        // Arrange
        let reading = try AccessCatalog { NameLength.self }
        let conversing = try AccessCatalog {
            NameLength.self
            ConverseProbe.self
        }

        // Act
        let first = try #require(reading.summary(build: BuildStamp(bytes: [1])))
        let second = try #require(reading.summary(build: BuildStamp(bytes: [2])))
        let other = try #require(conversing.summary(build: BuildStamp(bytes: [1])))

        // Assert
        #expect(first.digest == second.digest)
        #expect(first.digest != other.digest)
        #expect(other.tools.first { $0.name == "probe_converse" }?.kind == .command)
        #expect(other.tools.first { $0.name == "probe_converse" }?.classes == [.converse])
        #expect(other.offeredClasses(at: .read) == [.read])
    }
}
