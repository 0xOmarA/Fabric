package import FabricStore
package import FabricWork

/// The record sheets the interface registers (agent access 4.7, CR-W12-53 (7)): a `.record` destination names a sheet
/// by `RecordSheetName`, an open set each kind registration declares, and the interface package that builds a record's
/// sheet registers it here (the verification sheet as `verification`, W14.11), so a kind whose user step is a record's
/// state needs no framework or app change. `FabricHost` does not link the interface and never fills it; it resolves a
/// destination to its name and reference instead.
///
/// ```swift
/// var sheets = RecordSheets<SheetOpener>()
/// try sheets.register(RecordSheetName("verification"), opener)
/// if case .sheet(let opener, let record) = sheets.resolve(destination) { opener.open(record) }
/// ```
package struct RecordSheets<Sheet: Sendable>: Sendable {
    /// The sheets by name.
    private var sheets: [RecordSheetName: Sheet] = [:]

    /// An empty table.
    package init() {}

    /// The names registered.
    package var names: Set<RecordSheetName> {
        Set(sheets.keys)
    }

    /// Registers `sheet` under `name`; a name registered twice is refused, so two sheets never claim one record kind.
    package mutating func register(_ name: RecordSheetName, _ sheet: Sheet) throws(RecordSheetError) {
        guard sheets[name] == nil else {
            throw .duplicate(name)
        }
        sheets[name] = sheet
    }

    /// What the app opens for `destination`.
    package func resolve(_ destination: NeedsUserDestination) -> RecordSheetResolution<Sheet> {
        switch destination {
        case .parkedIntent(let command):
            return .parkSheet(command)
        case .record(let name, let record):
            guard let sheet = sheets[name] else {
                return .unregistered(name)
            }
            return .sheet(sheet, record)
        }
    }
}

/// What a needs-user destination opens.
package enum RecordSheetResolution<Sheet: Sendable>: Sendable {
    /// The sheet the interface shows for the intent's park.
    case parkSheet(CommandID)
    /// A registered record sheet for this record.
    case sheet(Sheet, RecordReference)
    /// No sheet registers this name (the app's `everyRecordDestinationOpensASheet` keeps it from shipping).
    case unregistered(RecordSheetName)
}

/// Why a record sheet could not be registered.
package enum RecordSheetError: Error, Sendable, Equatable {
    /// The name is registered already.
    case duplicate(RecordSheetName)
}
