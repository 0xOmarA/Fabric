import FabricAgentAccess
import FabricNotify
import FabricRuntime
import FabricWork
import Testing

/// A catalog change must invalidate the published digest independently of the build number.
struct CatalogSummaryOfCatalogTests {
    @Test func productionSummaryListsEveryToolWithItsTitle() throws {
        let catalog = try AccessCatalog(entries: AccessCatalog.productionEntries)
        let commands = catalog.descriptors.compactMap { tool -> String? in
            if case .command = tool.kind { return tool.name.rawValue }
            return nil
        }.sorted()

        let summary = try #require(catalog.summary(build: BuildStamp(bytes: [1])))

        #expect(summary.tools.map(\.name) == catalog.descriptors.map(\.name.rawValue))
        #expect(summary.tools.map(\.title) == catalog.descriptors.map(\.title))
        #expect(summary.tools.filter { $0.kind == .command }.map(\.name).sorted() == commands)
    }

    /// A command tool reads `command`, and two builds of one catalog
    /// share its digest while another catalog's differs.
    @Test func summaryNamesCommandToolsAndTheDigestFollowsTheCatalog() throws {
        let reading = try AccessCatalog { NameLength.self }
        let conversing = try AccessCatalog {
            NameLength.self
            ConverseProbe.self
        }

        let first = try #require(reading.summary(build: BuildStamp(bytes: [1])))
        let second = try #require(reading.summary(build: BuildStamp(bytes: [2])))
        let other = try #require(conversing.summary(build: BuildStamp(bytes: [1])))

        #expect(first.digest == second.digest)
        #expect(first.digest != other.digest)
        #expect(other.tools.first { $0.name == "probe_converse" }?.kind == .command)
        #expect(other.tools.first { $0.name == "probe_converse" }?.classes == [.converse])
        #expect(other.offeredClasses(at: .read) == [.read])
    }
}
