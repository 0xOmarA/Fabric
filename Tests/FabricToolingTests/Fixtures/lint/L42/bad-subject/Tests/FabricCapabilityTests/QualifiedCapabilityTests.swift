/// Builds its subjects through the other ways Swift names a type: a module-qualified name, an implicit member with a
/// declared type, and the test's own typealias of a production type.
func sendsThroughQualifiedEngines() {
    let qualified = FabricSync.SendEngine()
    let opened = FabricSync.SendEngine.open()
    let implicit: SendEngine = .init()
    let implicitOpened: FabricSync.SendEngine? = .open()
    let aliased = Uploader()
    let renamed = Courier.init()
    _ = (qualified, opened, implicit, implicitOpened, aliased, renamed)
}

/// A parameter's default value is an implicit member too.
func sendsWith(engine: SendEngine = .init()) -> SendEngine {
    engine
}
