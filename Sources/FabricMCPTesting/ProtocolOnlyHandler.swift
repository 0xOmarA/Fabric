package import FabricCore
import FabricJSON
package import FabricMCP
import CryptoKit
package import Foundation

/// The protocol-only handler (agent access 17.3, W12.10): a small fake `MCPHandler` with no Fabric domain behind it,
/// served by `FabricHost --mcp-protocol-only` and the platform suite's probe listener, so the third-party SDK can drive
/// the protocol layer, the relay and the transport before the real server is composed (W12.7e).
///
/// Tools: `echo` answers the byte count and SHA-256 of its `payload` argument, so a request near the 5 MiB inbound
/// bound is checked end to end. Resources: `fabric://protocol/blob/{bytes}` answers that many bytes of a fixed pattern
/// as a blob, up to 4 MiB, so the chunked relay carries a reply near the outbound bound.
package struct ProtocolOnlyHandler: MCPHandler {
    /// The handler.
    package init() {}

    /// The blob template.
    private static let blobTemplate = try? URITemplate("fabric://protocol/blob/{bytes}")

    /// The largest blob served.
    package static let maximumBlobBytes = 4 * 1024 * 1024

    /// The bytes of a blob of `count` bytes: byte `i` is `i % 251`.
    package static func blob(count: Int) -> Data {
        Data((0..<count).map { UInt8($0 % 251) })
    }

    /// Fixed server info.
    package func describe(for peer: PeerContext) async -> ServerDescription {
        ServerDescription(
            info: ServerInfo(name: "fabric", title: "Fabric", version: "0.0-protocol"),
            instructions: "Fabric's protocol-only test server. Call echo; read fabric://protocol/blob/{bytes}.",
            icon: ServerIcon(dataURI: Self.icon, sizes: "1x1"))
    }

    /// The one tool.
    package func listTools(for peer: PeerContext, page: ListPage) async throws(MCPFault) -> ToolListing {
        guard page.cursor == nil else {
            throw MCPFault(code: .invalidParams, message: "Invalid cursor.")
        }
        let input: JSONValue = [
            "type": "object",
            "properties": ["payload": ["type": "string", "description": "Any text."]],
            "required": ["payload"],
            "additionalProperties": false,
        ]
        let output: JSONValue = [
            "type": "object",
            "properties": ["bytes": ["type": "integer"], "sha256": ["type": "string"]],
            "required": ["bytes", "sha256"],
            "additionalProperties": false,
        ]
        let echo = ToolDescriptor(
            name: "echo", title: "Echo", description: "Answers the size and SHA-256 of payload.", inputSchema: input,
            outputSchema: output, annotations: ["readOnlyHint": true, "openWorldHint": false])
        return ToolListing(tools: [echo], next: nil)
    }

    /// `echo`, or a tool error for anything else.
    package func callTool(_ call: ToolCall, for peer: PeerContext) async -> CallOutcome {
        guard call.name == "echo", let payload = try? call.arguments?["payload"]?.string() else {
            return .complete(
                ToolResultBody(
                    content: [.text("invalid_argument: echo needs payload.")], structured: nil, status: .error,
                    meta: ["app.fabric/error": ["code": "invalid_argument", "retryable": false]]))
        }
        let bytes = Data(payload.utf8)
        let digits = Array("0123456789abcdef")
        let digest = String(SHA256.hash(data: bytes).flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 0x0F)]] })
        let structured: JSONValue = ["bytes": .number(JSONNumber(bytes.count)), "sha256": .string(digest)]
        return .complete(
            ToolResultBody(content: [.text(String(decoding: structured.encoded(), as: UTF8.self))], structured: structured, status: .success, meta: [:]))
    }

    /// No listed resources.
    package func listResources(for peer: PeerContext, page: ListPage) async throws(MCPFault) -> ResourceListing {
        ResourceListing(resources: [], next: nil)
    }

    /// The blob template.
    package func listResourceTemplates(for peer: PeerContext, page: ListPage) async throws(MCPFault) -> ResourceTemplateListing {
        ResourceTemplateListing(
            templates: [["uriTemplate": "fabric://protocol/blob/{bytes}", "name": "blob", "mimeType": "application/octet-stream"]],
            next: nil)
    }

    /// A blob of the asked size.
    package func readResource(_ read: ResourceReadRequest, for peer: PeerContext) async -> ReadOutcome {
        guard let template = Self.blobTemplate, let values = try? template.match(read.uri), let text = values["bytes"],
            let count = Int(text), count >= 0
        else {
            return .notFound
        }
        guard count <= Self.maximumBlobBytes else {
            return .failed(MCPFault(code: .tooLarge, message: "The blob is larger than Fabric sends.", data: ["code": "too_large"]))
        }
        let contents: JSONValue = [
            "uri": .string(read.uri), "mimeType": "application/octet-stream", "blob": .string(Self.blob(count: count).base64EncodedString()),
        ]
        return .contents([contents], lifetime: .uncached)
    }

    /// No prompts.
    package func listPrompts(for peer: PeerContext, page: ListPage) async throws(MCPFault) -> PromptListing {
        PromptListing(prompts: [], next: nil)
    }

    /// Every prompt is unknown.
    package func getPrompt(_ get: PromptGetRequest, for peer: PeerContext) async throws(MCPFault) -> PromptResult {
        throw MCPFault(code: .invalidParams, message: "Unknown prompt.")
    }

    /// Nothing ever changes: a stream that never yields and ends only when its reader is cancelled.
    package func changes(for peer: PeerContext, interest: ChangeInterest) async -> TrackedStream<ServerChange> {
        TrackedStream<ServerChange>.makeStream().stream
    }

    /// A 1-pixel transparent PNG.
    private static let icon =
        "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII="
}
