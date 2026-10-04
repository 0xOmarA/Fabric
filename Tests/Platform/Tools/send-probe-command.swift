// Sends one command to the platform probe processes of the scratch bundle, for debugging a platform check by hand
// (the checks themselves are automated, Tests/Platform/ManualChecks.md):
// `swift Tests/Platform/Tools/send-probe-command.swift <agent|app> <command> [argument]`.
// The answer appears as a JSON record in the results folder beside the bundle.
import Foundation

let arguments = CommandLine.arguments.dropFirst()
guard let target = arguments.first, let command = arguments.dropFirst().first else {
    FileHandle.standardError.write(Data("usage: send-probe-command.swift <agent|app> <command> [argument]\n".utf8))
    exit(EX_USAGE)
}
let fields: [String: String?] = [
    "token": UUID().uuidString, "target": target, "command": command, "argument": arguments.dropFirst(2).first,
]
DistributedNotificationCenter.default().postNotificationName(
    Notification.Name("app.fabric.mac.platformtest.probe.command"), object: nil,
    userInfo: fields.compactMapValues { $0 }, deliverImmediately: true)
