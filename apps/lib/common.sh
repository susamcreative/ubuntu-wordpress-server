#!/usr/bin/env bash
#
# common.sh — what every script needs: paths, settings, output, checks, the database and
# wp-config.php. It loads the other libraries too, so a script has to load only this one.
#
# All paths follow from where the scripts are (~/apps). Setting one beforehand replaces it,
# which is how the tests work in a folder of their own.
#

[ -n "${_COMMON_SH_LOADED:-}" ] && return 0
_COMMON_SH_LOADED=1

_LIB_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
: "${APP_HOME:="$(cd -- "${_LIB_DIR}/../.." && pwd -P)"}"
: "${APP_DIR:="${APP_HOME}/apps"}"
: "${WEB_ROOT:="${APP_HOME}/www"}"
: "${CACHE_ROOT:="${APP_HOME}/cache"}"
: "${PURGE_ROOT:="${APP_HOME}/purge"}"
: "${LOGS_ROOT:="${APP_HOME}/logs"}"
: "${BACKUP_ROOT:="${APP_HOME}/backups"}"
: "${SITES_DIR:="${APP_DIR}/sites.d"}"
: "${TEMPLATE_DIR:="${APP_DIR}/templates"}"
: "${SERVER_CONF:="${APP_DIR}/server.conf"}"
: "${OPERATIONS_LOG:="${LOGS_ROOT}/operations.log"}"
: "${LIFECYCLE_LOCK:="${APP_DIR}/.lock"}"      # not in /tmp, where every website could block it
: "${NGINX_AVAILABLE:=/etc/nginx/sites-available}"
: "${NGINX_ENABLED:=/etc/nginx/sites-enabled}"
: "${LETSENCRYPT_LIVE:=/etc/letsencrypt/live}"

[ -f "$SERVER_CONF" ] && . "$SERVER_CONF"
PATH="$PATH:/usr/sbin"      # where nginx is. cron starts scripts without it

# --- privileges ---------------------------------------------------------------

# Run a command as root: directly from cron, through sudo for the admin user. A site's files
# belong to the site's own user, so even reading them needs this. Change them with as_user
# instead: a hacked site could put a link there, and root would change what it points to.
# Tests set NO_SUDO=1.
as_root() {
    if [ "$(id -u)" -eq 0 ] || [ -n "${NO_SUDO:-}" ]; then "$@"; else sudo "$@"; fi
}

as_user() { local u=$1; shift; if [ -n "${NO_SUDO:-}" ]; then "$@"; else sudo -u "$u" -- "$@"; fi; }     # <user> <command>

# Interactive scripts run as the admin user, so what they create belongs to that user.
refuse_root() {
    [ "$(id -u)" -ne 0 ] || error_exit "Run this script as your own user, not as root. It uses sudo where needed."
}

# --- output -------------------------------------------------------------------

if [ -t 1 ]; then
    C_RED=$'\033[0;31m'; C_GREEN=$'\033[0;32m'; C_YELLOW=$'\033[1;33m'; C_NC=$'\033[0m'
else
    C_RED=''; C_GREEN=''; C_YELLOW=''; C_NC=''
fi

info()       { printf '  %s\n' "$1"; }
success()    { printf '  %s✓ %s%s\n' "$C_GREEN" "$1" "$C_NC"; }
warning()    { printf '  %s⚠ %s%s\n' "$C_YELLOW" "$1" "$C_NC"; }
error_exit() { printf '%s✗ %s%s\n' "$C_RED" "$1" "$C_NC" >&2; exit 1; }

# A script's help is the comment at its top.
show_help() {   # <script>
    awk 'NR==1 && /^#!/ {next} /^#/ {sub(/^#[[:space:]]?/,""); print; next} {exit}' "$1"
}

