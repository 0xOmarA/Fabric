import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// BB-A18 `requestsAreLocaleIndependent` (C105, BB 8.6; PLAN W13.2's locale suite): what Fabric sends never depends on
/// the Mac's language or region. The same session runs four times, each in an app `FabricHost` started in one locale
/// (`--locale`, which sets the process's region and first language as a Mac set to them does): `en_US_POSIX`, the
/// baseline, then `tr_TR` (dotless i, comma decimals), `ar_EG` and `fa_IR` (their own digits, right to left). Each run
/// is a new user of the same tuwunel, on a Mac of its own (`ProcessRig.anotherMac`: its own registry, stores and
/// keychain file, so no host starts with an earlier run's account and syncs it into this run's requests), in front of
/// its own fault-proxy listener, which keeps every request byte as it arrived (`FaultProxy.captureWire()`): the
/// sign-in sheet's discovery and a refused email sign-in with capital I's, the password sign-in, the first sync and
/// the key upload, a message with digits and Turkish letters, a profile, the room directory, a page of history and a
/// long poll that ends on the listener's clock.
///
/// A run's requests are compared with the baseline's after the values that differ between any two runs are replaced
/// by their names (`LocaleWire.normalized`): the user, room, device, tokens and listener port of the run, transaction
/// IDs, server-issued positions, event IDs, key material and the sign-in page's random reset probe password. Everything
/// Fabric formats itself stays: numbers, words, booleans, header names and values, JSON layout, and the filters Fabric
/// sends inline in its `/sync`, `/messages` and `/context` queries (`SyncFilter`, the lazy-members filter), whose
/// timeline limits are Fabric's own numbers (the run's room and user in them are named like any other of its values).
///
/// The comparison is of what Fabric wrote, piece by piece (`LocaleWire.pieces`): for each method and path, its request
/// line, every query parameter, every header line and its body. A locale that changed one byte of any of them adds a
/// piece the baseline never sent, and one that dropped something leaves a baseline piece unsent. How many times a
/// request went, and which pieces one request combined, follow the server's timing, not the locale: a run whose server
/// answered a long poll a moment later sends one more `/sync`, or catches up with a `timeout=0` from a position, and
/// sends no piece the baseline did not.
@Suite(.scratchDirectory)
struct LocaleIndependenceSystemTests {
    /// Every run sent the baseline's pieces and no other: no path, query parameter, header or body differs in any
    /// locale. Each
    /// host ran in its locale (its preferred language is the locale's, and Foundation writes 1234.5 differently than
    /// in the baseline), every request it sent was kept, and every request carries `Accept-Language: *`.
    @Test func requestsAreLocaleIndependent() async throws {
        try await ProcessRig.with { rig in
            // Arrange
            var runs: [LocaleRun] = []

            // Act
            for locale in LocaleWire.locales {
                runs.append(try await LocaleWire.run(locale, on: rig))
            }

            // Assert
            let baseline = try #require(runs.first)
            #expect(baseline.requests.count >= LocaleWire.leastRequests, "\(baseline.requests.map(\.target))")
            for run in runs {
                #expect(run.keptEveryRequest, "\(run.locale): the listener logged requests it did not keep")
                #expect(run.languages.first == LocaleWire.language(of: run.locale), "\(run.locale): \(run.languages)")
                #expect(run.requests.allSatisfy { $0.header("Accept-Language") == "*" }, "\(run.locale): \(LocaleWire.languageHeaders(of: run))")
                #expect(run.refusedEmailSignIn, "\(run.locale): the email sign-in's request was not sent")
                guard run.locale != baseline.locale else {
                    continue
                }
                #expect(run.number != baseline.number, "\(run.locale) formats 1234.5 as the baseline does: \(run.number)")
                let difference = LocaleWire.difference(of: run, from: baseline)
                #expect(difference.isEmpty, "\(run.locale) differs from \(baseline.locale):\n\(difference)")
            }
        }
    }
}

/// One host's session in one locale.
struct LocaleRun: Sendable {
    /// The locale the host ran in.
    let locale: String
    /// Its preferred languages, as it reported them.
    let languages: [String]
    /// 1234.5 as its Foundation wrote it.
    let number: String
    /// Every request its listener kept, in arrival order.
    let requests: [WireRequest]
    /// The run's own values, which `LocaleWire.normalized` names.
    let values: LocaleRunValues
    /// Whether the listener kept as many requests as it logged.
    let keptEveryRequest: Bool
    /// Whether the refused email sign-in reached the server.
    let refusedEmailSignIn: Bool
}

