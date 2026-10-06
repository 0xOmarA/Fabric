internal import FabricJSON

/// One control line on the host's standard input, in the JSON-lines shape of the harness's counterparts (ES 1.13.2):
/// `{"id": 7, "cmd": "advanceClock", "args": {"milliseconds": 600000}}`.
struct ControlRequest: Sendable {
    /// The command's id, echoed in its answer.
    let id: Int64
    /// The command's name.
    let command: String
    /// Its arguments object (empty when absent).
    let arguments: JSONView

    /// Parses one line.
    static func parse(_ line: String) throws(ControlLineFailure) -> ControlRequest {
        let document: JSONDocument
        do {
            document = try JSONDocument.parse(Array(line.utf8))
        } catch {
            throw ControlLineFailure(id: nil, failure: .badRequest("not a JSON line"))
        }
        let root = document.root
        guard let id = root[JSONKey("id")].flatMap({ try? $0.int64() }) else {
            throw ControlLineFailure(id: nil, failure: .badRequest("a command needs an integer id"))
        }
        guard let command = root[JSONKey("cmd")].flatMap({ try? $0.string() }) else {
            throw ControlLineFailure(id: id, failure: .badRequest("a command needs a cmd"))
        }
        let arguments: JSONView
        if let given = root[JSONKey("args")] {
            arguments = given
        } else {
            do {
                arguments = try JSONDocument.parse(Array("{}".utf8)).root
            } catch {
                throw ControlLineFailure(id: id, failure: .badRequest("empty arguments"))
            }
        }
        return ControlRequest(id: id, command: command, arguments: arguments)
    }
}

/// A line that could not be read as a command, with the id when it had one.
struct ControlLineFailure: Error, Sendable {
    /// The line's id, when it parsed that far.
    let id: Int64?
    /// What was wrong.
    let failure: ControlFailure
}

/// Argument decoding of control lines: a missing or malformed member becomes a `bad_request` answer naming the command
/// and the member, never a crash or a silent default.
extension JSONView {
    /// The member `key` decoded as `T`, or a bad-request failure naming the command and the member.
    func required<T: JSONDecodable>(_ type: T.Type, _ key: JSONKey, of command: String) throws(ControlFailure) -> T {
        do {
            return try decode(type, at: key)
        } catch {
            throw .badRequest("\(command) needs \(key.rawValue)")
        }
    }

    /// The member `key` decoded as `T` when present, or a bad-request failure when present but malformed.
    func optional<T: JSONDecodable>(_ type: T.Type, _ key: JSONKey, of command: String) throws(ControlFailure) -> T? {
        guard let member = self[key], !member.isNull else {
            return nil
        }
        do {
            return try member.decode(type)
        } catch {
            throw .badRequest("\(command) has a malformed \(key.rawValue)")
        }
    }
}
