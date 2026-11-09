/// Builds its subjects itself, each way a test can.
func sendsThroughItsOwnEngine() {
    let engine = SendEngine()
    let opened = SendEngine.open()
    let uploader = Uploader.init()
    let box = Box<Int>(1)
    let composer = Composer()
    _ = (engine, opened, uploader, box, composer)
}
