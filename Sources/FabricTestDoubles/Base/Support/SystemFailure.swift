internal import Foundation

/// A failure reported by the system, reduced to the two values that identify it.
///
/// Foundation throws `any Error` values that are neither `Equatable` nor `Sendable`, so a typed error that
/// wraps one cannot be matched in a test or compared by a caller. The error domain and code are what
/// identify the cause (`NSCocoaErrorDomain` with 4 is "no such file"), and they are stable across the
/// bridging between `CocoaError`, `POSIXError` and `NSError`.
///
/// ```swift
/// do {
///     try process.run()
/// } catch {
///     throw CrashDriverError.launchFailed(url, SystemFailure(error))
/// }
/// ```
package struct SystemFailure: Error, Sendable, Hashable {
    /// The error domain, such as `NSCocoaErrorDomain` or `NSPOSIXErrorDomain`.
    package let domain: String
    /// The code within the domain.
    package let code: Int

    /// The failure `error` reports.
    package init(_ error: any Error) {
        let bridged = error as NSError
        domain = bridged.domain
        code = bridged.code
    }

    /// A failure with a known domain and code, for tests that expect a particular cause.
    package init(domain: String, code: Int) {
        self.domain = domain
        self.code = code
    }
}