/// The values one run's requests carry that no other run's do.
struct LocaleRunValues: Sendable {
    /// The user.
    let user: String
    /// The room the user made before signing in.
    let room: String
    /// What the password sign-in answered: device, access token and refresh token (the last when issued).
    let issued: [String]
    /// The listener's `127.0.0.1:<port>`.
    let authority: String
}

/// The session each locale runs and the comparison of what it sent.
enum LocaleWire {
    /// The baseline first, then the locales of BB-A18.
    static let locales = ["en_US_POSIX", "tr_TR", "ar_EG", "fa_IR"]

    /// The message the host sends: digits, a time, a thousands figure and Turkish letters, whose bytes are the user's and
    /// must arrive as typed.
    static let message = "İstanbul'da saat 10:30, 1.234 kişi; IRMAK ılık"

    /// The email the refused sign-in types: capital I's, which a locale-aware lowercasing would turn into dotless ı.
    static let email = "IRIS.ILIK@EXAMPLE.ORG"

    /// The fewest requests the baseline sends: the sheet's discovery, both sign-ins, the first sync, the key upload, the
    /// message, the profile, the directory, the history page and the long polls.
    static let leastRequests = 10

    /// The language tag the host prefers first in `locale` (`HostLocale.language`).
    static func language(of locale: String) -> String {
        locale.split(separator: "_").prefix(2).joined(separator: "-")
    }

    /// Runs the session in `locale` on a new host, on a Mac of its own, with a new user, and returns what the host sent.
    static func run(_ locale: String, on rig: ProcessRig) async throws -> LocaleRun {
        let user = try await rig.tenant.registerUser(prefix: "locale")
        let room = try await rig.room(createdBy: user, joining: [])
        let mac = try rig.anotherMac(named: "locale-\(locale)")
        let host = try await rig.launch(.app, on: mac, arguments: ["--locale", locale])
        try await host.listener.captureWire()
        try await host.listener.addRule(.exactPath("/_matrix/client/v3/login", method: .post), .record)
        let status = try await host.command("status", [:])
        let homeserver = host.listener.url.absoluteString
        let refused = try? await host.command(
            "signIn", ["homeserver": .string(homeserver), "user": .string(email), "password": "not-the-password"])
        let signedIn = try await host.command(
            "signIn", ["homeserver": .string(homeserver), "user": .string(user.userID.rawValue), "password": .string(user.password)])
        let account = try signedIn.decode(AccountKey.self, at: "account")
        try await host.waitForOwning(account)
        try await rig.settle()
        try await host.command("compose", ["account": .string(account.rawValue), "room": .string(room.rawValue), "text": .string(message)])
        try await rig.settle()
        try await host.command("profile", ["account": .string(account.rawValue), "user": .string(user.userID.rawValue)])
        try await host.command("directory", ["account": .string(account.rawValue)])
        try await host.command("paginate", ["account": .string(account.rawValue), "room": .string(room.rawValue), "pages": 1, "visibleItems": 30])
        try await rig.settle()
        try await rig.advance(by: .seconds(30))
        try await rig.settle()
        let issued = try await self.issued(by: host.listener)
        let logged = try await host.listener.log()
        let requests = try await host.listener.wire()
        try await host.quit()
        return LocaleRun(
            locale: locale, languages: (try? status.decode([String].self, at: "languages")) ?? [],
            number: (try? status.decode(String.self, at: "number")) ?? "", requests: requests,
            values: LocaleRunValues(
                user: user.userID.rawValue, room: room.rawValue, issued: issued, authority: host.listener.url.host().map { "\($0):\(host.listener.url.port ?? 0)" } ?? ""),
            keptEveryRequest: logged.map(\.index) == requests.map(\.index),
            refusedEmailSignIn: refused == nil && requests.contains { $0.path == "/_matrix/client/v3/login" && String(decoding: $0.body, as: UTF8.self).contains("m.id.thirdparty") })
    }

    /// The device, access token and refresh token the password sign-in's answer issued, read from the answer the
    /// listener recorded.
    static func issued(by listener: FaultProxy) async throws -> [String] {
        try await listener.recordedResponses().filter { $0.status == 200 }.flatMap { response -> [String] in
            let root = try JSONDocument.parse(Array(response.body.utf8)).root
            return ["device_id", "access_token", "refresh_token"].compactMap { try? root.decode(String.self, at: JSONKey($0)) }
        }
    }

    /// The `Accept-Language` values a run's requests carried, for a failure message.
    static func languageHeaders(of run: LocaleRun) -> Set<String> {
        Set(run.requests.map { $0.header("Accept-Language") ?? "(none)" })
    }

