/// A unit test of another target builds its subject; L42 reads only the capability tests.
func unitTestBuildsTheEngine() {
    _ = SendEngine()
    _ = SendEngine.open()
}
