# mac-use-mcp

Fast, native Swift MCP server for macOS Computer Use (ScreenCaptureKit + Accessibility + CGEvent), built for T3 Code and MCP clients.

## Features
- **4 focused MCP tools** (`list_windows`, `read_ui`, `observe`, `act`) — low schema overhead, fast tool selection.
- **Window-independent capture**: `observe(app="Google Chrome")` captures a window via `ScreenCaptureKit` even when covered by another window.
- **Direct AX interaction**: `act` with `element_id` tries direct `AXPress`/`AXSelected` first (<5ms, no cursor hijack), falling back to `focus_app` + `CGEvent`.
- **Ultra-compact output**: `#1 tab "WhatsApp" @145,53` — never truncates tool output.
- **Built-in local safety**: skips `AXSecureTextField` when reading UI and refuses typing into password fields.

## Build & Sign
```bash
chmod +x scripts/bundle.sh
./scripts/bundle.sh
```
This produces `build/MacUseMCP.app` signed with a stable local identity so macOS Screen Recording and Accessibility permissions persist across rebuilds.

## Permissions
Grant **Screen Recording** and **Accessibility** to `MacUseMCP.app` (or the host app running the MCP):
```bash
build/MacUseMCP.app/Contents/MacOS/mac-use-mcp --request-permissions
build/MacUseMCP.app/Contents/MacOS/mac-use-mcp --check-permissions
```
