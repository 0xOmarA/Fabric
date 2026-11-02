import FabricRuntime
import FabricStore
import FabricWork
import Testing

/// `RecordSheets` (agent access 4.7): a record destination opens the sheet registered under its name with its record, a
/// park opens the park's own sheet, an unregistered name says so, and a name is registered once.
struct RecordSheetsTests {
    /// Each destination resolves as the table says, and a second registration of a name is refused.
    @Test func recordDestinationOpensTheRegisteredSheet() throws {
        // Arrange
        let verification = RecordSheetName("verification")
        let command = CommandID.random()
        var sheets = RecordSheets<String>()
        try sheets.register(verification, "verification sheet")

        // Act
        let record = sheets.resolve(.record(verification, RecordReference("flow-1")))
        let park = sheets.resolve(.parkedIntent(command))
        let unknown = sheets.resolve(.record(RecordSheetName("fixtureFlow"), RecordReference("r")))
        let duplicate = #expect(throws: RecordSheetError.duplicate(verification)) { try sheets.register(verification, "another") }

        // Assert
        guard case .sheet(let sheet, let reference) = record else {
            Issue.record("the record destination did not open its sheet")
            return
        }
        #expect(sheet == "verification sheet")
        #expect(reference == RecordReference("flow-1"))
        guard case .parkSheet(let parked) = park, case .unregistered(let name) = unknown else {
            Issue.record("the park or the unregistered name resolved wrongly")
            return
        }
        #expect(parked == command)
        #expect(name == RecordSheetName("fixtureFlow"))
        #expect(duplicate != nil)
        #expect(sheets.names == [verification])
    }
}
