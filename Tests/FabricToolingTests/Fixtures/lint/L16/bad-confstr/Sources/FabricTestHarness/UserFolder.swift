import Foundation

enum UserFolder {
    static func path(name: Int32, into buffer: inout [CChar]) -> Int {
        confstr(name, &buffer, buffer.count)
    }
}
