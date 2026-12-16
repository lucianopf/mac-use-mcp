import Foundation
import MacUseCore
import MacUseSystem

private func eprint(_ s: String) {
    if let data = (s + "\n").data(using: .utf8) {
        FileHandle.standardError.write(data)
    }
}

@main
struct MacUseCLI {
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())

        if args.contains("--help") || args.contains("-h") {
            print("""
            mac-use-mcp — Native macOS Computer Use MCP server (stdio)

            Usage:
              mac-use-mcp                       Run MCP JSON-RPC 2.0 server over stdio
              mac-use-mcp --check-permissions   Check Screen Recording and Accessibility permissions
              mac-use-mcp --request-permissions Prompt macOS for Screen Recording and Accessibility
              mac-use-mcp --list-windows        Print visible windows and exit
            """)
            return
        }

        if args.contains("--check-permissions") {
            let status = Permissions.check()
            print("screen_recording=\(status.screenRecording ? "granted" : "missing")")
            print("accessibility=\(status.accessibility ? "granted" : "missing")")
            exit(status.allGranted ? 0 : 1)
        }

        if args.contains("--request-permissions") {
            let status = Permissions.requestInteractive()
            print("screen_recording=\(status.screenRecording ? "granted" : "missing")")
            print("accessibility=\(status.accessibility ? "granted" : "missing")")
            return
        }

        if args.contains("--list-windows") {
            let engine = ComputerUseEngine()
            let res = await engine.callTool(name: "list_windows", arguments: [:])
            for c in res.content {
                if case .text(let t) = c { print(t) }
            }
            return
        }

        let engine = ComputerUseEngine()
        let server = MCPServer(
            name: "mac-use-mcp",
            version: "0.1.0",
            instructions: ComputerUseEngine.instructions,
            router: engine
        )
        await server.runStdio()
    }
}
