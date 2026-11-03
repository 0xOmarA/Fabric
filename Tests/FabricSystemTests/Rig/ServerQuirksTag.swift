import Testing

extension Tag {
    /// A test whose Fabric path decodes or reasons over what a proxy profile changes on purpose (DC 6.10; docs/TESTING.md
    /// rule 7), written `@Test(.tags(.serverQuirks), arguments: ServerFace.allCases)`: it takes a `ServerFace` per case
    /// and its fixture applies the face to its own listener for Fabric's requests, so every face runs in the normal
    /// suite. The tag is declared in each test target that has such tests (FabricTestHarness may not import Testing,
    /// BB G4); tags of the same name are one tag.
    @Tag static var serverQuirks: Self
}
