import AppKit
import Foundation
import MacUseCore
import MacUseSystem

@main
struct MacUseCLI {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())

        if args.contains("--help") || args.contains("-h") {
            print("""
            mac-use-mcp — Native macOS Computer Use MCP server (stdio + virtual cursor overlay)

            Usage:
              mac-use-mcp                       Run MCP JSON-RPC 2.0 server over stdio
              mac-use-mcp --check-permissions   Check Screen Recording and Accessibility permissions
              mac-use-mcp --request-permissions Prompt macOS for Screen Recording and Accessibility
              mac-use-mcp --list-windows        Print visible windows across Spaces and exit
              mac-use-mcp --demo-cursor         Animate the virtual cursor overlay for 2 seconds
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
            let sem = DispatchSemaphore(value: 0)
            Task.detached {
                let engine = ComputerUseEngine()
                let res = await engine.callTool(name: "list_windows", arguments: [:])
                for c in res.content {
                    if case .text(let t) = c { print(t) }
                }
                sem.signal()
            }
            sem.wait()
            return
        }

        // Start AppKit accessory app on the main thread so the virtual cursor NSPanel
        // renders smoothly at 60fps without appearing in the Dock or stealing focus.
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        if args.contains("--demo-cursor") {
            Task.detached {
                VirtualCursorOverlay.shared.move(to: CGPoint(x: 320, y: 260), label: "MacUse Ready", clickRipple: true)
                try? await Task.sleep(nanoseconds: 600_000_000)
                VirtualCursorOverlay.shared.move(to: CGPoint(x: 560, y: 360), label: "Click target", clickRipple: true)
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                DispatchQueue.main.async { exit(0) }
            }
            app.run()
            return
        }

        let engine = ComputerUseEngine()
        let server = MCPServer(
            name: "mac-use-mcp",
            version: "0.3.2",
            instructions: ComputerUseEngine.instructions,
            router: engine
        )

        Task.detached(priority: .userInitiated) {
            await server.runStdio()
            DispatchQueue.main.async {
                exit(0)
            }
        }

        app.run()
    }
}
