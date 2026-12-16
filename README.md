<div align="center">

# mac-use-mcp

**Native Swift MCP server for macOS computer use.**
No API keys. No internal LLM. Zero external dependencies.

![macOS 14+](https://img.shields.io/badge/macOS-14%2B-111827?style=flat-square&logo=apple&logoColor=white)
![Swift](https://img.shields.io/badge/Swift-Native-F05138?style=flat-square&logo=swift&logoColor=white)
![MCP](https://img.shields.io/badge/MCP-stdio-10B981?style=flat-square)
![License](https://img.shields.io/badge/License-MIT-374151?style=flat-square)

<br />

<img src="docs/demo.gif" alt="Real macOS capture of mac-use-mcp automating Calculator and TextEdit in the background while the MCP client stays focused" width="900" />

</div>

---

Your MCP client's model does the reasoning. `mac-use-mcp` exposes macOS `ScreenCaptureKit`, `AXUIElement`, and `CGEvent` over stdio so agents can inspect and control desktop apps in ~100–250 ms without hijacking your focus or cursor.

## How it works

```mermaid
flowchart LR
    Client["MCP Client<br/>(T3 Code / Claude Code)"] -- "JSON-RPC stdio" --> Server["mac-use-mcp<br/>(Swift binary)"]

    Server --> Eyes["Inspect<br/>AXUIElement + ScreenCaptureKit"]
    Server --> Hands["Act (background first)<br/>AXPress · AXSetValue · postToPid"]
    Server --> Overlay["Virtual Cursor Overlay<br/>Click-through NSPanel"]

    Hands -. "No AXPress on visible web/canvas?" .-> Peek["Peek Fallback (~60 ms)<br/>Click/type + restore cursor & focus"]
```

- **Background first:** tries `AXPress`, `AXSetValue`, and `postToPid` before touching focus or the mouse. Works across Spaces via `AXMainWindow` / `AXFocusedWindow`.
- **Automatic peek fallback:** when a visible web or canvas control (such as Chrome DOM buttons) does not expose `AXPress`, `MAC_USE_PEEK_FALLBACK=1` waits if you are holding a mouse button, clicks or types in ~60 ms, and immediately restores your physical cursor and previous frontmost app.
- **Verified writes:** `type` reads back the field via AX before `submit` fires, avoiding blind retries and duplicate messages.
- **Always visible:** a click-through CoreAnimation virtual cursor shows what the agent is inspecting, clicking, or typing without moving your real pointer.
- **Password safe:** `read_ui` skips `AXSecureTextField` and `act` refuses to type into password inputs.

## Tools

| Tool | Purpose |
| --- | --- |
| `list_windows` | Lists open windows with PID, `window_id`, bounds, and Space visibility. |
| `read_ui` | Returns a compact 1-line AX element list (`#1 tab "DMs" @506,104`). Fast path — no screenshot. |
| `observe` | Captures a window screenshot with Set-of-Mark overlays (`#1`, `#2`, ...) plus its AX element map. |
| `act` | Runs a batched action sequence (`click`, `type`, `wait_for`, `key`, `hotkey`, `scroll`, `drag`) with text `target` + `role` resolution. |

Example 1-turn batch:

```json
{
  "app": "Slack",
  "background": true,
  "actions": [
    { "action": "type", "target": "Message #deploys", "role": "text_area", "text": "Deploy v0.4 is live!" },
    { "action": "wait_for", "target": "Send", "role": "button", "timeout_ms": 2000 },
    { "action": "click", "target": "Send", "role": "button" }
  ]
}
```

## Install

Requires **macOS 14+** and Swift Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/lucianopf/mac-use-mcp.git ~/git/mac-use-mcp
cd ~/git/mac-use-mcp
./scripts/install.sh
```

`install.sh` builds a release binary, packages `~/Applications/MacUseMCP.app`, signs it with a local persistent identity (so rebuilds keep Screen Recording and Accessibility grants), installs the global `mac-use` skill, and checks macOS permissions.

### Register in T3 Code

Add an MCP server named `mac-use`:

- **Command:** `~/Applications/MacUseMCP.app/Contents/MacOS/mac-use-mcp`
- **Env:** `{"MAC_USE_PEEK_FALLBACK": "1"}`

### Register in Claude Code

```bash
claude mcp add --transport stdio mac-use \
  -e MAC_USE_PEEK_FALLBACK=1 \
  -- "$HOME/Applications/MacUseMCP.app/Contents/MacOS/mac-use-mcp"
```

## Configuration

| Variable | Default | Effect |
| --- | --- | --- |
| `MAC_USE_PEEK_FALLBACK` | `1` | Enables ~60 ms peek-click/type with cursor and focus restore when `AXPress` is unavailable (`0` disables). |
| `MAC_USE_STRICT_BACKGROUND` | `0` | Set `1` to hard-block `background: false`, `focus_app`, `drag`, and any physical cursor movement. |
| `MAC_USE_CURSOR` | `1` | Set `0` to hide the virtual cursor overlay. |

## Development

```bash
./scripts/test.sh            # Run Swift tests (works with CommandLineTools only)
./scripts/bundle.sh          # Build and sign build/MacUseMCP.app
./scripts/install.sh         # Rebuild and update ~/Applications/MacUseMCP.app
```

Sign with an Apple Developer ID for team distribution:

```bash
MAC_USE_SIGN_ID="Developer ID Application: Your Org (TEAMID)" ./scripts/bundle.sh
```

<details>
<summary>CLI diagnostics & uninstall</summary>

```bash
# Diagnostics
~/Applications/MacUseMCP.app/Contents/MacOS/mac-use-mcp --check-permissions
~/Applications/MacUseMCP.app/Contents/MacOS/mac-use-mcp --list-windows
~/Applications/MacUseMCP.app/Contents/MacOS/mac-use-mcp --demo-cursor

# Uninstall
./scripts/uninstall.sh                 # Remove app bundle and global skill
./scripts/uninstall.sh --purge-signing # Also remove local signing keychain
```

</details>
