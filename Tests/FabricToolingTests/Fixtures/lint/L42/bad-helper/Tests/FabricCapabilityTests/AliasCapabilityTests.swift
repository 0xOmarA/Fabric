/// Builds the engine through the doubles' typealias of it: an initialiser, a factory, an implicit member and the name
/// qualified by the doubles' module, and through a helper of the test store that uses the same typealias. The doubles'
/// name for their own recorder builds no subject.
func sendsThroughTheDoublesAlias() {
    let engine = Engine()
    let opened = Engine.open()
    let implicit: Engine = .init()
    let qualified = FabricTestDoubles.Engine()
    let seeded = EngineSeeder.seeded()
    let recording = Recording()
    _ = (engine, opened, implicit, qualified, seeded, recording)
}
