/// Entry point of the compiling stub that the package skeleton (PLAN W0.1) leaves in `FabricHost`.
///
/// The owning package deletes this file when it adds the executable's own `main.swift`.
@main
private enum FabricHostStub {
    /// Returns at once; the stub does nothing.
    static func main() {}
}
