#!/bin/zsh
set -euo pipefail

ROOT_DIR="${0:A:h}"
cd "$ROOT_DIR"

BIN_PATH="$HOME/.local/bin/claude-island"
INSTALL_DIR="$HOME/.claude-island"

echo "Claude Island v0.9.0 clean install"
echo "--------------------------------"

echo "[1/4] Removing previous installation..."
rm -f "$BIN_PATH"
rm -rf "$INSTALL_DIR"
rm -rf "$ROOT_DIR/.build"

echo "[2/4] Building Claude Island from scratch..."
swift build -c release

echo "[3/4] Installing fresh files..."
mkdir -p "$HOME/.local/bin" "$INSTALL_DIR"
cp ".build/release/claude-island" "$BIN_PATH"
cp scripts/claude-island-hook.sh "$INSTALL_DIR/notify.sh"
cp scripts/claude-island-permission.sh "$INSTALL_DIR/permission.sh"
cp scripts/claude-island-question.sh "$INSTALL_DIR/question.sh"
cp scripts/claude-island-stop.sh "$INSTALL_DIR/stop.sh"
cp scripts/claude-island-failure.sh "$INSTALL_DIR/failure.sh"
cp scripts/claude-island-subagent.sh "$INSTALL_DIR/subagent.sh"
cp scripts/claude-island-dismiss.sh "$INSTALL_DIR/dismiss.sh"
chmod +x "$BIN_PATH" "$INSTALL_DIR"/*.sh

echo "[4/4] Verifying installation..."
test -x "$BIN_PATH"
for script in notify permission question stop failure subagent dismiss; do test -x "$INSTALL_DIR/$script.sh"; done

echo ""
echo "Clean installation complete."
echo ""
echo "Installed:"
echo "  $BIN_PATH"
echo "  $INSTALL_DIR/notify.sh"
echo "  $INSTALL_DIR/permission.sh"
echo "  $INSTALL_DIR/question.sh"
echo "  $INSTALL_DIR/stop.sh"
echo "  $INSTALL_DIR/failure.sh"
echo "  $INSTALL_DIR/subagent.sh"
echo "  $INSTALL_DIR/dismiss.sh"
echo ""
echo "Claude settings were NOT modified:"
echo "  $HOME/.claude/settings.json"
echo ""
echo "Quick animation tests:"
echo '  ~/.local/bin/claude-island --force-show --state completed --title "Done!" --message "Everything is ready ✨"'
echo '  ~/.local/bin/claude-island --force-show --state waiting --title "Still cooking" --message "Tests are running in the background"'
echo '  ~/.local/bin/claude-island --force-show --state error --title "Oops" --message "Something broke"'
echo ""
echo "Check for updates any time:"
echo "  ~/.local/bin/claude-island --check-update"
