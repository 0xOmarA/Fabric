/// Entry point of the compiling stub that the package skeleton (PLAN W0.1) leaves in `FabricPlatformProbe`.
///
/// The owning package deletes this file when it adds the executable's own `main.swift`.
@main
private enum FabricPlatformProbeStub {
    /// Returns at once; the stub does nothing.
    static func main() {}
}
