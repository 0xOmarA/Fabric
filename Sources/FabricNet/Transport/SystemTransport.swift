/// Builds the production transport so role composition roots outside FabricNet (Law 13) can use it without
/// naming `URLSession` types: it returns the `URLSessionTransport` with its two sessions (ES 1.3.3).
package func systemTransport(appVersion: String) -> any HTTPTransport {
    URLSessionTransport(appVersion: appVersion)
}
