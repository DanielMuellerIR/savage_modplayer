#!/bin/bash
# Installiert savage-cli samt Desktop-Eintrag unter Linux — standardmaessig nur
# fuer den aufrufenden Nutzer, ohne root.
#
# Was hier landet (Vorgabe `~/.local`):
#   <prefix>/bin/savage-cli                              das Programm
#   <prefix>/bin/savage-desktop                          der Menüstart
#   <prefix>/share/applications/savage-cli.desktop       der Eintrag im Menue
#
# Die vier Dateitypen (MOD, S3M, XM, IT) sind bei freedesktop.org bereits
# definiert, samt Endungen. Der Eintrag meldet savage-cli nur als Anwendung
# dafuer an — es wird kein eigener MIME-Typ erfunden.
#
# Aufruf:
#   bash linux/install.sh [--prefix <verzeichnis>] [--binary <pfad>]
#   bash linux/install.sh --uninstall [--prefix <verzeichnis>]
#
# Ohne `--binary` wird `.build/release/savage-cli` genommen. Ein statisches
# Binary (siehe linux/build-static.sh) laeuft auch ohne passende
# Swift-Laufzeit auf dem Zielrechner.

set -euo pipefail
cd "$(dirname "$0")/.."

is_german() {
    local effective=""
    if [ -n "${SAVAGE_DESKTOP_LANGUAGE:-}" ]; then
        case "${SAVAGE_DESKTOP_LANGUAGE}" in
            [Dd][Ee]) return 0 ;;
            [Ee][Nn]) return 1 ;;
        esac
    fi
    if [ -n "${LC_ALL:-}" ]; then
        effective="${LC_ALL}"
    elif [ -n "${LC_MESSAGES:-}" ]; then
        effective="${LC_MESSAGES}"
    elif [ -n "${LANG:-}" ]; then
        effective="${LANG}"
    fi
    case "$effective" in
        [Cc]|[Cc][-_.@]*|[Pp][Oo][Ss][Ii][Xx]|[Pp][Oo][Ss][Ii][Xx][-_.@]*) return 1 ;;
    esac
    if [ -n "${LANGUAGE:-}" ]; then
        local old_ifs="$IFS" entry
        IFS=:
        for entry in $LANGUAGE; do
            IFS="$old_ifs"
            case "$entry" in
                "") continue ;;
                [Cc]|[Cc][-_.@]*|[Pp][Oo][Ss][Ii][Xx]|[Pp][Oo][Ss][Ii][Xx][-_.@]*) return 1 ;;
                [Dd][Ee]|[Dd][Ee][-_.@]*) return 0 ;;
                [Ee][Nn]|[Ee][Nn][-_.@]*) return 1 ;;
            esac
        done
        IFS="$old_ifs"
    fi
    case "$effective" in
        [Dd][Ee]|[Dd][Ee][-_.@]*) return 0 ;;
        *) return 1 ;;
    esac
}

msg() {
    if is_german; then
        printf '%s\n' "$1"
    else
        printf '%s\n' "$2"
    fi
}

usage() {
    if is_german; then
        sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'
    else
        cat <<'EOF'
Installs savage-cli and its Linux desktop entry for the current user without root.

Installed files (default prefix `~/.local`):
  <prefix>/bin/savage-cli                              the player binary
  <prefix>/bin/savage-desktop                          the desktop launcher
  <prefix>/share/applications/savage-cli.desktop       the menu entry

Usage:
  bash linux/install.sh [--prefix <directory>] [--binary <path>]
  bash linux/install.sh --uninstall [--prefix <directory>]

Without `--binary`, `.build/release/savage-cli` is used. A static binary
(see linux/build-static.sh) runs without an installed Swift runtime.
EOF
    fi
}

PREFIX="${HOME}/.local"
BINARY=".build/release/savage-cli"
UNINSTALL=0

while [ $# -gt 0 ]; do
    case "$1" in
        --prefix)
            if [ $# -lt 2 ] || [ -z "$2" ]; then
                msg "FEHLER: --prefix braucht ein Verzeichnis." "ERROR: --prefix requires a directory." >&2
                exit 2
            fi
            PREFIX="$2"; shift 2 ;;
        --binary)
            if [ $# -lt 2 ] || [ -z "$2" ]; then
                msg "FEHLER: --binary braucht einen Pfad." "ERROR: --binary requires a path." >&2
                exit 2
            fi
            BINARY="$2"; shift 2 ;;
        --uninstall) UNINSTALL=1; shift ;;
        -h|--help)
            usage
            exit 0 ;;
        *)
            msg "Unbekannte Option: $1" "Unknown option: $1" >&2
            exit 2 ;;
    esac
