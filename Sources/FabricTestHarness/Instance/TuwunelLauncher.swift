internal import Foundation

/// Starts tuwunel processes: writes the configuration, runs the server under its lifeline and waits until it
/// answers.
///
/// Readiness is two steps (ES 1.13.1): the line `Listening on ["tcp:127.0.0.1:PORT"]`, which also tells an
/// ephemeral instance its port (the configuration dump contains `127.0.0.1:0` as well, so only this line counts),
/// then exactly one `GET /_matrix/client/versions`, which must answer 200. Both are events, not polls: the line is
/// awaited as tuwunel appends it to its log (`ProcessOutput.watchedLog`), and the server's exit ends that wait with
/// its log tail. Once tuwunel logs the line its socket listens, so the one request is answered; there is no
/// deadline and no retry, and a server that hangs while starting is a hang the runner's no-progress watchdog
/// reports, naming this wait (`PendingWaits`).
struct TuwunelLauncher: Sendable {
    /// Where tuwunel and the other tools are.
    let environment: HarnessEnvironment

    /// The most attempts for a reserved port that another process took between reservation and bind.
    private static let reservedPortAttempts = 3
    /// The text tuwunel logs before the address list.
    private static let listeningMarker = "Listening on [\"tcp:127.0.0.1:"
    /// What the log says when a port is taken.
    private static let bindFailureMarker = "Address already in use"

    /// A server that answers.
    struct Running: Sendable {
        /// The server process, under its lifeline.
        let process: ManagedProcess
        /// The configuration it runs with.
        let configuration: TuwunelConfiguration
        /// The URL it answers on.
        let baseURL: URL
    }

    /// Starts a server of `configuration` in `directory` from the database already cloned to `directory/db`; a legacy
    /// SSO configuration brokers to `identityProvider`, and the server tells clients `advertised` as its address.
    func start(
        configuration: ServerConfiguration, directory: URL, registrationToken: String, identityProvider: IdentityProviderSettings? = nil,
        advertised: AdvertisedAddress = .ownAddress, phases: StartPhaseObserver = .unobserved
    ) async throws(HarnessFailure) -> Running {
        guard FileManager.default.isExecutableFile(atPath: environment.tuwunel.path()) else {
            throw .toolMissing(name: "tuwunel", path: environment.tuwunel.path())
        }
        let settings = LaunchSettings(token: registrationToken, identityProvider: identityProvider, advertised: advertised, phases: phases)
        switch configuration.listening {
        case .ephemeral:
            return try await attempt(configuration: configuration, directory: directory, port: nil, settings: settings)
        case .reserved:
            return try await startOnReservedPort(configuration: configuration, directory: directory, settings: settings)
        }
    }

    /// Reserves a port and starts on it, trying a new port when the bind fails.
    private func startOnReservedPort(
        configuration: ServerConfiguration, directory: URL, settings: LaunchSettings
    ) async throws(HarnessFailure) -> Running {
        var lastFailure = HarnessFailure.portUnavailable(reason: "no attempt was made")
        for _ in 0..<Self.reservedPortAttempts {
            let port = try await PortReservation.reserve()
            do {
                return try await attempt(configuration: configuration, directory: directory, port: port, settings: settings)
            } catch let failure {
                guard case .processExited(_, _, let tail) = failure, tail.contains(Self.bindFailureMarker) else {
                    throw failure
                }
                lastFailure = failure
            }
        }
        throw lastFailure
    }

