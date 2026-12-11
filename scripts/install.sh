#!/bin/bash
# Install the built bundle to /Applications and clear quarantine.
set -euo pipefail
BUNDLE="${1:?bundle path}"
PREFIX="${2:-/Applications}"
DEST="$PREFIX/skyfree.app"
[ "$(id -u)" -ne 0 ] && SUDO="sudo" || SUDO=""
$SUDO rm -rf "$DEST"
$SUDO cp -R "$BUNDLE" "$DEST"
$SUDO xattr -dr com.apple.quarantine "$DEST" 2>/dev/null || true
echo "installed $DEST"
echo
echo "Next: grant Accessibility. Open System Settings > Privacy & Security > Accessibility,"
echo "click +, choose $DEST, and switch it on. Do the same for your MCP client's host"
echo "process (the app or shell that launches skyfree) if it does not appear already."
