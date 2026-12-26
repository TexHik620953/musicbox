#!/bin/sh
# Register this portable bundle in the current user's application menu.
set -eu
bundle=$(CDPATH= cd -P -- "$(dirname -- "$0")" && pwd)
data=${XDG_DATA_HOME:-"$HOME/.local/share"}
id=com.example.musicbox
icons="$data/icons/hicolor/512x512/apps"
apps="$data/applications"
test -x "$bundle/musicbox"
case "$bundle" in
  *'
'*) exit 1 ;;
esac
exe=$(printf '%s' "$bundle/musicbox" | sed 's/\\/\\\\\\\\/g; s/["`$]/\\\\&/g; s/%/%%/g')
mkdir -p "$icons" "$apps"
install -m 644 "$bundle/data/flutter_assets/assets/musicbox.png" "$icons/$id.png"
cat > "$apps/$id.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=MusicBox
Comment=Music player and local library
Comment[ru]=Музыкальный плеер и локальная библиотека
Exec="$exe"
Icon=$id
StartupWMClass=$id
Terminal=false
Categories=AudioVideo;Audio;Player;
EOF
touch "$data/icons/hicolor"
