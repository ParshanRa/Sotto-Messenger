#!/usr/bin/env sh
set -eu
DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
APP_DIR="$HOME/.local/share/sotto-app"
BIN_DIR="$HOME/.local/bin"
ICON_DIR="$HOME/.local/share/icons/hicolor/256x256/apps"
DESK_DIR="$HOME/.local/share/applications"

mkdir -p "$APP_DIR/fonts" "$BIN_DIR" "$ICON_DIR" "$DESK_DIR"
cp "$DIR/sotto-linux.mjs" "$DIR/ui.html" "$DIR/sotto-bridge.mjs" "$DIR/sotto.sh" "$APP_DIR/"
[ -d "$DIR/fonts" ] && cp "$DIR/fonts/"*.ttf "$APP_DIR/fonts/" 2>/dev/null || true
chmod +x "$APP_DIR/sotto.sh" "$APP_DIR/sotto-linux.mjs"
[ -f "$DIR/sotto.png" ] && cp "$DIR/sotto.png" "$ICON_DIR/sotto.png"
ln -sf "$APP_DIR/sotto.sh" "$BIN_DIR/sotto"

cat > "$DESK_DIR/sotto.desktop" <<EOF
[Desktop Entry]
Name=Sotto Messenger
Comment=Direct, Self-Hosted P2P Messenger
Exec=$APP_DIR/sotto.sh
Icon=sotto
Terminal=false
Type=Application
Categories=Network;InstantMessaging;
EOF

echo "Installed Sotto Messenger! Run 'sotto' or open Sotto Messenger from your application menu."
