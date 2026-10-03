package import FabricCore

/// The bindings of a statement without parameters.
package struct NoBindings: SQLBindable, Equatable {
    /// The empty binding.
    package init() {}

    /// Binds nothing.
    package func bind(to cursor: inout BindingCursor) throws(StoreFailure) {}
}

/// Positional bindings of several values, bound in order.
///
/// ```swift
/// try txn.execute(NoteStatement.insert, Parameters(Int64(7), "hello"), effect: .bookkeeping)
/// ```
package struct Parameters<each Value: SQLBindable>: SQLBindable {
    /// The values, in parameter order.
    private let values: (repeat each Value)

    /// Bindings of `values`, in parameter order.
    package init(_ values: repeat each Value) {
        self.values = (repeat each values)
    }

    /// Binds every value in order.
    package func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        for value in repeat each values {
            try value.bind(to: &cursor)
        }
    }
}

/// `Int64` binds directly, so statements take it without a conversion at the call site.
extension Int64: SQLBindable {
    /// Binds the integer.
    package func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        try cursor.bind(self)
    }
}

/// `Int` binds directly, so statements take it without a conversion at the call site.
extension Int: SQLBindable {
    /// Binds the integer as 64 bits.
    package func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        try cursor.bind(Int64(self))
    }
}

/// `Double` binds directly, so statements take it without a conversion at the call site.
extension Double: SQLBindable {
    /// Binds the double.
    package func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        try cursor.bind(self)
    }
}

/// `String` binds directly, so statements take it without a conversion at the call site.
extension String: SQLBindable {
    /// Binds the text.
    package func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        try cursor.bind(self)
    }
}

/// `[UInt8]` binds directly as a blob, so statements take bytes without a conversion at the call site.
extension Array: SQLBindable where Element == UInt8 {
    /// Binds the bytes as a blob.
    package func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        try cursor.bind(self)
    }
}

/// An `Optional` of a bindable value binds the value or `NULL`, for columns whose absence is certain.
extension Optional: SQLBindable where Wrapped: SQLBindable {
    /// Binds the wrapped value, or `NULL` for a column whose absence is certain.
    package func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        switch self {
        case .some(let value): try value.bind(to: &cursor)
        case .none: try cursor.bindNull()
        }
    }
}

/// `CommitSeq` binds directly, so statements take it without a conversion at the call site.
extension CommitSeq: SQLBindable {
    /// Binds the counter.
    package func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        try cursor.bind(value)
    }
}

/// `OwnershipGeneration` binds directly, so statements take it without a conversion at the call site.
extension OwnershipGeneration: SQLBindable {
    /// Binds the generation.
    package func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        try cursor.bind(value)
    }
}

/// `BuildNumber` binds directly, so statements take it without a conversion at the call site.
extension BuildNumber: SQLBindable {
    /// Binds the build number.
    package func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        try cursor.bind(value)
    }
}

/// `TraceID` binds directly, so statements take it without a conversion at the call site.
extension TraceID: SQLBindable {
    /// Binds the 16 bytes.
    package func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        try cursor.bind(bytes)
    }
}

/// `RoomId` binds directly, so statements take it without a conversion at the call site.
extension RoomId: SQLBindable {
    /// Binds the identifier's exact bytes as text.
    package func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        try cursor.bind(rawValue)
    }
}

/// `UserId` binds directly, so statements take it without a conversion at the call site.
extension UserId: SQLBindable {
    /// Binds the identifier's exact bytes as text.
    package func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        try cursor.bind(rawValue)
    }
}

/// `EventId` binds directly, so statements take it without a conversion at the call site.
extension EventId: SQLBindable {
    /// Binds the identifier's exact bytes as text.
    package func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        try cursor.bind(rawValue)
    }
}
