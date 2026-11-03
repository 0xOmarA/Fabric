package import FabricCore
internal import FabricJSON
package import FabricNotify

/// One entry of a shared notification center's journal: what a presenter of the bundle did, or what the user or
/// the test did to the center (PN 4.4: presenters record JSON lines into the test root's one center).
///
/// The delivered list and the permission are the fold of the journal, so every process that shares the file sees
/// one list and one permission, as the bundle's two roles do (F-PN12, F-PN21).
package enum CenterEntry: Sendable, Equatable {
    /// A presenter of build `build` added `request` (replacing a delivered one with the same identifier).
    case add(PresenterRequest, build: BuildStamp, presenter: String)
    /// A presenter removed these identifiers.
    case remove([NotificationIdentifier], presenter: String)
    /// The user removed a notification (swipe, Clear, or a closed ring banner).
    case dismiss(NotificationIdentifier)
    /// The permission changed (System Settings, a prompt's answer, a test).
    case authorization(PresenterAuthorization)
    /// A presenter asked for permission.
    case request(presenter: String)
}

/// The JSON-lines form of journal entries.
extension CenterEntry {
    /// The line's JSON value.
    var jsonValue: JSONValue {
        switch self {
        case .add(let request, let build, let presenter):
            ["op": "add", "build": .string(BuildText.hex(build)), "presenter": .string(presenter), "request": RequestCodec.encode(request)]
        case .remove(let identifiers, let presenter):
            ["op": "remove", "presenter": .string(presenter), "identifiers": .array(identifiers.map { .string($0.rawValue) })]
        case .dismiss(let identifier):
            ["op": "dismiss", "identifier": .string(identifier.rawValue)]
        case .authorization(let value):
            ["op": "authorization", "value": .number(JSONNumber(value.rawValue))]
        case .request(let presenter):
            ["op": "request", "presenter": .string(presenter)]
        }
    }

    /// Decodes one line.
    init(json: JSONView) throws(CenterJournalError) {
        do {
            switch try json.member("op").string() {
            case "add":
                self = .add(
                    try RequestCodec.decode(try json.member("request")), build: try BuildText.stamp(try json.member("build").string()),
                    presenter: try json.member("presenter").string())
            case "remove":
                self = .remove(
                    try json.member("identifiers").elements().map { view throws(CenterJournalError) in try Self.identifier(view) },
                    presenter: try json.member("presenter").string())
            case "dismiss":
                self = .dismiss(try Self.identifier(try json.member("identifier")))
            case "authorization":
                guard let value = PresenterAuthorization(rawValue: try json.member("value").int64()) else {
                    throw CenterJournalError.malformedLine
                }
                self = .authorization(value)
            case "request":
                self = .request(presenter: try json.member("presenter").string())
            default:
                throw CenterJournalError.malformedLine
            }
        } catch let error as CenterJournalError {
            throw error
        } catch {
            throw .malformedLine
        }
    }

    /// An identifier from a JSON string.
    private static func identifier(_ view: JSONView) throws(CenterJournalError) -> NotificationIdentifier {
        do {
            return try NotificationIdentifier(try view.string())
        } catch {
            throw .malformedLine
        }
    }
}

/// The JSON form of a presenter request: every field the presenter maps (PN 1.8.6), with the activation URL as its
/// text and a health tag as its `userInfo` value.
enum RequestCodec {
    /// Encodes a request.
    static func encode(_ request: PresenterRequest) -> JSONValue {
        var members: [JSONObject.Member] = [
            JSONObject.Member(key: "identifier", value: .string(request.identifier.rawValue)),
            JSONObject.Member(key: "thread", value: .string(request.threadIdentifier)),
            JSONObject.Member(key: "category", value: .string(request.category.rawValue)),
            JSONObject.Member(key: "title", value: .string(request.content.title)),
            JSONObject.Member(key: "body", value: .string(request.content.body)),
            JSONObject.Member(key: "sound", value: .string(request.sound.rawValue)),
            JSONObject.Member(key: "interruption", value: .string(request.interruption.rawValue)),
            JSONObject.Member(key: "open", value: .string(request.activation.text)),
            JSONObject.Member(key: "relevance", value: .string(request.relevance.rawValue)),
        ]
        if let subtitle = request.content.subtitle {
            members.append(JSONObject.Member(key: "subtitle", value: .string(subtitle)))
        }
        if case .healthNotice(let tag) = request.marker {
            members.append(JSONObject.Member(key: "health", value: .string(tag.encoded)))
        }
        return .object(JSONObject(members: members))
    }

    /// Decodes a request.
    static func decode(_ json: JSONView) throws(CenterJournalError) -> PresenterRequest {
        do {
            let marker: NotificationMarker =
                if let health = json["health"] { .healthNotice(try HealthNoticeTag(encoded: try health.string())) } else { .plain }
            return PresenterRequest(
                identifier: try NotificationIdentifier(try json.member("identifier").string()), threadIdentifier: try json.member("thread").string(),
                category: try value(NotificationCategory.self, json.member("category")),
                content: RenderedNotificationText(
                    title: try json.member("title").string(), subtitle: try json["subtitle"].map { view throws(JSONDecodingError) in try view.string() },
                    body: try json.member("body").string()),
                sound: try value(NotificationSound.self, json.member("sound")), interruption: try value(Interruption.self, json.member("interruption")),
                activation: try ActivationURL(parsing: try json.member("open").string()),
                relevance: try value(NotificationRelevanceScore.self, json.member("relevance")), marker: marker)
        } catch {
            throw .malformedLine
        }
    }

    /// A string-backed enum.
    private static func value<Value: RawRepresentable>(_ type: Value.Type, _ json: JSONView) throws(CenterJournalError) -> Value
    where Value.RawValue == String {
        guard let text = try? json.string(), let value = Value(rawValue: text) else {
            throw .malformedLine
        }
        return value
    }
}

/// Build stamps as hex text.
enum BuildText {
    /// The stamp's bytes in lower-case hex.
    static func hex(_ build: BuildStamp) -> String {
        build.bytes.map { byte in
            let digits = Array("0123456789abcdef")
            return String([digits[Int(byte >> 4)], digits[Int(byte & 0x0F)]])
        }.joined()
    }

    /// The stamp of hex text.
    static func stamp(_ text: String) throws(CenterJournalError) -> BuildStamp {
        let digits = Array(text.utf8)
        guard digits.count.isMultiple(of: 2) else {
            throw .malformedLine
        }
        var bytes: [UInt8] = []
        var index = 0
        while index < digits.count {
            guard let high = nibble(digits[index]), let low = nibble(digits[index + 1]) else {
                throw .malformedLine
            }
            bytes.append(high << 4 | low)
            index += 2
        }
        return BuildStamp(bytes: bytes)
    }

    /// The value of one hex digit.
    private static func nibble(_ digit: UInt8) -> UInt8? {
        switch digit {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): digit - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): digit - UInt8(ascii: "a") + 10
        default: nil
        }
    }
}

/// Why a journal could not be read or written.
package enum CenterJournalError: Error, Sendable, Equatable {
    /// A line is not a journal entry.
    case malformedLine
    /// The journal file could not be opened, locked, read or written.
    case fileUnavailable
    /// The writer's crash world is dead: the process it stands for is gone and writes nothing more.
    case writerDead
}
