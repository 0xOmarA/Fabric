package import FabricCore

/// Builds the production transport so role composition roots outside FabricNet (Law 13) can use it without
/// naming `URLSession` types: it returns the `URLSessionTransport` with its two sessions (ES 1.3.3), whose response
/// collectors count their held bytes and open files in `census` (backbone 6.4).
package func systemTransport(appVersion: String, census: ResourceCensus = .standalone()) -> any HTTPTransport {
    URLSessionTransport(appVersion: appVersion, census: census)
}
