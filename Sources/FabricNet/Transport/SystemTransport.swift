internal import FabricCore

/// Builds the production transport so role composition roots outside FabricNet (Law 13) can use it without
/// naming `URLSession` types. Production uses the system's certificate trust settings.
package func systemTransport(appVersion: String, trust: ServerTrust = .system) -> any HTTPTransport {
    URLSessionTransport(appVersion: appVersion, trust: trust)
}
