internal import FabricSQLite

/// The parameter position a `SQLBindable` binds at; advanced by every bound value.
///
/// Created only by FabricStore around a prepared statement, so a binding can never reach a statement of
/// another connection or skip a position.
package struct BindingCursor: ~Copyable {
    /// The statement being bound.
    private let statement: SQLiteStatement
    /// The 1-based index the next value binds at.
    private var nextIndex: Int32 = 1

    /// A cursor at the first parameter of `statement`.
    init(statement: SQLiteStatement) {
        self.statement = statement
    }

    /// Binds an integer.
    package mutating func bind(_ value: Int64) throws(StoreFailure) {
        try bindValue(.integer(value))
    }

    /// Binds a double.
    package mutating func bind(_ value: Double) throws(StoreFailure) {
        try bindValue(.real(value))
    }

    /// Binds UTF-8 text.
    package mutating func bind(_ value: String) throws(StoreFailure) {
        try bindValue(.text(value))
    }

    /// Binds bytes (an empty array binds a zero-length blob).
    package mutating func bind(_ value: [UInt8]) throws(StoreFailure) {
        try bindValue(.blob(value))
    }

    /// Binds SQL `NULL`, for a column whose Swift side is an `Optional` whose absence is certain.
    package mutating func bindNull() throws(StoreFailure) {
        try bindValue(.null)
    }

    /// The number of parameters bound so far.
    package var boundCount: Int32 { nextIndex - 1 }

    /// Binds one value at the next index.
    private mutating func bindValue(_ value: SQLiteValue) throws(StoreFailure) {
        do {
            try statement.bind(value, at: nextIndex)
        } catch {
            throw StoreFailure(error)
        }
        nextIndex += 1
    }
}

/// The current result row of a query, read column by column.
///
/// Every accessor checks the storage class and throws `corruptRow` with the column's name on a mismatch,
/// so an unexpected value is reported where it was found instead of being read as absent or as a default.
package struct RowCursor: ~Copyable {
    /// The statement positioned on the row.
    private let statement: SQLiteStatement
    /// The module of the statement, for failure locations.
    private let module: SchemaModuleID

    /// A cursor over the current row of `statement`.
    init(statement: SQLiteStatement, module: SchemaModuleID) {
        self.statement = statement
        self.module = module
    }

    /// The number of columns in the row.
    package var columnCount: Int32 { statement.columnCount }

    /// The integer at `index`.
    package func int64(_ index: Int32) throws(StoreFailure) -> Int64 {
        switch try value(index) {
        case .integer(let integer): return integer
        case let other: throw failure(index, .unexpectedStorage(found: StoredValueKind(other.storageClass)))
        }
    }

    /// The double at `index`.
    package func double(_ index: Int32) throws(StoreFailure) -> Double {
        switch try value(index) {
        case .real(let real): return real
        case let other: throw failure(index, .unexpectedStorage(found: StoredValueKind(other.storageClass)))
        }
    }

    /// The text at `index`.
    package func text(_ index: Int32) throws(StoreFailure) -> String {
        switch try value(index) {
        case .text(let text): return text
        case let other: throw failure(index, .unexpectedStorage(found: StoredValueKind(other.storageClass)))
        }
    }

    /// The bytes at `index`.
    package func blob(_ index: Int32) throws(StoreFailure) -> [UInt8] {
        switch try value(index) {
        case .blob(let bytes): return bytes
        case let other: throw failure(index, .unexpectedStorage(found: StoredValueKind(other.storageClass)))
        }
    }

    /// The integer at `index`, or `nil` for SQL `NULL` in a column whose absence is certain.
    package func optionalInt64(_ index: Int32) throws(StoreFailure) -> Int64? {
        switch try value(index) {
        case .integer(let integer): return integer
        case .null: return nil
        case let other: throw failure(index, .unexpectedStorage(found: StoredValueKind(other.storageClass)))
        }
    }

    /// The text at `index`, or `nil` for SQL `NULL` in a column whose absence is certain.
    package func optionalText(_ index: Int32) throws(StoreFailure) -> String? {
        switch try value(index) {
        case .text(let text): return text
        case .null: return nil
        case let other: throw failure(index, .unexpectedStorage(found: StoredValueKind(other.storageClass)))
        }
    }

    /// The bytes at `index`, or `nil` for SQL `NULL` in a column whose absence is certain.
    package func optionalBlob(_ index: Int32) throws(StoreFailure) -> [UInt8]? {
        switch try value(index) {
        case .blob(let bytes): return bytes
        case .null: return nil
        case let other: throw failure(index, .unexpectedStorage(found: StoredValueKind(other.storageClass)))
        }
    }

    /// The persisted enum code at `index`; a code `Code` does not know is `corruptRow(.unknownCode)`.
    package func code<Code: PersistedCode>(_ type: Code.Type, _ index: Int32) throws(StoreFailure) -> Code {
        let raw = try int64(index)
        guard let code = Code(rawValue: raw) else {
            throw failure(index, .unknownCode(raw))
        }
        return code
    }

    /// The `corruptRow` failure for a value at `index` that a decoder rejects after reading it.
    package func failure(_ index: Int32, _ defect: RowDefect) -> StoreFailure {
        .corruptRow(RowLocation(module: module, column: statement.columnName(at: index), defect: defect))
    }

    /// The raw value at `index`, refusing positions past the last column.
    private func value(_ index: Int32) throws(StoreFailure) -> SQLiteValue {
        guard index >= 0, index < statement.columnCount else {
            throw .corruptRow(RowLocation(module: module, column: "column \(index)", defect: .missingColumn))
        }
        return statement.column(at: index)
    }
}
