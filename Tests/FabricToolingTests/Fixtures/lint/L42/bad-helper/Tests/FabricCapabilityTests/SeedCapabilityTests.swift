/// Launches over a store a helper seeded, through a rig whose host builds the engine, with an engine a double's
/// factory built: each helper builds a subject the composition should have built.
func launchesOverHelpers() {
    let root = AppRoot()
    let store = StoreSeeder.seeded()
    let rig = HostRig()
    let engine = SendEngine.double()
    let recorder = LedgerRecorder()
    _ = (root, store, rig, engine, recorder)
}
