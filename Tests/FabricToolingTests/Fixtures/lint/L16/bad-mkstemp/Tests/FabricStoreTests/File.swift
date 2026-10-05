import Foundation

enum File {
    static func make() -> Int32 {
        var template = Array("fabric.XXXXXX".utf8CString)
        return mkstemp(&template)
    }
}
