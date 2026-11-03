internal import AppKit
internal import FabricCore
internal import os

/// Chooses what this launch of the driver does and runs it; nothing returns from here.
enum DriverProcess {
    /// Parses the arguments and either serves the channel or performs the owner's one-time listing request. Started
    /// outside its bundle the driver exits with `EX_CONFIG`, because its Accessibility grant belongs to the bundle;
    /// refused arguments exit with `EX_USAGE`.
    static func run(_ arguments: [String]) -> Never {
        let invocation: DriverInvocation
        do {
            invocation = try DriverInvocation.parse(arguments)
        } catch {
            Log.platform.fault("test driver refused its arguments: \(String(describing: error), privacy: .public)")
            exit(EX_USAGE)
        }
        guard Bundle.main.bundleIdentifier != nil else {
            Log.platform.fault("test driver started outside its bundle")
            exit(EX_CONFIG)
        }
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        AccessibilityTrustCheck.configure()
        switch invocation {
        case .requestListing:
            let trust = AccessibilityTrustCheck.requestListing()
            Log.platform.notice("test driver asked to be listed for Accessibility: \(trust.rawValue, privacy: .public)")
            Deadline.spin(for: .seconds(2))
            exit(EXIT_SUCCESS)
        case .requestScreenRecording:
            let trust = ScreenRecordingCheck.requestListing()
            Log.platform.notice("test driver asked to be listed for Screen Recording: \(trust.rawValue, privacy: .public)")
            Deadline.spin(for: .seconds(2))
            exit(EXIT_SUCCESS)
        case .serve(let folder):
            serve(folder, application: application)
        }
    }

    /// Serves the channel in `folder` until a `quit` request.
    private static func serve(_ folder: URL, application: NSApplication) -> Never {
        let bundleURL = Bundle.main.bundleURL
        let channel = DriverChannel(
            folder: folder,
            executor: CommandExecutor(bundleURL: bundleURL, journal: .machineWide))
        do {
            try channel.start()
        } catch {
            Log.platform.fault("test driver cannot open its channel: \(String(describing: error), privacy: .public)")
            exit(EX_CANTCREAT)
        }
        withExtendedLifetime(channel) {
            application.run()
        }
        exit(EXIT_SUCCESS)
    }
}

/// Ends the driver after it answered `quit`.
enum DriverShutdown {
    /// Terminates the application on the next turn of the run loop, after the answer is written.
    static func terminate() {
        DispatchQueue.main.async {
            exit(EXIT_SUCCESS)
        }
    }
}

/// What one launch of the driver does.
enum DriverInvocation: Equatable {
    /// Serve the JSON-lines channel in this folder.
    case serve(URL)
    /// Ask macOS to add the driver to the Accessibility list (the owner's optional first step), then exit.
    case requestListing
    /// The owner's one-time `--request-screen-recording` start: ask macOS to list the driver for Screen Recording.
    case requestScreenRecording

    /// The channel option, followed by the folder as the next element.
    static let channelOption = "--channel"
    /// The option of the one-time listing request.
    static let requestOption = "--request-accessibility"
    /// The option of the owner's one-time Screen Recording request.
    static let requestScreenRecordingOption = "--request-screen-recording"

    /// Parses the driver's arguments; ignores `arguments[0]` and the `-psn_…` element older LaunchServices versions
    /// add.
    static func parse(_ arguments: [String]) throws(DriverArgumentError) -> DriverInvocation {
        let options = Array(arguments.dropFirst().filter { !$0.hasPrefix("-psn_") })
        guard options != [requestOption] else {
            return .requestListing
        }
        guard options != [requestScreenRecordingOption] else {
            return .requestScreenRecording
        }
        guard options.count == 2, options.first == channelOption, let folder = options.last else {
            throw .unexpected(options)
        }
        guard folder.hasPrefix("/") else {
            throw .relativeChannel
        }
        return .serve(URL(filePath: folder, directoryHint: .isDirectory))
    }
}

/// Why the driver refused its arguments.
enum DriverArgumentError: Error, Equatable {
    /// The channel folder is not an absolute path (LaunchServices starts the driver in `/`).
    case relativeChannel
    /// Neither `--channel <folder>` nor `--request-accessibility`.
    case unexpected([String])
}
