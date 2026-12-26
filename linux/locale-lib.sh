# Gemeinsame Spracherkennung für die Repo-Installationsskripte unter linux/.
# Folgt derselben Priorität wie PresentationLanguage.swift und linux/install.py.

_savage_trim() {
    local value="$1"
    value="${value#"${value%%[![:space:]]*}"}"
    value="${value%"${value##*[![:space:]]}"}"
    printf '%s' "$value"
}

is_german() {
    local effective="" explicit=""
    if [ -n "${SAVAGE_DESKTOP_LANGUAGE:-}" ]; then
        explicit="$(_savage_trim "${SAVAGE_DESKTOP_LANGUAGE}")"
        case "$explicit" in
            [Dd][Ee]) return 0 ;;
            [Ee][Nn]) return 1 ;;
        esac
    fi
    if [ -n "${LC_ALL:-}" ]; then
        effective="$(_savage_trim "${LC_ALL}")"
    fi
    if [ -z "$effective" ] && [ -n "${LC_MESSAGES:-}" ]; then
        effective="$(_savage_trim "${LC_MESSAGES}")"
    fi
    if [ -z "$effective" ] && [ -n "${LANG:-}" ]; then
        effective="$(_savage_trim "${LANG}")"
    fi
    case "$effective" in
        [Cc]|[Cc][-_.@]*|[Pp][Oo][Ss][Ii][Xx]|[Pp][Oo][Ss][Ii][Xx][-_.@]*) return 1 ;;
    esac
    if [ -n "${LANGUAGE:-}" ]; then
        local rest="${LANGUAGE}" raw_entry="" entry=""
        while :; do
            case "$rest" in
                *:*)
                    raw_entry="${rest%%:*}"
                    rest="${rest#*:}"
                    ;;
                *)
                    raw_entry="$rest"
                    rest=""
                    ;;
            esac
            entry="$(_savage_trim "$raw_entry")"
            case "$entry" in
                "") ;;
                [Cc]|[Cc][-_.@]*|[Pp][Oo][Ss][Ii][Xx]|[Pp][Oo][Ss][Ii][Xx][-_.@]*) return 1 ;;
                [Dd][Ee]|[Dd][Ee][-_.@]*) return 0 ;;
                [Ee][Nn]|[Ee][Nn][-_.@]*) return 1 ;;
            esac
            [ -n "$rest" ] || break
        done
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
