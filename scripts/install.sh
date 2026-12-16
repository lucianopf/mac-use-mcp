#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
INSTALL_DIR="${MAC_USE_INSTALL_DIR:-$HOME/Applications}"
APP_NAME="MacUseMCP.app"
DEST_APP="$INSTALL_DIR/$APP_NAME"
BIN_PATH="$DEST_APP/Contents/MacOS/mac-use-mcp"

INSTALL_SKILL=1
REQUEST_PERMS=1
STRICT_BG=0

for arg in "$@"; do
    case "$arg" in
        --no-skill) INSTALL_SKILL=0 ;;
        --skip-permissions) REQUEST_PERMS=0 ;;
        --strict-background) STRICT_BG=1 ;;
        -h|--help)
            cat <<EOF
Usage: ./scripts/install.sh [options]

Options:
  --no-skill           Install MacUseMCP.app only (skip global SKILL.md installation)
  --skip-permissions   Do not trigger macOS Screen Recording / Accessibility prompts
  --strict-background  Print MCP config with MAC_USE_STRICT_BACKGROUND=1
  -h, --help           Show this help

Environment variables:
  MAC_USE_INSTALL_DIR  Destination directory (default: ~/Applications)
  MAC_USE_SIGN_ID      Optional Apple Developer ID Application signing identity
EOF
            exit 0
            ;;
        *)
            echo "Unknown option: $arg" >&2
            exit 1
            ;;
    esac
done

if [ "$(uname -s)" != "Darwin" ]; then
    echo "error: mac-use-mcp requires macOS 14 or newer." >&2
    exit 1
fi

if ! command -v swift >/dev/null 2>&1; then
    echo "error: Swift toolchain not found. Run: xcode-select --install" >&2
    exit 1
fi

echo "==> Building and signing $APP_NAME..."
"$ROOT/scripts/bundle.sh"

echo "==> Installing to $DEST_APP..."
mkdir -p "$INSTALL_DIR"
rm -rf "$DEST_APP"
ditto "$ROOT/build/$APP_NAME" "$DEST_APP"

if [ "$INSTALL_SKILL" = "1" ] && [ -f "$ROOT/skill/SKILL.md" ]; then
    echo "==> Installing global mac-use skill..."
    mkdir -p "$HOME/.agents/skills/mac-use" "$HOME/.claude/skills" "$HOME/.codex/skills" "$HOME/.gemini/config/skills/mac-use"
    cp "$ROOT/skill/SKILL.md" "$HOME/.agents/skills/mac-use/SKILL.md"
    ln -sfn ../../.agents/skills/mac-use "$HOME/.claude/skills/mac-use"
    ln -sfn ../../.agents/skills/mac-use "$HOME/.codex/skills/mac-use"
    # Antigravity blocks symlinks resolving into ~/.agents/, so install a real copy there.
    rm -rf "$HOME/.gemini/config/skills/mac-use"
    mkdir -p "$HOME/.gemini/config/skills/mac-use"
    cp "$ROOT/skill/SKILL.md" "$HOME/.gemini/config/skills/mac-use/SKILL.md"
    echo "    installed skill in ~/.agents, ~/.claude, ~/.codex, and ~/.gemini/config"
fi

echo "==> Checking macOS permissions..."
if "$BIN_PATH" --check-permissions >/dev/null 2>&1; then
    echo "    Screen Recording and Accessibility: granted"
else
    if [ "$REQUEST_PERMS" = "1" ]; then
        echo "    Requesting Screen Recording and Accessibility permissions..."
        "$BIN_PATH" --request-permissions || true
    fi
    echo "    Note: if permissions show missing, enable your MCP host (e.g. T3 Code / Terminal) and/or MacUseMCP.app"
    echo "    in System Settings -> Privacy & Security -> Screen & System Audio Recording + Accessibility."
fi

if [ "$STRICT_BG" = "1" ]; then
    ENV_JSON='{"MAC_USE_STRICT_BACKGROUND": "1"}'
else
    ENV_JSON='{"MAC_USE_PEEK_FALLBACK": "1"}'
fi

cat <<EOF

==> Installation complete!
    App:    $DEST_APP
    Binary: $BIN_PATH

Add this MCP server to your client:

1) T3 Code (ask any agent to run t3_mcp_server_update, or add via MCP settings):
   name:    mac-use
   command: $BIN_PATH
   args:    []
   env:     $ENV_JSON

2) Claude Code CLI:
   claude mcp add --transport stdio mac-use -e $([ "$STRICT_BG" = "1" ] && echo "MAC_USE_STRICT_BACKGROUND=1" || echo "MAC_USE_PEEK_FALLBACK=1") -- "$BIN_PATH"

3) Smoke test:
   "$BIN_PATH" --list-windows
   "$BIN_PATH" --demo-cursor
EOF
