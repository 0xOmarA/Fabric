import Foundation

/// Parses off the caller's executor.
@concurrent package func parseBody(_ data: Data) async -> Int { data.count }

/// Listed with a reason.
package func decodeLater(_ data: Data) async -> Int { data.count }

/// An instance method is not a free or static function.
package struct Reader {
    /// Reads.
    package func indexAll() async {}
}
