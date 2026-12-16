#!/usr/bin/env bash
set -euo pipefail

INSTALL_DIR="${MAC_USE_INSTALL_DIR:-$HOME/Applications}"
DEST_APP="$INSTALL_DIR/MacUseMCP.app"
PURGE_SIGNING=0

for arg in "$@"; do
    case "$arg" in
        --purge-signing) PURGE_SIGNING=1 ;;
        -h|--help)
            cat <<EOF
Usage: ./scripts/uninstall.sh [--purge-signing]

Removes ~/Applications/MacUseMCP.app and the installed global mac-use skill files.
Pass --purge-signing to also delete the local code-signing keychain.
EOF
            exit 0
            ;;
    esac
done

echo "==> Removing $DEST_APP..."
rm -rf "$DEST_APP"

echo "==> Removing global mac-use skill files..."
rm -rf "$HOME/.agents/skills/mac-use" \
       "$HOME/.claude/skills/mac-use" \
       "$HOME/.codex/skills/mac-use" \
       "$HOME/.gemini/config/skills/mac-use"

if [ "$PURGE_SIGNING" = "1" ]; then
    echo "==> Removing local signing keychain..."
    security delete-keychain "$HOME/Library/Keychains/mac-use-signing.keychain-db" 2>/dev/null || true
    rm -rf "$HOME/Library/Application Support/MacUseMCP"
fi

echo "==> Done. Remember to remove the 'mac-use' MCP server from T3 Code / Claude Code if configured."
