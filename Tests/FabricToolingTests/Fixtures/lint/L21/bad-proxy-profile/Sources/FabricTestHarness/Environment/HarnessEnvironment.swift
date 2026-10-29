/// The harness's view of the environment, reading a proxy profile sweep that no longer exists.
package struct HarnessEnvironment {
    /// The sweep's profile.
    package let profile: String?

    /// Reads the environment.
    package init(variables: [String: String]) {
        profile = variables["FABRIC_PROXY_PROFILE"]
    }
}
