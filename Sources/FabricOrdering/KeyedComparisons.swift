/// Equality and order by a key, with `==` and `<` written once, here. Swift records an explicit operator of a module as a
/// dependency of every file above it that uses the operator: a declaration edit in a library with its own `==`
/// recompiled every test file of every target above it (probe, 2026-11-18: 3 of 3 files against 1 of 3 without it; in
/// Fabric, 429 of 430 integration test files for a FabricUI edit). A type of another library states only the key its
/// comparison reads, and this library, which almost never changes, owns the operators (lint L51's one exception).
///
/// ```swift
/// struct RelativeTimeStyle: KeyedEquatable {
///     let formatter: TimeFormatter
///     private let ordinals: OrdinalWords          // a cache: never compared
///     var equalityKey: TimeFormatter { formatter }
/// }
/// ```
package protocol KeyedEquatable: Equatable {
    /// What two values must share to be equal; nothing else about them is compared.
    associatedtype EqualityKey: Equatable

    /// This value's key.
    var equalityKey: EqualityKey { get }
}

extension KeyedEquatable {
    /// Equal when the keys are.
    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.equalityKey == rhs.equalityKey
    }
}

/// Order by a key, with equality by the same key, so `==` and `<` never disagree.
///
/// ```swift
/// struct FrameTick: KeyedComparable {
///     let number: UInt64
///     var orderKey: UInt64 { number }
/// }
/// ```
package protocol KeyedComparable: Comparable {
    /// What orders two values; equal keys make equal values.
    associatedtype OrderKey: Comparable

    /// This value's key.
    var orderKey: OrderKey { get }
}

extension KeyedComparable {
    /// Ordered as the keys are.
    package static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.orderKey < rhs.orderKey
    }

    /// Equal when the keys are.
    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.orderKey == rhs.orderKey
    }
}
