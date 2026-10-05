import Foundation

enum Folder {
    static func make() {
        var template = Array("fabric.XXXXXX".utf8CString)
        _ = mkdtemp(&template)
    }
}
