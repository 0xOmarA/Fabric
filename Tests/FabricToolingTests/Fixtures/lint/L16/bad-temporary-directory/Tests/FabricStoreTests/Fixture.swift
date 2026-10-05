import Foundation

enum Fixture {
    static func folder() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "fabric-store")
    }
}
