/// A generic parameter named like a production type is the function's own.
func decoded<SendEngine: RawRepresentable>(_ raw: SendEngine.RawValue) -> SendEngine? {
    SendEngine(rawValue: raw)
}

/// The test's own double through an implicit member, and a double the doubles target names like the production engine,
/// built through its module: neither is a subject.
func buildsItsOwnThroughOtherForms() {
    let double: Composer = .init()
    let stand = FabricTestDoubles.SendEngine()
    _ = (double, stand)
}
