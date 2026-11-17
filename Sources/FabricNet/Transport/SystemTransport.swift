package import FabricCore

/// Builds the production transport so role composition roots outside FabricNet (Law 13) can use it without
/// naming `URLSession` types: it returns the `URLSessionTransport` with its two sessions (ES 1.3.3), whose response
/// collectors count their held bytes and open files in `census` (backbone 6.4), and which trust servers' certificates
/// as `trust` says: the system's settings alone in every production process.
package func systemTransport(appVersion: String, census: ResourceCensus = .standalone(), trust: ServerTrust = .system) -> any HTTPTransport {
    URLSessionTransport(appVersion: appVersion, census: census, trust: trust)
}
