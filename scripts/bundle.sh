#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

CONFIG="${MAC_USE_CONFIG:-release}"
BUNDLE_ID="dev.lucianopf.mac-use-mcp"
APP_NAME="MacUseMCP.app"
APP_DIR="$ROOT/build/$APP_NAME"
IDENTITY="MacUseMCP Local Signing"
KEYCHAIN="$HOME/Library/Keychains/mac-use-signing.keychain-db"
PASS_DIR="$HOME/Library/Application Support/MacUseMCP"
PASS_FILE="$PASS_DIR/signing-keychain.pass"

echo "==> swift build -c $CONFIG"
swift build -c "$CONFIG"
BIN_PATH="$(swift build -c "$CONFIG" --show-bin-path)/mac-use-mcp"

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$BIN_PATH" "$APP_DIR/Contents/MacOS/mac-use-mcp"
chmod +x "$APP_DIR/Contents/MacOS/mac-use-mcp"

cat > "$APP_DIR/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>mac-use-mcp</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>MacUseMCP</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSScreenCaptureUsageDescription</key>
    <string>MacUseMCP captures screenshots for AI Computer Use tools.</string>
</dict>
</plist>
EOF

ensure_local_signing_identity() {
    mkdir -p "$PASS_DIR"
    chmod 700 "$PASS_DIR"
    if [ ! -f "$PASS_FILE" ]; then
        openssl rand -hex 24 > "$PASS_FILE"
        chmod 600 "$PASS_FILE"
    fi
    local pass
    pass="$(cat "$PASS_FILE")"

    if [ ! -f "$KEYCHAIN" ]; then
        security create-keychain -p "$pass" "$KEYCHAIN"
        security set-keychain-settings "$KEYCHAIN"
    fi
    security unlock-keychain -p "$pass" "$KEYCHAIN"

    if ! security find-certificate -c "$IDENTITY" -Z "$KEYCHAIN" >/dev/null 2>&1; then
        local tmpdir
        tmpdir="$(mktemp -d)"
        trap 'rm -rf "$tmpdir"' RETURN
        cat > "$tmpdir/cert.cnf" <<CERT
[req]
distinguished_name = dn
prompt = no
x509_extensions = codesign
[dn]
CN = $IDENTITY
[codesign]
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
basicConstraints = critical, CA:false
CERT
        openssl req -x509 -newkey rsa:2048 -nodes \
            -keyout "$tmpdir/key.pem" -out "$tmpdir/cert.pem" \
            -days 3650 -config "$tmpdir/cert.cnf" 2>/dev/null
        openssl pkcs12 -export -legacy -out "$tmpdir/id.p12" \
            -inkey "$tmpdir/key.pem" -in "$tmpdir/cert.pem" -name "$IDENTITY" \
            -passout "pass:$pass" 2>/dev/null \
          || openssl pkcs12 -export -out "$tmpdir/id.p12" \
            -inkey "$tmpdir/key.pem" -in "$tmpdir/cert.pem" -name "$IDENTITY" \
            -passout "pass:$pass" 2>/dev/null
        security import "$tmpdir/id.p12" -k "$KEYCHAIN" -P "$pass" \
            -T /usr/bin/codesign >/dev/null
        security set-key-partition-list -S apple-tool:,apple: -s -k "$pass" "$KEYCHAIN" >/dev/null
    fi
}

echo "==> signing $APP_DIR"
if [ -n "${MAC_USE_SIGN_ID:-}" ]; then
    codesign --force --deep --options runtime --timestamp --sign "$MAC_USE_SIGN_ID" "$APP_DIR"
else
    OLD_KCS="$(security list-keychains -d user | sed 's/^[[:space:]]*"//; s/"$//')"
    restore_kcs() {
        # shellcheck disable=SC2046
        security list-keychains -d user -s $(printf '%s\n' "$OLD_KCS") >/dev/null 2>&1 || true
    }
    trap restore_kcs EXIT
    ensure_local_signing_identity
    # shellcheck disable=SC2046
    security list-keychains -d user -s $(printf '%s\n%s\n' "$OLD_KCS" "$KEYCHAIN") >/dev/null
    SIGN_SHA="$(security find-certificate -c "$IDENTITY" -Z "$KEYCHAIN" | awk '/SHA-1/{print $3; exit}')"
    codesign --force --deep --timestamp=none --keychain "$KEYCHAIN" --sign "$SIGN_SHA" "$APP_DIR"
fi
codesign --verify --strict "$APP_DIR"
echo "==> done: $APP_DIR"
echo "    binary: $APP_DIR/Contents/MacOS/mac-use-mcp"
