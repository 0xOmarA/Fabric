import Foundation

enum UserFolder {
    static func process() -> Process {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/getconf")
        process.arguments = ["DARWIN_USER_TEMP_DIR"]
        return process
    }
}
