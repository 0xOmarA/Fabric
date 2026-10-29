/// Which tuwunel a test that owns its server needs: the run folder it is collected in and its `ServerConfiguration`
/// (ES 1.13.1).
///
/// A test that only needs a server to answer gets a tenant of a shared one (`ServerFarm.tenant(_:)`, keyed by the
/// configuration alone); `TuwunelInstance.start` runs a server of its own for the tests that stop, damage or
/// reconfigure it. The configuration's fields are also readable and writable here, so `InstanceVariant(guests:
/// .allowed)` and `variant.tokens` read as before the split.
package struct InstanceVariant: Sendable, Equatable {
    /// The folder under the run directory that collects this instance (`<run>/<suite>/<n>`).
    package var suite: String
    /// What the server is configured to be.
    package var configuration: ServerConfiguration

    /// A variant of `configuration` collected under `suite`.
    package init(suite: String = "harness", configuration: ServerConfiguration) {
        self.suite = suite
        self.configuration = configuration
    }

    /// A variant; every parameter defaults to the plain server.
    package init(
        suite: String = "harness",
        serverName: String = "fabric.test",
        adminRoom: AdminRoom = .created,
        listening: Listening = .ephemeral,
        oauth: OAuthSupport = .disabled,
        sso: SSOSupport = .none,
        tokens: TokenPolicy = .serverDefaults,
        turn: TurnSupport = .none,
        media: MediaPolicy = .serverDefaults,
        previews: PreviewSupport = .disabled,
        bundling: RelationBundling = .serverDefaults,
        database: DatabaseSource = .freshTemplate,
        appservice: AppserviceSupport = .none,
        guests: GuestAccounts = .refused,
        tokenlessReads: TokenlessReads = .serverDefaults
    ) {
        self.suite = suite
        configuration = ServerConfiguration(
            serverName: serverName,
            adminRoom: adminRoom,
            listening: listening,
            oauth: oauth,
            sso: sso,
            tokens: tokens,
            turn: turn,
            media: media,
            previews: previews,
            bundling: bundling,
            database: database,
            appservice: appservice,
            guests: guests,
            tokenlessReads: tokenlessReads)
    }

    /// The server name, `fabric.test` unless a test needs several servers.
    package var serverName: String {
        get { configuration.serverName }
        set { configuration.serverName = newValue }
    }

    /// Whether the admin room exists; admin status needs it.
    package var adminRoom: AdminRoom {
        get { configuration.adminRoom }
        set { configuration.adminRoom = newValue }
    }

    /// How the listening port is chosen.
    package var listening: Listening {
        get { configuration.listening }
        set { configuration.listening = newValue }
    }

    /// Whether the server speaks its native OAuth login.
    package var oauth: OAuthSupport {
        get { configuration.oauth }
        set { configuration.oauth = newValue }
    }

    /// Whether the server brokers to an upstream identity provider.
    package var sso: SSOSupport {
        get { configuration.sso }
        set { configuration.sso = newValue }
    }

    /// Access and refresh token lifetimes.
    package var tokens: TokenPolicy {
        get { configuration.tokens }
        set { configuration.tokens = newValue }
    }

    /// TURN configuration.
    package var turn: TurnSupport {
        get { configuration.turn }
        set { configuration.turn = newValue }
    }

    /// Media limits.
    package var media: MediaPolicy {
        get { configuration.media }
        set { configuration.media = newValue }
    }

    /// URL preview configuration.
    package var previews: PreviewSupport {
        get { configuration.previews }
        set { configuration.previews = newValue }
    }

    /// Whether edits and references arrive bundled in their targets.
    package var bundling: RelationBundling {
        get { configuration.bundling }
        set { configuration.bundling = newValue }
    }

    /// Where the starting database comes from.
    package var database: DatabaseSource {
        get { configuration.database }
        set { configuration.database = newValue }
    }

    /// The application service the server loads, if any.
    package var appservice: AppserviceSupport {
        get { configuration.appservice }
        set { configuration.appservice = newValue }
    }

    /// Whether the server registers guests.
    package var guests: GuestAccounts {
        get { configuration.guests }
        set { configuration.guests = newValue }
    }

    /// Whether the reads that need no token are answered without one (EI T6).
    package var tokenlessReads: TokenlessReads {
        get { configuration.tokenlessReads }
        set { configuration.tokenlessReads = newValue }
    }

    /// The identity of the template database this variant starts from (`ServerConfiguration.templateKey`).
    package var templateKey: String {
        configuration.templateKey
    }
}
