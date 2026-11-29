#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOME_DIR="$HOME"
PLIST_TEMPLATE="$REPO_DIR/bridge/ai.kepler.ios-bridge.plist.template"
PLIST_DEST="$HOME_DIR/Library/LaunchAgents/ai.kepler.ios-bridge.plist"
LOG_DIR="$HOME_DIR/Library/Logs/kepler-bridge"
UID_NUM="$(id -u)"

mkdir -p "$LOG_DIR" "$HOME_DIR/Library/LaunchAgents"

sed \
  -e "s|__REPO_DIR__|$REPO_DIR|g" \
  -e "s|__HOME__|$HOME_DIR|g" \
  "$PLIST_TEMPLATE" > "$PLIST_DEST"

launchctl bootout "gui/$UID_NUM/ai.kepler.ios-bridge" 2>/dev/null || true
launchctl bootstrap "gui/$UID_NUM" "$PLIST_DEST"

echo "Kepler Bridge LaunchAgent installed and started on http://127.0.0.1:8788"
echo ""
echo "Next steps:"
echo "1. Expose privately to your Tailnet (NOT the public internet):"
echo "   tailscale serve --bg --https=8788 http://127.0.0.1:8788"
echo ""
echo "2. Copy your generated Bearer token to your Mac clipboard (Universal Clipboard pastes directly into iPhone):"
echo "   pbcopy < ~/.config/kepler-bridge/token"
