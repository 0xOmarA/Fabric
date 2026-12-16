package import Testing

/// A string-backed argument that prints its raw value in Swift Testing reports.
/// Use an explicit description instead when a failure needs more context.
package protocol RawValueTestArgument: RawRepresentable, CustomTestStringConvertible where RawValue == String {}

extension RawValueTestArgument {
    /// The label recorded for this argument in a parameterized test.
    package var testDescription: String { rawValue }
}
