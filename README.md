# mac-use-mcp

Fast, native Swift MCP server for macOS Computer Use (`ScreenCaptureKit` + `AXUIElement` + `CGEvent`), designed for **T3 Code**, **Claude Code**, and **Antigravity**.

Zero external dependencies, zero internal LLM calls or API keys — your MCP client's model is the brain, and `mac-use-mcp` provides ~100–250ms eyes and hands on macOS.

## Highlights
- **4 focused MCP tools** (`list_windows`, `read_ui`, `observe`, `act`) with compact 1-line UI listings (`#1 tab "WhatsApp" @145,53`) that never truncate.
- **Persistent virtual cursor overlay** (`CoreAnimation` / `NSPanel`, click-through) so you always see what the agent is inspecting, clicking, or typing without losing control of your real mouse.
- **Background-first execution + smart Peek fallback:**
  - Always attempts zero-interference `AXPress` / `AXSetValue` / `postToPid` first (works even on windows in other Spaces via `AXMainWindow` / `AXFocusedWindow`).
  - For visible web/canvas elements that don't expose `AXPress` (e.g., HTML buttons inside Chrome), `MAC_USE_PEEK_FALLBACK=1` performs a ~60ms peek-click/type (waiting if you're holding a mouse button) and immediately restores your physical cursor and previous frontmost app.
  - Set `MAC_USE_STRICT_BACKGROUND=1` if you want to strictly forbid any foreground/mouse fallback.
- **1-turn batched actions:** `act` supports text `target` + `role` resolution and `wait_for` directly, plus verified text readback before any `submit` (no blind retries or duplicate messages).
- **Multi-Space & multi-monitor safe:** locks `window_id` across `observe` → `read_ui` → `act` and validates image bounds.
- **Local privacy & safety:** skips `AXSecureTextField` when reading UI and refuses typing into password fields.

## Requirements
- macOS 14 (Sonoma) or newer
- Swift Command Line Tools (`xcode-select --install`)

## Quick Install (for devs)

```bash
git clone https://github.com/lucianopf/mac-use-mcp.git ~/git/mac-use-mcp
cd ~/git/mac-use-mcp
./scripts/install.sh
```

What `install.sh` does:
1. Builds `mac-use-mcp` in release mode and packages `~/Applications/MacUseMCP.app`.
2. Signs the app with a **stable local code-signing identity** (`MacUseMCP Local Signing` in its own keychain), so future updates preserve macOS Screen Recording & Accessibility permissions without Gatekeeper warnings.
3. Installs the global `mac-use` skill (which delegates desktop UI loops to `claude-sonnet-5-5` at `effort: "low"` for ~20s execution) into `~/.agents/skills/mac-use`, `~/.claude/skills/mac-use`, `~/.codex/skills/mac-use`, and `~/.gemini/config/skills/mac-use`.
4. Checks/requests **Screen Recording** and **Accessibility** permissions.

### Register in T3 Code
Ask any T3 Code agent:
> Add an MCP server named `mac-use` using command `~/Applications/MacUseMCP.app/Contents/MacOS/mac-use-mcp` with env `{"MAC_USE_PEEK_FALLBACK": "1"}`.

*(Or register via `t3_mcp_server_update` with the full expanded path `/Users/<you>/Applications/MacUseMCP.app/Contents/MacOS/mac-use-mcp`.)*

### Register in Claude Code CLI
```bash
claude mcp add --transport stdio mac-use -e MAC_USE_PEEK_FALLBACK=1 -- "$HOME/Applications/MacUseMCP.app/Contents/MacOS/mac-use-mcp"
```

## Environment Variables
| Variable | Default | Description |
|---|---|---|
| `MAC_USE_PEEK_FALLBACK` | `1` | Enable ~60ms peek-click/type with instant mouse & focus restore when `AXPress` is unavailable on visible windows (`0` to disable). |
| `MAC_USE_STRICT_BACKGROUND` | `0` | Set `1` to hard-block `background: false`, `focus_app`, `drag`, and any physical cursor movement. |
| `MAC_USE_CURSOR` | `1` | Set `0` to disable the virtual cursor overlay. |

## Development & Tests
```bash
./scripts/test.sh            # Run Swift unit tests (works with CommandLineTools only)
./scripts/bundle.sh          # Build release + sign build/MacUseMCP.app
./scripts/install.sh         # Rebuild & update ~/Applications/MacUseMCP.app + global skill
```

For signed & notarized team releases using an Apple Developer ID:
```bash
MAC_USE_SIGN_ID="Developer ID Application: Your Org (TEAMID)" ./scripts/bundle.sh
```

### CLI Diagnostics
```bash
~/Applications/MacUseMCP.app/Contents/MacOS/mac-use-mcp --check-permissions
~/Applications/MacUseMCP.app/Contents/MacOS/mac-use-mcp --list-windows
~/Applications/MacUseMCP.app/Contents/MacOS/mac-use-mcp --demo-cursor
```

## Uninstall
```bash
./scripts/uninstall.sh                 # Removes ~/Applications/MacUseMCP.app and global skill
./scripts/uninstall.sh --purge-signing # Also removes the local signing keychain
```
