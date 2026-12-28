#!/bin/bash
# Installiert die Qt-App benutzerlokal. Die CLI bleibt separat verfügbar.
# Aufruf: bash linux/install-gui.sh [--prefix <Pfad>] [--build-dir <Pfad>]
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=linux/locale-lib.sh
source linux/locale-lib.sh

PREFIX="$HOME/.local"
BUILD_DIR=.build/linux-gui
UNINSTALL=0
while [ $# -gt 0 ]; do
    case "$1" in
        --prefix)
            if [ $# -lt 2 ] || [ -z "$2" ]; then
                msg "FEHLER: --prefix braucht einen Pfad." "ERROR: --prefix requires a path." >&2
                exit 2
            fi
            PREFIX="$2"; shift 2 ;;
        --build-dir)
            if [ $# -lt 2 ] || [ -z "$2" ]; then
                msg "FEHLER: --build-dir braucht einen Pfad." "ERROR: --build-dir requires a path." >&2
                exit 2
            fi
            BUILD_DIR="$2"; shift 2 ;;
        --uninstall) UNINSTALL=1; shift ;;
        -h|--help)
            msg "Aufruf: linux/install-gui.sh [--prefix <Pfad>] [--build-dir <Pfad>] [--uninstall]" \
                "Usage: linux/install-gui.sh [--prefix <path>] [--build-dir <path>] [--uninstall]"
            exit 0 ;;
        *)
            msg "Unbekannte Option: $1" "Unknown option: $1" >&2
            exit 2 ;;
    esac
done
APP_DIR="$PREFIX/share/applications"
ICON_DIR="$PREFIX/share/icons/hicolor/256x256/apps"
MIME_DIR="$PREFIX/share/mime/packages"
refresh() {
    if command -v update-desktop-database >/dev/null; then update-desktop-database "$APP_DIR"; fi
    if command -v update-mime-database >/dev/null; then update-mime-database "$PREFIX/share/mime"; fi
}
if [ "$UNINSTALL" -eq 1 ]; then
    rm -f -- "$PREFIX/bin/savage-mod-player" "$APP_DIR/savage-mod-player.desktop" "$ICON_DIR/savage-mod-player.png" "$MIME_DIR/savage-collection.xml"
    if [ -f "$APP_DIR/savage-cli.desktop.before-gui" ]; then mv -f -- "$APP_DIR/savage-cli.desktop.before-gui" "$APP_DIR/savage-cli.desktop"; fi
    refresh
    msg "GUI-Starteinträge entfernt. Versionierte Programme und Sammlungsdaten bleiben erhalten." \
        "GUI launcher entries removed. Versioned binaries and collection data are preserved."
    exit 0
fi
command -v python3 >/dev/null || { msg "FEHLER: python3 fehlt." "ERROR: python3 is missing." >&2; exit 2; }
WORK="$(mktemp -d)"
trap 'rm -rf -- "$WORK"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP
for file in savage-mod-player savage-desktop-engine; do
    [ -x "$BUILD_DIR/$file" ] || {
        msg "FEHLER: $BUILD_DIR/$file fehlt. Zuerst ./build.sh ausführen." \
            "ERROR: $BUILD_DIR/$file is missing. Run ./build.sh first." >&2
        exit 2
    }
    install -m755 "$BUILD_DIR/$file" "$WORK/"
done
install -m644 VERSION LICENSE linux/licenses/Swift-LICENSE.txt linux/gui/fonts/Geist-OFL.txt linux/update.py linux/install.py linux/savage-mod-player.desktop linux/savage-collection.xml src/AppIcon.png "$WORK/"
install -m644 config/sparkle-public-key.txt "$WORK/update-public-key.txt"
python3 linux/install.py "$WORK" --prefix "$PREFIX"
