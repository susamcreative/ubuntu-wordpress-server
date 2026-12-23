#!/usr/bin/env bash
#
# registry.sh — the list of sites: one file per site, sites.d/<domain>.conf, KEY="value"
#
# A record is loaded into REG_* variables. The file is read as text and never executed.
# apps/sites.d/example.com.conf.example explains every field.
#

REGISTRY_FIELDS=(
    TYPE PARENT STATUS STATUS_SINCE CREATED PROTECTED
    DB_NAME DB_USER DB_HOST TABLE_PREFIX DOC_ROOT SITE_USER
    BACKUP_FREQ NAMESPACE REDIRECT_FROM
)

registry_path()   { printf '%s/%s.conf' "$SITES_DIR" "$1"; }
registry_exists() { [ -f "$(registry_path "$1")" ]; }
registry_delete() { rm -f "$(registry_path "$1")"; }

# Empty every field, so nothing of the record that was read last can leak into the next.
registry_clear() { local k; for k in "${REGISTRY_FIELDS[@]}"; do printf -v "REG_$k" '%s' ''; done; }

registry_read() {       # <domain>
    local f line key val; f="$(registry_path "$1")"
    [ -f "$f" ] || return 1
    registry_clear
    while IFS= read -r line || [ -n "$line" ]; do
        key=${line%%=*}; val=${line#*=}
        case "$line" in ''|\#*) continue ;; esac
        case "$key" in *[!A-Z_]*) continue ;; esac
        # The value ends at the closing quote. A comment may follow.
        case "$val" in
            \"*) val=${val#\"}; val=${val%%\"*} ;;
            *)   val=${val%%#*}; val=${val%"${val##*[![:space:]]}"} ;;
        esac
        printf -v "REG_${key}" '%s' "$val"
    done < "$f"
}

# One field of a record. REG_* stays as it is.
registry_field() {      # <domain> <KEY>
    ( registry_read "$1" || exit 1; local v="REG_$2"; printf '%s' "${!v-}" )
}

# Write REG_* as the record of <domain>: a new file first, then the swap, so there is never
# half a record.
registry_save() {       # <domain>
    local tmp k var; tmp="$(mktemp "${SITES_DIR}/.$1.XXXXXX")" || return 1
    for k in "${REGISTRY_FIELDS[@]}"; do var="REG_$k"; printf '%s="%s"\n' "$k" "${!var}"; done > "$tmp" \
        && mv -f "$tmp" "$(registry_path "$1")" || { rm -f "$tmp"; return 1; }
}

registry_set() {        # <domain> <KEY> <VALUE>
    registry_read "$1" || return 1
    printf -v "REG_$2" '%s' "$3"
    [ "$2" != STATUS ] || REG_STATUS_SINCE="$(date +%s)"
    registry_save "$1"
}

# The domains of all records, or of those with one value: registry_list [KEY VALUE]
registry_list() {
    local f d
    for f in "$SITES_DIR"/*.conf; do
        [ -e "$f" ] || continue
        d="$(basename "$f" .conf)"
        [ $# -eq 0 ] || [ "$(registry_field "$d" "$1")" = "$2" ] || continue
        printf '%s\n' "$d"
    done
}