    /// The pieces `run` sent that the baseline did not, and the baseline's that `run` did not, with both runs' request
    /// lines in order, as text; empty when both sent the same pieces.
    static func difference(of run: LocaleRun, from baseline: LocaleRun) -> String {
        let ours = pieces(of: run)
        let theirs = pieces(of: baseline)
        let extra = ours.subtracting(theirs).sorted()
        let missing = theirs.subtracting(ours).sorted()
        guard !extra.isEmpty || !missing.isEmpty else {
            return ""
        }
        let sequences = [run, baseline].map { side in
            "\(side.locale) sent, in order:\n" + side.requests.map { requestLine(of: normalized($0, values: side.values)) }.joined(separator: "\n")
        }
        return (extra.map { "only in \(run.locale): \($0)" } + missing.map { "only in \(baseline.locale): \($0)" } + sequences)
            .joined(separator: "\n---\n")
    }

    /// Every piece a run's requests carried, normalized: per method and path, the request line, each query parameter,
    /// each header line and the body.
    static func pieces(of run: LocaleRun) -> Set<String> {
        Set(run.requests.flatMap { pieces(of: normalized($0, values: run.values)) })
    }

    /// The pieces of one normalized request, each prefixed with its method and path.
    static func pieces(of normalized: String) -> [String] {
        let sections = normalized.components(separatedBy: "\n\n")
        let head = sections[0].split(separator: "\n").map(String.init)
        let body = sections.dropFirst().joined(separator: "\n\n")
        let line = head.first ?? ""
        let words = line.split(separator: " ").map(String.init)
        let target = words.count > 1 ? words[1] : ""
        let parts = target.split(separator: "?", maxSplits: 1).map(String.init)
        let place = "\(words.first ?? "") \(parts.first ?? "")"
        let query = parts.count > 1 ? parts[1].split(separator: "&").map { "\(place) ?\($0)" } : []
        let headers = head.dropFirst().map { "\(place) \($0)" }
        return ["\(place) \(words.last ?? "")"] + query + headers + (body.isEmpty ? [] : ["\(place) body \(body)"])
    }

    /// The request line of a normalized request: its first line.
    static func requestLine(of normalized: String) -> String {
        normalized.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? normalized
    }

    /// `request` as text (request line, header lines in name order, body as UTF-8) with the values that differ between
    /// runs named: the run's own (`values`), access tokens, transaction IDs, server-issued positions (`since`, `from`
    /// and `to`; a `filter` is Fabric's own JSON and stays), event IDs, the body's length, key material and the reset
    /// probe's password.
    static func normalized(_ request: WireRequest, values: LocaleRunValues) -> String {
        var text = "\(request.method) \(request.target) HTTP/\(request.version)\n"
        text += request.headers.map { "\($0.name): \($0.value)" }.sorted().joined(separator: "\n")
        text += "\n\n" + String(decoding: request.body, as: UTF8.self)
        let named: [(String, String)] =
            values.issued.enumerated().map { ($0.element, "<issued\($0.offset)>") } + [
                (values.user, "<user>"), (values.room, "<room>"), (values.authority, "<authority>"),
            ]
        for (value, name) in named.sorted(by: { $0.0.count > $1.0.count }) where !value.isEmpty {
            text = text.replacingOccurrences(of: value, with: name)
            text = text.replacingOccurrences(of: encoded(value), with: name)
        }
        for (pattern, name) in masks {
            text = text.replacingOccurrences(of: pattern, with: name, options: .regularExpression)
        }
        return text
    }

    /// The patterns that name what differs between any two runs whatever the locale, each with its replacement.
    static let masks: [(String, String)] = [
        (#"(?m)^(Authorization: Bearer ).+$"#, "$1<token>"),
        (#"("new_password":)"(?:[^"\\]|\\.)*""#, "$1\"<random>\""),
        (#"((?:ed25519|curve25519|signed_curve25519):)[A-Za-z0-9+/]{32,}"#, "$1<key>"),
        (#"(/send(?:ToDevice)?/[^/?\s]+/)[^/?\s]+"#, "$1<txn>"),
        (#"([?&](?:since|from|to)=)[^&\s]+"#, "$1<position>"),
        (#"(?:\$|%24)[A-Za-z0-9_+/\-]{16,}(?::[A-Za-z0-9.\-]+)?"#, "<event>"),
        (#"(?m)^(Content-Length): \d+$"#, "$1: <length>"),
        (#""[A-Za-z0-9+/_\-]{32,}={0,2}""#, "\"<key>\""),
    ]

    /// `value` percent-encoded as a path segment: every byte but the unreserved ones (`!`, `@` and `:` included).
    static func encoded(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")) ?? value
    }
}