    /// Writes the configuration, launches and waits for readiness.
    private func attempt(
        configuration server: ServerConfiguration, directory: URL, port: UInt16?, settings: LaunchSettings
    ) async throws(HarnessFailure) -> Running {
        let configuration = TuwunelConfiguration(
            configuration: server, directory: directory, port: port, registrationToken: settings.token,
            identityProvider: settings.identityProvider, advertised: settings.advertised)
        let text = try configuration.rendered()
        for file in configuration.files + [ConfigurationFile(location: configuration.file, text: text)] {
            do {
                try FileManager.default.createDirectory(at: file.location.deletingLastPathComponent(), withIntermediateDirectories: true)
                try file.text.write(to: file.location, atomically: true, encoding: .utf8)
            } catch {
                /* FileManager and String.write throw Cocoa errors; their text is the reason. */
                throw .fileSystem(operation: "write configuration", path: file.location.path(), reason: "\(error)")
            }
        }
        let process = try ManagedProcess.launch(
            ProcessSpec(
                name: "tuwunel", executable: environment.tuwunel,
                arguments: ["-c", configuration.file.path()],
                logFile: directory.appending(path: "tuwunel.log", directoryHint: .notDirectory), input: .lifeline,
                output: .watchedLog))
        do {
            try await settings.phases.report(.launched(process), starting: directory.lastPathComponent)
            let baseURL = try await waitUntilReady(process: process, configuredPort: port, phases: settings.phases)
            return Running(process: process, configuration: configuration, baseURL: baseURL)
        } catch {
            /* Also the way out of a cancelled start: the half-started server stops before the slot goes back. */
            await Self.terminate(process)
            throw error
        }
    }

    /// Waits for the listening line, then sends one `/versions` request.
    private func waitUntilReady(
        process: ManagedProcess, configuredPort: UInt16?, phases: StartPhaseObserver
    ) async throws(HarnessFailure) -> URL {
        let marker = Self.listeningMarker
        let port: UInt16
        let readiness = await PendingWaits.shared.awaiting("\(process.name) to log its listening address") {
            await process.output.firstLine(where: { $0.contains(marker) })
        }
        switch readiness {
        case .found(let line):
            guard let listening = Self.listeningPort(in: line) else {
                throw .notReady(name: process.name, reason: "no port in \(line)", logTail: process.logTail(lines: 40))
            }
            port = listening
        case .ended:
            let exit = await process.exited()
            throw .processExited(name: process.name, exit: exit, logTail: process.logTail(lines: 40))
        case .cancelled:
            throw .cancelled(what: "tuwunel to log its listening address")
        }
        guard let baseURL = URL(string: "http://127.0.0.1:\(configuredPort ?? port)") else {
            throw .notReady(name: process.name, reason: "port \(port) does not form a URL", logTail: process.logTail(lines: 40))
        }
        try await phases.report(.listening(process), starting: process.name)
        let path = "/_matrix/client/versions"
        let response: RawJSONResponse
        do {
            response = try await HarnessHTTP(baseURL: baseURL).send(RawAdminRequest(method: .get, path: path))
        } catch {
            throw .notReady(name: process.name, reason: "\(path) after the listening line: \(error)", logTail: process.logTail(lines: 40))
        }
        guard response.status == 200 else {
            throw .notReady(
                name: process.name, reason: "\(path) answered \(response.status) after the listening line",
                logTail: process.logTail(lines: 40))
        }
        return baseURL
    }

    /// The port in the last listening line of `log`, if there is one.
    static func listeningPort(in log: String) -> UInt16? {
        guard let marker = log.ranges(of: listeningMarker).last else {
            return nil
        }
        return UInt16(log[marker.upperBound...].prefix { $0.isNumber })
    }

    /// Stops a server and returns once it is gone: closes its lifeline, whose wrapper sends `SIGTERM` and, after
    /// the spec's `LifelineGrace`, `SIGKILL`, so the exit always comes and is awaited without a deadline.
    ///
    /// The wait ignores the cancellation of the calling task, so a test cancelled while its server started (or
    /// past its time limit) still stops the server before its slot goes back to the pool.
    static func terminate(_ process: ManagedProcess) async {
        process.closeInput()
        _ = await process.exited()
    }
}

/// What every start attempt of one server writes into its configuration besides the variant and the port.
private struct LaunchSettings: Sendable {
    /// The registration token users register with.
    let token: String
    /// The upstream provider of a legacy SSO variant.
    let identityProvider: IdentityProviderSettings?
    /// The address the server tells clients to use.
    let advertised: AdvertisedAddress
    /// Where the start reports its steps.
    let phases: StartPhaseObserver
}
