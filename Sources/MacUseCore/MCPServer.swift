import Foundation

public struct MCPToolDefinition: Sendable {
    public let name: String
    public let description: String
    public let inputSchema: JSONValue

    public init(name: String, description: String, inputSchema: JSONValue) {
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
    }

    public func toJSON() -> JSONValue {
        .object([
            "name": .string(name),
            "description": .string(description),
            "inputSchema": inputSchema,
        ])
    }
}

public enum MCPContent: Equatable, Sendable {
    case text(String)
    case image(base64: String, mimeType: String)

    public func toJSON() -> JSONValue {
        switch self {
        case .text(let s):
            return .object(["type": .string("text"), "text": .string(s)])
        case .image(let data, let mime):
            return .object(["type": .string("image"), "data": .string(data), "mimeType": .string(mime)])
        }
    }
}

public struct MCPToolResult: Equatable, Sendable {
    public let content: [MCPContent]
    public let isError: Bool

    public init(content: [MCPContent], isError: Bool = false) {
        self.content = content
        self.isError = isError
    }

    public static func text(_ text: String, isError: Bool = false) -> MCPToolResult {
        MCPToolResult(content: [.text(text)], isError: isError)
    }

    public func toJSON() -> JSONValue {
        .object([
            "content": .array(content.map { $0.toJSON() }),
            "isError": .bool(isError),
        ])
    }
}

public protocol MCPToolRouter: Sendable {
    var tools: [MCPToolDefinition] { get }
    func callTool(name: String, arguments: [String: JSONValue]) async -> MCPToolResult
}

/// Spec-compliant MCP stdio JSON-RPC 2.0 server (newline-delimited JSON).
public final class MCPServer: @unchecked Sendable {
    public let name: String
    public let version: String
    public let instructions: String
    public let router: MCPToolRouter

    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.withoutEscapingSlashes]
        return e
    }()
    private let decoder = JSONDecoder()

    public init(
        name: String = "mac-use-mcp",
        version: String = "0.1.0",
        instructions: String,
        router: MCPToolRouter
    ) {
        self.name = name
        self.version = version
        self.instructions = instructions
        self.router = router
    }

    /// Handle one decoded JSON-RPC request object; returns nil for notifications.
    public func handleMessage(_ lineData: Data) async -> Data? {
        let trimmed = lineData.drop(while: { $0 == 0x20 || $0 == 0x09 || $0 == 0x0D || $0 == 0x0A })
        if trimmed.isEmpty { return nil }

        let msg: JSONValue
        do {
            msg = try decoder.decode(JSONValue.self, from: Data(trimmed))
        } catch {
            return encodeResponse(id: .null, error: (-32700, "Parse error: \(error.localizedDescription)"))
        }

        guard case .object(let obj) = msg else {
            return encodeResponse(id: .null, error: (-32600, "Invalid Request"))
        }

        let id = obj["id"]
        guard let method = obj["method"]?.stringValue else {
            // Ignore unsolicited responses.
            return nil
        }

        // Notifications have no "id" and must not receive a response.
        if id == nil {
            return nil
        }
        let reqID = id!
        let params = obj["params"]?.objectValue ?? [:]

        switch method {
        case "initialize":
            let requestedVersion = params["protocolVersion"]?.stringValue ?? "2024-11-05"
            let result: JSONValue = .object([
                "protocolVersion": .string(requestedVersion),
                "capabilities": .object([
                    "tools": .object(["listChanged": .bool(false)]),
                ]),
                "serverInfo": .object([
                    "name": .string(name),
                    "version": .string(version),
                ]),
                "instructions": .string(instructions),
            ])
            return encodeResponse(id: reqID, result: result)

        case "ping":
            return encodeResponse(id: reqID, result: .object([:]))

        case "tools/list":
            let list = router.tools.map { $0.toJSON() }
            return encodeResponse(id: reqID, result: .object(["tools": .array(list)]))

        case "tools/call":
            guard let toolName = params["name"]?.stringValue else {
                return encodeResponse(id: reqID, error: (-32602, "Missing tool name"))
            }
            let args = params["arguments"]?.objectValue ?? [:]
            let result = await router.callTool(name: toolName, arguments: args)
            return encodeResponse(id: reqID, result: result.toJSON())

        case "resources/list":
            return encodeResponse(id: reqID, result: .object(["resources": .array([])]))

        case "prompts/list":
            return encodeResponse(id: reqID, result: .object(["prompts": .array([])]))

        default:
            return encodeResponse(id: reqID, error: (-32601, "Method not found: \(method)"))
        }
    }

    private func encodeResponse(id: JSONValue, result: JSONValue) -> Data {
        let payload: JSONValue = .object([
            "jsonrpc": .string("2.0"),
            "id": id,
            "result": result,
        ])
        return (try? encoder.encode(payload)) ?? Data()
    }

    private func encodeResponse(id: JSONValue, error: (Int, String)) -> Data {
        let payload: JSONValue = .object([
            "jsonrpc": .string("2.0"),
            "id": id,
            "error": .object([
                "code": .int(error.0),
                "message": .string(error.1),
            ]),
        ])
        return (try? encoder.encode(payload)) ?? Data()
    }

    /// Blocking stdio event loop reading newline-delimited JSON-RPC from stdin and writing to stdout.
    public func runStdio() async {
        let stdin = FileHandle.standardInput
        let stdout = FileHandle.standardOutput
        var buffer = Data()

        while true {
            let chunk = stdin.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)

            while let newlineIdx = buffer.firstIndex(of: 0x0A) {
                let lineData = buffer[..<newlineIdx]
                buffer.removeSubrange(...newlineIdx)
                if let reply = await handleMessage(Data(lineData)), !reply.isEmpty {
                    var framed = reply
                    framed.append(0x0A)
                    stdout.write(framed)
                }
            }
        }
    }
}