done

BIN_DIR="$PREFIX/bin"
APP_DIR="$PREFIX/share/applications"
DESKTOP_FILE="$APP_DIR/savage-cli.desktop"

refresh_desktop_database() {
    # Der Menue-Index wird nur aufgefrischt, wenn es das Werkzeug gibt. Fehlt
    # es, ist das kein Fehler — der Eintrag liegt trotzdem richtig.
    if command -v update-desktop-database >/dev/null 2>&1; then
        update-desktop-database "$APP_DIR" >/dev/null 2>&1 || true
    fi
}

if [ "$UNINSTALL" -eq 1 ]; then
    rm -f "$BIN_DIR/savage-cli" "$BIN_DIR/savage-desktop" "$DESKTOP_FILE"
    refresh_desktop_database
    msg "Entfernt: $BIN_DIR/savage-cli, $BIN_DIR/savage-desktop und $DESKTOP_FILE" \
        "Removed: $BIN_DIR/savage-cli, $BIN_DIR/savage-desktop, and $DESKTOP_FILE"
    exit 0
fi

if [ ! -x "$BINARY" ]; then
    msg "FEHLER: $BINARY fehlt oder ist nicht ausführbar." \
        "ERROR: $BINARY is missing or not executable." >&2
    msg "Zuerst 'swift build -c release --product savage-cli' oder" \
        "Run 'swift build -c release --product savage-cli' or" >&2
    msg "'bash linux/build-static.sh' laufen lassen." \
        "'bash linux/build-static.sh' first." >&2
    exit 2
fi

if [[ -L "$DESKTOP_FILE" || ( -e "$DESKTOP_FILE" && ! -f "$DESKTOP_FILE" ) ]]; then
    msg "FEHLER: Desktop-Ziel ist keine reguläre Datei: $DESKTOP_FILE" \
        "ERROR: Desktop entry target is not a regular file: $DESKTOP_FILE" >&2
    exit 2
fi
mkdir -p "$BIN_DIR" "$APP_DIR"
install -m 0755 "$BINARY" "$BIN_DIR/savage-cli"
install -m 0755 linux/savage-desktop "$BIN_DIR/savage-desktop"
# Exec verwendet zwei Escape-Ebenen: Desktop-String und dessen Argumentliste.
# Der Zielpfad bleibt ein Argument: GIO sucht sonst vor der Feldcode-Expansion
# nach einem Programmnamen mit %% statt %. Das feste Shellskript führt nur die
# übergebenen Argumente aus; auch ein Gleichheitszeichen bleibt Teil des Pfads.
EXEC_PATH="$(cd "$BIN_DIR" && pwd -P)/savage-desktop"
EXEC_PATH="${EXEC_PATH//\\/\\\\\\\\}"
EXEC_PATH="${EXEC_PATH//\"/\\\\\"}"
EXEC_PATH="${EXEC_PATH//\$/\\\\\$}"
EXEC_PATH="${EXEC_PATH//\`/\\\\\`}"
EXEC_PATH="${EXEC_PATH//%/%%}"
EXEC_PATH="${EXEC_PATH//$'\n'/\\n}"
EXEC_PATH="${EXEC_PATH//$'\r'/\\r}"
EXEC_PATH="${EXEC_PATH//$'\t'/\\t}"
DESKTOP_TEMP="$(mktemp "$APP_DIR/.savage-cli.desktop.XXXXXX")"
trap 'rm -f -- "$DESKTOP_TEMP"' EXIT
while IFS= read -r line; do
    if [[ "$line" == Exec=* ]]; then
        printf '%s' 'Exec=/bin/sh -c "exec \\"\\$@\\"" savage-cli '
        printf '"%s" %%f --play\n' "$EXEC_PATH"
    else
        printf '%s\n' "$line"
    fi
done < linux/savage-cli.desktop > "$DESKTOP_TEMP"
chmod 0644 "$DESKTOP_TEMP"
mv -f "$DESKTOP_TEMP" "$DESKTOP_FILE"
refresh_desktop_database

msg "Installiert:" "Installed:"
echo "  $BIN_DIR/savage-cli"
echo "  $BIN_DIR/savage-desktop"
echo "  $DESKTOP_FILE"
case ":$PATH:" in
    *":$BIN_DIR:"*) ;;
    *) msg "Hinweis: $BIN_DIR liegt nicht im PATH." "Note: $BIN_DIR is not in PATH." ;;
esac
