/// Which tuwunel a test that owns its server needs: the run folder it is collected in and its `ServerConfiguration`
/// (ES 1.13.1).
///
/// A test that only needs a server to answer gets a tenant of a shared one (`ServerFarm.tenant(_:)`, keyed by the
/// configuration alone); `TuwunelInstance.start` runs a server of its own for the tests that stop, damage or
/// reconfigure it.
package struct InstanceVariant: Sendable, Equatable {
    /// The folder under the run directory that collects this instance (`<run>/<suite>/<n>`).
    package let suite: String
    /// The same configuration a shared server would use.
    package let configuration: ServerConfiguration

    /// Keep the suite out of the key used to share servers and cache templates.
    package init(suite: String = "harness", configuration: ServerConfiguration = .standard) {
        self.suite = suite
        self.configuration = configuration
    }
}