# One line per change to the server, in logs/operations.log.
log_operation() {   # <action> [detail]
    { printf '%s | %s | %s | %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$(basename "$0")" "$1" "${2:-}" >> "$OPERATIONS_LOG"; } 2>/dev/null || true
}

# --- checks (no output) --------------------------------------------------------

is_valid_domain() { [[ "$1" =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?\.[a-z]{2,}$ ]]; }
is_valid_dbname() { [ "${#1}" -le 64 ] && [[ "$1" =~ ^[a-zA-Z0-9_]+$ ]]; }
is_valid_dbuser() { [ "${#1}" -le 32 ] && [[ "$1" =~ ^[a-zA-Z0-9_]+$ ]]; }

# A name without dots: a subdomain, not a full domain.
is_bare_label()   { [[ "$1" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ ]]; }

random_text() {         # <length> — fails rather than give a shorter password
    local t; t="$(LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c "$1")"
    [ "${#t}" -eq "$1" ] && printf '%s' "$t"
}

# --- wp-config.php --------------------------------------------------------------

# Read a wp-config.php into WPC_*. It is read as text and never executed. A hacked site
# controls this file: a link could point to somebody else's, and a pipe would block forever.
read_wpconfig() {       # <file>
    WPC_DB_NAME='' WPC_DB_USER='' WPC_DB_PASSWORD='' WPC_DB_HOST='' WPC_TABLE_PREFIX=''
    local text; as_root test -f "$1" && ! as_root test -L "$1" && text="$(as_root head -c 200000 "$1")" || return 1
    WPC_DB_NAME="$(_wpc_define "$text" DB_NAME)"
    WPC_DB_USER="$(_wpc_define "$text" DB_USER)"
    WPC_DB_PASSWORD="$(_wpc_define "$text" DB_PASSWORD)"
    WPC_DB_HOST="$(_wpc_define "$text" DB_HOST)"
    : "${WPC_DB_HOST:=localhost}"
    WPC_TABLE_PREFIX="$(grep -E '^[[:space:]]*\$table_prefix' <<<"$text" | head -1 \
        | sed -E "s/.*=[[:space:]]*['\"]([^'\"]*)['\"].*/\1/")"
}
_wpc_define() {         # <text> <CONSTANT>
    grep -E "define\([[:space:]]*['\"]${2}['\"]" <<<"$1" | head -1 \
        | sed -E "s/.*define\([[:space:]]*['\"]${2}['\"][[:space:]]*,[[:space:]]*['\"]([^'\"]*)['\"].*/\1/"
}

# Every wp-config.php of this server. Missing one would let a script believe that nobody
# else uses a database.
find_wpconfigs() {      # [find options]
    as_root find "$WEB_ROOT" "$@" -name wp-config.php -type f 2>/dev/null
}

# --- database -------------------------------------------------------------------

# MariaDB lets the system's root user in without a password (unix_socket).
mysql_root()     { as_root mariadb "$@"; }
mysqldump_root() { as_root mariadb-dump "$@"; }

# As a site's own user. The password goes in through a file descriptor, because every user
# of the server can see the arguments of a running command.
mysql_as()     { local f; f="$(_login "$1" "$2")"; shift 2; mariadb --defaults-extra-file=<(printf '%s' "$f") "$@"; }
mysqldump_as() { local f; f="$(_login "$1" "$2")"; shift 2; mariadb-dump --defaults-extra-file=<(printf '%s' "$f") "$@"; }
_login() { printf '[client]\nuser=%s\npassword=%s\n' "$(_quote "$1")" "$(_quote "$2")"; }
_quote() { local v=${1//\\/\\\\}; printf '"%s"' "${v//\"/\\\"}"; }

require_mysql_root() {
    mysql_root -e 'SELECT 1' >/dev/null 2>&1 || error_exit "Cannot log in to the database as root. This has to work: sudo mariadb"
}

# 0 it exists, 1 it does not, 2 the database did not answer. Whoever deletes something has
# to treat 2 as "stop", never as "there is nothing".
database_exists() {     # <db>
    case "$(mysql_root -NBe "SELECT COUNT(*) FROM information_schema.SCHEMATA WHERE SCHEMA_NAME='$1'" 2>/dev/null)" in
        1) return 0 ;; 0) return 1 ;; *) return 2 ;;
    esac
}

# --- one change at a time --------------------------------------------------------

acquire_lifecycle_lock() {
    exec 9>"$LIFECYCLE_LOCK" || error_exit "Cannot open the lock file: $LIFECYCLE_LOCK"
    command -v flock >/dev/null 2>&1 || return 0        # a Mac, in the tests
    flock -n 9 || error_exit "Another script is changing a site right now. Try again when it is done."
}

for _lib in registry guards site-user site-nginx site-info rebind; do source "${_LIB_DIR}/${_lib}.sh"; done
