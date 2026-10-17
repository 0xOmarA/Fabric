internal import Foundation

/// Starts tuwunel processes: writes the configuration, runs the server under its lifeline and waits until it
/// answers.
///
/// Readiness is two steps (ES 1.13.1): the line `Listening on ["tcp:127.0.0.1:PORT"]` within 10 seconds, which
/// also tells an ephemeral instance its port (the configuration dump contains `127.0.0.1:0` as well, so only
/// this line counts), then a successful `GET /_matrix/client/versions`.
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

    /// Starts a server in `directory` from the database already cloned to `directory/db`; a legacy SSO variant
    /// brokers to `identityProvider`, and the server tells clients `advertised` as its address.
    func start(
        variant: InstanceVariant, directory: URL, registrationToken: String, identityProvider: IdentityProviderSettings? = nil,
        advertised: AdvertisedAddress = .ownAddress
    ) async throws(HarnessFailure) -> Running {
        guard FileManager.default.isExecutableFile(atPath: environment.tuwunel.path()) else {
            throw .toolMissing(name: "tuwunel", path: environment.tuwunel.path())
        }
        let settings = LaunchSettings(token: registrationToken, identityProvider: identityProvider, advertised: advertised)
        switch variant.listening {
        case .ephemeral:
            return try await attempt(variant: variant, directory: directory, port: nil, settings: settings)
        case .reserved:
            return try await startOnReservedPort(variant: variant, directory: directory, settings: settings)
        }
    }

    /// Reserves a port and starts on it, trying a new port when the bind fails.
    private func startOnReservedPort(
        variant: InstanceVariant, directory: URL, settings: LaunchSettings
    ) async throws(HarnessFailure) -> Running {
        var lastFailure = HarnessFailure.portUnavailable(reason: "no attempt was made")
        for _ in 0..<Self.reservedPortAttempts {
            let port = try await PortReservation.reserve()
            do {
                return try await attempt(variant: variant, directory: directory, port: port, settings: settings)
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
        variant: InstanceVariant, directory: URL, port: UInt16?, settings: LaunchSettings
    ) async throws(HarnessFailure) -> Running {
        let configuration = TuwunelConfiguration(
            variant: variant, directory: directory, port: port, registrationToken: settings.token,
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
                logFile: directory.appending(path: "tuwunel.log", directoryHint: .notDirectory), input: .lifeline))
        do {
            let baseURL = try await waitUntilReady(process: process, configuredPort: port)
            return Running(process: process, configuration: configuration, baseURL: baseURL)
        } catch {
            /* Also the way out of a cancelled start: the half-started server stops before the slot goes back. */
            await Self.terminate(process)
            throw error
        }
    }

    /// Waits for the listening line and then for `/versions`.
    private func waitUntilReady(process: ManagedProcess, configuredPort: UInt16?) async throws(HarnessFailure) -> URL {
        let port: UInt16
        do {
            port = try await eventuallyFinds("tuwunel to log its listening address", timeout: .seconds(10), interval: .milliseconds(5)) {
                () async throws -> UInt16? in
                if let exit = process.exit {
                    throw HarnessFailure.processExited(name: process.name, exit: exit, logTail: process.logTail(lines: 40))
                }
                return Self.listeningPort(in: process.logTail(lines: 400))
            }
        } catch {
            if case .timedOut = error {
                throw .notReady(name: process.name, reason: "no listening line within 10 s", logTail: process.logTail(lines: 40))
            }
            throw error
        }
        guard let baseURL = URL(string: "http://127.0.0.1:\(configuredPort ?? port)") else {
            throw .notReady(name: process.name, reason: "port \(port) does not form a URL", logTail: process.logTail(lines: 40))
        }
        let http = HarnessHTTP(baseURL: baseURL)
        try await eventually("tuwunel to answer /versions", timeout: .seconds(10), interval: .milliseconds(5)) {
            () async throws -> Bool in
            if let exit = process.exit {
                throw HarnessFailure.processExited(name: process.name, exit: exit, logTail: process.logTail(lines: 40))
            }
            let response = try? await http.send(RawAdminRequest(method: .get, path: "/_matrix/client/versions"))
            return response?.status == 200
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

    /// Stops a server and returns once it is gone: closes its lifeline, whose wrapper sends `SIGTERM` and,
    /// after `ManagedProcess.shutdownGrace`, `SIGKILL`; the harness sends `SIGKILL` itself only when the
    /// server outlives that too (its wrapper's reader is gone).
    ///
    /// The waits ignore the cancellation of the calling task, so a test cancelled while its server started (or
    /// past its time limit) still stops the server before its slot goes back to the pool.
    static func terminate(_ process: ManagedProcess) async {
        process.closeInput()
        guard await process.waitForExit(timeout: ManagedProcess.shutdownGrace + .seconds(5)) == nil else {
            return
        }
        process.send(.kill)
        _ = await process.waitForExit(timeout: .seconds(5))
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
}
